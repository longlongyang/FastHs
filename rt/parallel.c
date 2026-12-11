/* Scoped parallelism. Only the FastHs owner thread submits work. R11
   excludes nested submission, region allocation and mutable captures.
   Neither a task nor its borrowed arguments can survive the join. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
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
#define INDEX_MASK (UINT64_MAX >> 1)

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

typedef void (*Range)(const void *captures, void *out, int64_t lo, int64_t hi);
#include "parallel_cpu.inc"

/* A slot transfers ownership twice per lap. Its data is written only
   after an acquire of empty, and read only after an acquire of full.
   A read-mostly close flag per endpoint avoids a hot shared cursor. */
typedef struct {
    _Atomic uint64_t full;
    int64_t data;
} Slot;
static struct {
    _Alignas(64) uint64_t write;
    _Alignas(64) uint64_t read;
    int64_t received;
    _Alignas(64) _Atomic uint64_t closed;
    _Alignas(64) Slot slot[CHANNEL_SIZE];
} channel;
#define PRODUCER_DONE 1u
#define CONSUMER_DONE 2u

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

static void wait_slot(_Atomic uint64_t *flag, uint64_t seen, unsigned *tries) {
#if FH_X86
    if (features.monitor && *tries >= 32 && *tries < 256) {
        ++*tries;
        monitor_slot(flag, seen);
        return;
    }
#endif
    backoff(tries);
}

int64_t fast_rt_channel_send(int64_t value) {
    if (role != PRODUCER) fast_rt_panic("channel: send outside producer");
    uint64_t w = channel.write;
    Slot *slot = &channel.slot[w % CHANNEL_SIZE];
    unsigned tries = 0;
    for (;;) {
        if (atomic_load_explicit(&channel.closed, memory_order_acquire) & CONSUMER_DONE) return 0;
        if (!atomic_load_explicit(&slot->full, memory_order_acquire)) break;
        wait_slot(&slot->full, 1, &tries);
    }
    slot->data = value;
    atomic_store_explicit(&slot->full, 1, memory_order_release);
    channel.write = (w + 1) & INDEX_MASK;
    return 1;
}

int64_t fast_rt_channel_receive(void) {
    if (role != CONSUMER) fast_rt_panic("channel: receive outside consumer");
    uint64_t r = channel.read;
    Slot *slot = &channel.slot[r % CHANNEL_SIZE];
    unsigned tries = 0;
    while (!atomic_load_explicit(&slot->full, memory_order_acquire)) {
        if (atomic_load_explicit(&channel.closed, memory_order_acquire) & PRODUCER_DONE) {
            /* Closing publishes all preceding slot writes. Recheck the
               slot after observing close so EOF cannot pass a message. */
            if (atomic_load_explicit(&slot->full, memory_order_acquire)) break;
            channel.received = 0;
            return 0;
        }
        wait_slot(&slot->full, 0, &tries);
    }
    int64_t value = slot->data;
    atomic_store_explicit(&slot->full, 0, memory_order_release);
    channel.read = (r + 1) & INDEX_MASK;
    channel.received = 1;
    return value;
}

int64_t fast_rt_channel_received(void) {
    if (role != CONSUMER) fast_rt_panic("channel: status outside consumer");
    return channel.received;
}



/* A fixed-size deque per participant. An owner takes from the low end
   and thieves take from the high end. Both indices are in ONE CAS word.
   No push, wrap or reuse occurs before join, so there is no ABA window. */
#define SLICES 8u
typedef struct {
    _Alignas(64) _Atomic unsigned ends;
    _Atomic int node;
    uint64_t base, size;
    unsigned parts;
} Queue;

typedef struct {
    Range run;
    const void *captures;
    void *out;
    unsigned participants;
    int pipe, reduce;
    Queue queues[MAX_PARTICIPANTS];
} Job;

static uint64_t split(uint64_t n, unsigned i, unsigned parts) {
    /* floor(i*n/parts) without overflowing the 64-bit product. */
    return (n / parts) * i + (n % parts) * i / parts;
}

static void prepare_queue(Queue *q, uint64_t base, uint64_t size) {
    q->base = base;
    q->size = size;
    q->parts = size < SLICES ? (unsigned)size : SLICES;
    /* Reserve slice zero for its owner. */
    atomic_init(&q->ends, 1u | (q->parts << 8));
    atomic_init(&q->node, -1);
}

static unsigned take_slice(Queue *q, int steal) {
    unsigned old = atomic_load_explicit(&q->ends, memory_order_relaxed);
#if FH_X86
    if (steal && features.rtm && (old & 255) != (old >> 8)) {
        unsigned part = try_rtm_steal(&q->ends);
        if (part != ~0u) return part;
    }
#endif
    for (;;) {
        unsigned lo = old & 255, hi = old >> 8;
        if (lo == hi) return 0;
        unsigned next = steal ? old - 256 : old + 1;
        if (atomic_compare_exchange_weak_explicit(&q->ends, &old, next,
                memory_order_relaxed, memory_order_relaxed)) return steal ? hi-1 : lo;
    }
}

