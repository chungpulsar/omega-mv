// SPDX-License-Identifier: MIT
__global__ void vector(const unsigned int *a, const unsigned int *b, unsigned int *c, unsigned int n) {
    unsigned int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx < n) { c[idx] = a[idx] + b[idx]; }
}
