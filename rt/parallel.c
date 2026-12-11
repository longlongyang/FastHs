/* Scoped parallelism. Only the FastHs owner thread submits work. R11
   excludes nested submission, region allocation and mutable captures.
   Neither a task nor its borrowed arguments can survive the join. */
#include <stdint.h>
#include <stdatomic.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <process.h>
#else
#include <pthread.h>
#include <sched.h>
#include <time.h>
#endif

extern _Noreturn void fast_rt_panic(const char *message);

#define MAX_PARTICIPANTS 64
#define WORKER_STACK (16u * 1024u * 1024u)
#define CHANNEL_SIZE 1024u
#define CLOSED (UINT64_C(1) << 63)
#define INDEX_MASK (CLOSED - 1)

#ifdef _WIN32
typedef HANDLE Thread;
typedef CONDITION_VARIABLE Cond;
static SRWLOCK lock = SRWLOCK_INIT;
static Cond done = CONDITION_VARIABLE_INIT;
static void acquire(void) { AcquireSRWLockExclusive(&lock); }
static void release(void) { ReleaseSRWLockExclusive(&lock); }
static void wait_for(Cond *cv) {
    if (!SleepConditionVariableSRW(cv, &lock, INFINITE, 0))
        fast_rt_panic("parallel: condition wait failed");
}
static void signal_one(Cond *cv) { WakeConditionVariable(cv); }
#else
typedef pthread_t Thread;
typedef pthread_cond_t Cond;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static Cond done = PTHREAD_COND_INITIALIZER;
static void acquire(void) { pthread_mutex_lock(&lock); }
static void release(void) { pthread_mutex_unlock(&lock); }
static void wait_for(Cond *cv) {
    if (pthread_cond_wait(cv, &lock)) fast_rt_panic("parallel: condition wait failed");
}
static void signal_one(Cond *cv) { pthread_cond_signal(cv); }
#endif

/* One writer per cursor. Packing the close bit with the cursor means EOF
   can never be observed ahead of the last published element. Positions
   wrap modulo 2^63. At most CHANNEL_SIZE slots can be outstanding. */
static struct {
    _Alignas(64) _Atomic uint64_t write;
    _Alignas(64) _Atomic uint64_t read;
    int64_t received;
    _Alignas(64) int64_t data[CHANNEL_SIZE];
} channel;

enum Role { OUTSIDE, PRODUCER, CONSUMER };
static _Thread_local enum Role role;

static void backoff(unsigned *tries) {
    if (*tries < 256) {
        ++*tries;
#if defined(__x86_64__)
        __builtin_ia32_pause();
#elif defined(__aarch64__)
        __asm__ volatile("yield");
#endif
    } else if (*tries < 320) {
        ++*tries;
#ifdef _WIN32
        SwitchToThread();
#else
        sched_yield();
#endif
    } else {
#ifdef _WIN32
        Sleep(1);
#else
        struct timespec delay = {0, 50000};
        nanosleep(&delay, 0);
#endif
    }
}

int64_t fast_rt_channel_send(int64_t value) {
    if (role != PRODUCER) fast_rt_panic("channel: send outside producer");
    uint64_t w = atomic_load_explicit(&channel.write, memory_order_relaxed);
    unsigned tries = 0;
    for (;;) {
        uint64_t r = atomic_load_explicit(&channel.read, memory_order_acquire);
        if (r & CLOSED) return 0;
        if (((w - r) & INDEX_MASK) < CHANNEL_SIZE) break;
        backoff(&tries);
    }
    channel.data[w % CHANNEL_SIZE] = value;
    atomic_store_explicit(&channel.write, (w + 1) & INDEX_MASK, memory_order_release);
    return 1;
}

int64_t fast_rt_channel_receive(void) {
    if (role != CONSUMER) fast_rt_panic("channel: receive outside consumer");
    uint64_t r = atomic_load_explicit(&channel.read, memory_order_relaxed);
    unsigned tries = 0;
    for (;;) {
        uint64_t w = atomic_load_explicit(&channel.write, memory_order_acquire);
        if ((w & INDEX_MASK) != r) break;
        if (w & CLOSED) {
            channel.received = 0;
            return 0;
        }
        backoff(&tries);
    }
    int64_t value = channel.data[r % CHANNEL_SIZE];
    atomic_store_explicit(&channel.read, (r + 1) & INDEX_MASK, memory_order_release);
    channel.received = 1;
    return value;
}

int64_t fast_rt_channel_received(void) {
    if (role != CONSUMER) fast_rt_panic("channel: status outside consumer");
    return channel.received;
}

typedef void (*Range)(const void *captures, void *out, int64_t lo, int64_t hi);