static void run_slice(Job *job, Queue *q, unsigned part, void *out) {
    uint64_t lo = q->base + split(q->size, part, q->parts);
    uint64_t hi = q->base + split(q->size, part+1, q->parts);
    job->run(job->captures, out, (int64_t)lo, (int64_t)hi);
}

/* NUMA information is advisory. Unknown or migrating participants
   cannot cause a missed range: every owner always drains its own queue. */
static void steal_work(Job *job, unsigned id, int node, void *out) {
    unsigned count = job->participants;
    for (int pass = node < 0; pass < 2; ++pass) {
        for (unsigned i = 1; i < count; ++i) {
            Queue *victim = &job->queues[(id+i)%count];
            int other = atomic_load_explicit(&victim->node, memory_order_relaxed);
            if (node >= 0 && (other != node) != pass) continue;
            unsigned part;
            while ((part = take_slice(victim, 1))) run_slice(job, victim, part, out);
        }
    }
}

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
        atomic_fetch_or_explicit(&channel.closed, id ? CONSUMER_DONE : PRODUCER_DONE, memory_order_release);
        role = OUTSIDE;
        return;
    }
    uint64_t partial = 0;
    void *out = job->reduce ? &partial : job->out;
    Queue *q = &job->queues[id];
    int node = current_node();
    atomic_store_explicit(&q->node, node, memory_order_relaxed);
    run_slice(job, q, 0, out);
    unsigned part;
    while ((part = take_slice(q, 0))) run_slice(job, q, part, out);
    if (q->parts > 1 || job->queues[job->participants - 1].parts > 1)
        steal_work(job, id, node, out);
    if (job->reduce) ((uint64_t *)job->out)[id] = partial;
}

#ifdef _WIN32
static unsigned __stdcall worker_main(void *arg)
#else
static void *worker_main(void *arg)
#endif
{
    Worker *self = arg;
    place_helper((unsigned)(self - pool));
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

static void schedule(int64_t workers, int64_t count, Range run,
                     const void *captures, void *out, int pipe, int reduce) {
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
    detect_features();
    if (!started) remember_caller();
    Job job;
    job.run = run;
    job.captures = captures;
    job.out = out;
    job.participants = (unsigned)workers;
    job.pipe = pipe;
    job.reduce = reduce;
    if (!pipe) {
        for (unsigned i = 0; i < job.participants; ++i) {
            uint64_t lo = split(count, i, job.participants);
            uint64_t hi = split(count, i+1, job.participants);
            prepare_queue(&job.queues[i], lo, hi-lo);
        }
    }
    if (pipe) {
        /* Only an early return can leave published slots. Both endpoints
           have joined before reuse. Reset just the abandoned window. */
        while (channel.read != channel.write) {
            atomic_store_explicit(&channel.slot[channel.read % CHANNEL_SIZE].full, 0, memory_order_relaxed);
            channel.read = (channel.read+1) & INDEX_MASK;
        }
        channel.read = channel.write = 0;
        atomic_store_explicit(&channel.closed, 0, memory_order_relaxed);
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

void fast_rt_parallel(int64_t workers, int64_t count, Range run,
                      const void *captures, void *out, int64_t pipe) {
    schedule(workers, count, run, captures, out, pipe != 0, 0);
}

uint64_t fast_rt_sum(int64_t workers, int64_t count, Range run, const void *captures) {
    uint64_t partial[MAX_PARTICIPANTS] = {0};
    schedule(workers, count, run, captures, partial, 0, 1);
    uint64_t result = 0;
    for (int64_t i = 0; i < workers && i < count; ++i) result += partial[i];
    return result;
}

/* The polynomial kernel takes constant work for the entire range.
   Still enforce the same scope constraints, even for an empty range. */
uint64_t fast_rt_series(int64_t workers, int64_t count, Range run, const void *captures) {
    uint64_t partial = 0;
    if (workers < 1 || workers > MAX_PARTICIPANTS)
        fast_rt_panic("parallel: workers must be in 1..64");
    if (count > 0) run(captures, &partial, 0, count);
    return partial;
}

/* Sum n values of a proven degree <= 2 polynomial in Z/(2^64).
   Cancel factors BEFORE modular multiplication, never divide a wrapped
   product. n is positive and a,b,c are p(lo), p(lo+1), p(lo+2). */
uint64_t fast_rt_quadratic(uint64_t n, uint64_t a, uint64_t b, uint64_t c) {
    if (n < 3) return n == 2 ? a+b : (n ? a : 0);
    uint64_t x = n, y = n-1, z = n-2;
    if (x & 1) y /= 2; else x /= 2;
    uint64_t choose2 = x * y;
    if (x%3 == 0) x /= 3;
    else if (y%3 == 0) y /= 3;
    else z /= 3;
    return n*a + choose2*(b-a) + x*y*z*(c-b-b+a);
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
