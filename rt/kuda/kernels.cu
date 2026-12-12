// Shared source for the KUDA CPU simulator and the Linux CUDA backend.
#ifdef KUDA_SIM
#include "kuda_sim_shim.h"
#undef __global__
#ifdef KUDA_DESCRIPTORS
#define __global__ KUDA_ENTRY
#else
#define __global__ static
#endif
#else
#include "device.h"
#endif
#include "upstream/ops/vec_add.cu"
#include "upstream/ops/vec_mul.cu"
#include "upstream/ops/silu_mul.cu"
#include "upstream/ops/sigmoid_mul.cu"
#include "upstream/ops/softmax.cu"
#include "upstream/ops/rmsnorm.cu"
#include "upstream/ops/rope_neox_part.cu"
#include "upstream/ops/ssm_conv.cu"
#include "upstream/ops/gated_delta.cu"

// BF16 storage with FP32 arithmetic also works on pre-Ampere devices.
static __device__ inline float bf(const void *p, int i) {
    union {
        uint32_t u;
        float f;
    } bits;
    bits.u = (uint32_t)((const uint16_t *)p)[i] << 16;
    return bits.f;
}

#ifdef __cplusplus
extern "C" {
#endif

// A or B may be transposed without materialising a copy. B can contain
// frozen BF16 weights. Each block computes one 16 x 16 output tile.
__global__ void mm(const float *a, const float *b, float *c, int m, int n, int k, int flags) {
#ifdef KUDA_SIM
    cpu_mm(a, b, c, m, n, k, flags);
#else
    __shared__ float x[16][17], y[16][17];
    int tx = threadIdx.x, ty = threadIdx.y;
    int row = blockIdx.y * 16 + ty, col = blockIdx.x * 16 + tx;
    float v = 0;
    for (int t = 0; t < k; t += 16) {
        if (flags & 1) {
            int r = blockIdx.y * 16 + tx;
            x[tx][ty] = r < m && t + ty < k ? a[(t + ty) * m + r] : 0;
        } else {
            x[ty][tx] = row < m && t + tx < k ? a[row * k + t + tx] : 0;
        }
        int j = blockIdx.x * 16 + ty;
        int ix = (flags & 2) ? j * k + t + tx : (t + ty) * n + col;
        int ok = (flags & 2) ? j < n && t + tx < k : col < n && t + ty < k;
        float w = ok ? (flags & 4 ? bf(b, ix) : b[ix]) : 0;
        if (flags & 2)
            y[tx][ty] = w;
        else
            y[ty][tx] = w;
        __syncthreads();
#pragma unroll
        for (int i = 0; i < 16; ++i)
            v += x[ty][i] * y[i][tx];
        __syncthreads();
    }
    if (row < m && col < n)
        c[row * n + col] = v;
#endif
}

#include "train.cu"

#ifdef __cplusplus
}
#endif