typedef struct {
    Range run;
    const void *captures;
    void *out;
    uint64_t n, grain;
    int pipe;
    _Alignas(64) _Atomic uint64_t next;
} Job;

typedef struct {
    Thread thread;
    Cond wake;
    Job *job;
} Worker;

static Worker pool[MAX_PARTICIPANTS - 1];
static int started, pending, stopping;

static void execute(Job *job, unsigned id) {
    if (job->pipe) {
        role = id == 0 ? PRODUCER : CONSUMER;
        job->run(job->captures, job->out, id, id + 1);
        /* Returning from either endpoint unblocks its peer. */
        if (id == 0) atomic_fetch_or_explicit(&channel.write, CLOSED, memory_order_release);
        else atomic_fetch_or_explicit(&channel.read, CLOSED, memory_order_release);
        role = OUTSIDE;
        return;
    }
    /* Reserve one nonempty range per participant, then balance stragglers
       with a single relaxed fetch-add per range, never per element. */
    uint64_t lo = id * job->grain;
    while (lo < job->n) {
        uint64_t hi = lo + job->grain;
        job->run(job->captures, job->out, lo, hi < job->n ? hi : job->n);
        lo = atomic_fetch_add_explicit(&job->next, job->grain, memory_order_relaxed);
    }
}

#ifdef _WIN32
static unsigned __stdcall worker_main(void *arg)
#else
static void *worker_main(void *arg)
#endif
{
    Worker *self = arg;
    acquire();
    for (;;) {
        while (!self->job && !stopping) wait_for(&self->wake);
        if (stopping) break;
        Job *job = self->job;
        release();
        execute(job, (unsigned)(self - pool));
        acquire();
        self->job = 0;
        if (--pending == 0) signal_one(&done);
    }
    release();
    return 0;
}

static void start_worker(Worker *worker) {
#ifdef _WIN32
    InitializeConditionVariable(&worker->wake);
    worker->thread = (HANDLE)_beginthreadex(0, WORKER_STACK, worker_main, worker,
                                            STACK_SIZE_PARAM_IS_A_RESERVATION, 0);
    if (!worker->thread) fast_rt_panic("parallel: cannot start worker");
#else
    pthread_attr_t attr;
    if (pthread_cond_init(&worker->wake, 0) ||
        pthread_attr_init(&attr) ||
        pthread_attr_setstacksize(&attr, WORKER_STACK) ||
        pthread_create(&worker->thread, &attr, worker_main, worker))
        fast_rt_panic("parallel: cannot start worker");
    pthread_attr_destroy(&attr);
#endif
}

void fast_rt_parallel(int64_t workers, int64_t count, Range run,
                      const void *captures, void *out, int64_t pipe) {
    if (workers < 1 || workers > MAX_PARTICIPANTS)
        fast_rt_panic("parallel: workers must be in 1..64");
    if (pipe && (workers != 2 || count != 2)) fast_rt_panic("channel: invalid scope");
    if (count <= 0) return;
    if (workers > count) workers = count;
    if (workers == 1) {
        run(captures, out, 0, count);
        return;
    }
    unsigned helpers = (unsigned)workers - 1;
    uint64_t grain = (uint64_t)count / (8 * workers);
    if (!grain) grain = 1;
    Job job = { .run = run, .captures = captures, .out = out,
                .n = (uint64_t)count, .grain = grain, .pipe = pipe != 0 };
    atomic_init(&job.next, grain * workers);
    if (pipe) {
        atomic_store_explicit(&channel.read, 0, memory_order_relaxed);
        atomic_store_explicit(&channel.write, 0, memory_order_relaxed);
        channel.received = 0;
    }

    /* Publication and completion both pass through the same mutex. A
       worker can miss a wakeup but cannot miss its non-NULL job. */
    acquire();
    while ((unsigned)started < helpers) start_worker(&pool[started++]);
    pending = (int)helpers;
    for (unsigned i = 0; i < helpers; ++i) {
        pool[i].job = &job;
        signal_one(&pool[i].wake);
    }
    release();
    execute(&job, helpers);
    acquire();
    while (pending) wait_for(&done);
    release();
}

void fast_rt_parallel_shutdown(void) {
    acquire();
    stopping = 1;
    for (int i = 0; i < started; ++i) signal_one(&pool[i].wake);
    release();
    for (int i = 0; i < started; ++i) {
#ifdef _WIN32
        if (WaitForSingleObject(pool[i].thread, INFINITE) != WAIT_OBJECT_0)
            fast_rt_panic("parallel: worker join failed");
        CloseHandle(pool[i].thread);
#else
        if (pthread_join(pool[i].thread, 0)) fast_rt_panic("parallel: worker join failed");
        pthread_cond_destroy(&pool[i].wake);
#endif
    }
}
