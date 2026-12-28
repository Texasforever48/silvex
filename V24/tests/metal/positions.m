// SPDX-License-Identifier: GPL-3.0-or-later
// A position-copy microbenchmark. One ordinary Metal command buffer per
// sample isolates the real production kernels from Wine and presentation.
#define _DARWIN_C_SOURCE
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>
#include <time.h>
#include <unistd.h>

static id<MTLDevice> device;
#define OBJ(h) ((__bridge id<MTLBuffer>)(void *)(uintptr_t)(h))
#include "positions.h"
#include "upstream.h"
#define rt_positions_args fallback_args
#define rt_positions_pipeline fallback_pipeline
#define RT_POSITIONS_SOURCE FALLBACK_SOURCE
#include "fallback.h"
#undef RT_POSITIONS_SOURCE
#undef rt_positions_pipeline
#undef rt_positions_args
_Static_assert(sizeof(struct rt_positions_args) == sizeof(struct fallback_args), "Argument ABI");

enum Route { Upstream, Fallback, Quads, Auto, Routes };
enum { Samples = 24, ArgStep = 256 };
static const char *names[Routes] = {"upstream-1.3-20", "v24-generic", "v24-quads", "v24-auto"};
static id<MTLCommandQueue> queue;
static id<MTLComputePipelineState> kernels[Routes];
static id<MTLBuffer> vb, ib, pool, args, diag;
static Fixture f;
typedef struct { double submit_us, gpu_us; unsigned groups, calls; } Result;

static void check_state(void)
{
    NSProcessInfo *process = NSProcessInfo.processInfo;
    if (process.thermalState != NSProcessInfoThermalStateNominal || process.lowPowerModeEnabled) {
        fprintf(stderr, "STOP thermal=%ld low_power=%d. Discard this run.\n",
                (long)process.thermalState, (int)process.lowPowerModeEnabled);
        exit(75);
    }
}

static void prepare(unsigned jobs, const unsigned *n)
{
    fixture(&f, vb.contents, ib.contents, (uintptr_t)(__bridge void *)vb,
            (uintptr_t)(__bridge void *)ib, (uintptr_t)(__bridge void *)pool, jobs, n);
}

// Match the upstream K_RT_POSITIONS bindings and 64-thread launch for
// indexed, untransformed Float3 geometry. Each job owns disjoint output.
static void generic(id<MTLComputeCommandEncoder> ce, enum Route route, Result *r)
{
    [ce setComputePipelineState:kernels[route]];
    for (unsigned j=0; j<f.jobs; ++j) {
        const uint64_t *o = f.words + j*20 + 1, *g = o+6;
        NSUInteger v = g[1] & ~15ull, i = g[5] & ~15ull;
        struct rt_positions_args a = {
            (uint32_t)g[7], (uint32_t)o[3], (uint32_t)o[2], (uint32_t)g[3], (uint32_t)g[2],
            (uint32_t)o[4], (uint32_t)(g[1]-v), (uint32_t)((vb.length-v)/4),
            (uint32_t)(g[6]*2), (uint32_t)(g[5]-i), (uint32_t)((ib.length-i)/4), 0
        };
        memcpy((uint8_t *)args.contents+j*ArgStep, &a, sizeof a);
        [ce setBuffer:vb offset:v atIndex:0];
        [ce setBuffer:ib offset:i atIndex:1];
        [ce setBuffer:vb offset:v atIndex:2];
        [ce setBuffer:pool offset:o[1] atIndex:3];
        [ce setBuffer:args offset:j*ArgStep atIndex:4];
        [ce setBuffer:diag offset:0 atIndex:5];
        unsigned groups = (a.triangles+63)/64;
        [ce dispatchThreadgroups:MTLSizeMake(groups,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];
        r->groups += groups;
        ++r->calls;
    }
}

static void tiled(id<MTLComputeCommandEncoder> ce, enum Route route, Result *r)
{
    NativePositionTile tiles[NativePosCapacity];
    NativePositionPlan plan = native_position_plan(f.words, f.jobs*NativePosWords,
                                                    pool.length, tiles, native_index_source);
    CHECK(plan.jobs == f.jobs && plan.jobs >= 2 && plan.groups == f.tiles);
    NativePositionGrid grid = {plan.groups, native_position_width};
    if (route == Auto) grid = native_position_select(tiles, plan);
    BOOL packed = grid.groups < plan.groups;
    // Keep all follower records, even though packed grids have fewer heads.
    memcpy(args.contents, tiles, plan.groups*sizeof *tiles);
    [ce setComputePipelineState:kernels[packed ? Auto : Quads]];
    [ce useResource:vb usage:MTLResourceUsageRead];
    [ce useResource:ib usage:MTLResourceUsageRead];
    [ce setBuffer:pool offset:0 atIndex:3];
    [ce setBuffer:args offset:0 atIndex:4];
    [ce setBuffer:diag offset:0 atIndex:5];
    [ce dispatchThreadgroups:MTLSizeMake(grid.groups,1,1) threadsPerThreadgroup:MTLSizeMake(grid.width,1,1)];
    r->groups = grid.groups;
    r->calls = 1;
}

static Result sample(enum Route route)
{
    @autoreleasepool {
        check_state();
        memset(pool.contents, Canary, PoolBytes);
        memset(diag.contents, 0, diag.length);
        memset(args.contents, 0, args.length);
        Result r = {0};
        uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
        CHECK(cb && ce);
        if (route <= Fallback) generic(ce, route, &r);
        else tiled(ce, route, &r);
        [ce endEncoding];
        [cb commit];
        r.submit_us = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-start)/1000.0;
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) {
            fprintf(stderr, "%s command failed: %s\n", names[route],
                    cb.error.localizedDescription.UTF8String ?: "no details");
            exit(1);
        }
        CHECK(cb.GPUStartTime > 0 && cb.GPUEndTime > cb.GPUStartTime);
        r.gpu_us = (cb.GPUEndTime - cb.GPUStartTime)*1e6;
        check_output(&f, pool.contents, diag.contents);
        check_state();
        return r;
    }
}

static int compare(const void *a, const void *b)
{
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static void benchmark(void)
{
    // Counterbalance trial position and immediate predecessor over four rounds.
    const enum Route order[4][Routes] = {
        {Upstream, Fallback, Auto, Quads}, {Fallback, Quads, Upstream, Auto},
        {Quads, Auto, Fallback, Upstream}, {Auto, Upstream, Quads, Fallback}
    };
    double cpu[Routes][Samples], gpu[Routes][Samples];
    unsigned hits[Routes] = {0};
    const unsigned expected[Routes] = {9*Jobs, 9*Jobs, 128, 70};
    unsigned counts[Jobs];
    for (unsigned j=0; j<Jobs; ++j) counts[j] = 513;
    prepare(Jobs, counts);
    for (unsigned k=0; k<Routes; ++k) CHECK(sample(k).groups == expected[k]);
    usleep(30000);
    printf("workload=64x513 triangles=%u diag5=%u warmups=1 per_route=%d thermal=nominal low_power=0\n",
           f.triangles, f.diag[5], Samples);
    puts("round,order,route,dispatches,groups,cpu_submit_us,gpu_command_us");
    for (unsigned i=0; i<Samples; ++i) {
        for (unsigned j=0; j<Routes; ++j) {
            enum Route k = order[i%4][j];
            Result r = sample(k);
            CHECK(r.groups == expected[k] && r.calls == (k <= Fallback ? Jobs : 1));
            ++hits[k];
            cpu[k][i] = r.submit_us;
            gpu[k][i] = r.gpu_us;
            printf("%u,%u,%s,%u,%u,%.3f,%.3f\n", i+1, j+1, names[k], r.calls,
                   r.groups, r.submit_us, r.gpu_us);
        }
        usleep(i%4 == 3 ? 60000 : 15000);
    }
    check_state();
    unsigned a = Samples/2-1, b = Samples/2, p95 = (Samples*95+99)/100-1;
    for (unsigned k=0; k<Routes; ++k) {
        qsort(cpu[k], Samples, sizeof(double), compare);
        qsort(gpu[k], Samples, sizeof(double), compare);
        printf("%s validated=%u/%u cpu_submit_us median=%.3f p95=%.3f gpu_command_us median=%.3f p95=%.3f\n",
               names[k], hits[k], Samples, (cpu[k][a]+cpu[k][b])/2, cpu[k][p95],
               (gpu[k][a]+gpu[k][b])/2, gpu[k][p95]);
    }
}

int main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        check_state();
        device = MTLCreateSystemDefaultDevice();
        CHECK(device && device.hasUnifiedMemory && device.supportsRaytracing &&
              [device supportsFamily:MTLGPUFamilyApple10] && [device supportsFamily:MTLGPUFamilyMetal4]);
        printf("device=%s system=%s; offscreen position copies only\n",
               device.name.UTF8String, NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String);
        queue = [device newCommandQueue];
        vb = [device newBufferWithLength:VBBytes options:MTLResourceStorageModeShared];
        ib = [device newBufferWithLength:IBBytes options:MTLResourceStorageModeShared];
        pool = [device newBufferWithLength:PoolBytes options:MTLResourceStorageModeShared];
        args = [device newBufferWithLength:Jobs*ArgStep options:MTLResourceStorageModeShared];
        diag = [device newBufferWithLength:DiagWords*4 options:MTLResourceStorageModeShared];
        CHECK(queue && vb && ib && pool && args && diag);
        kernels[Upstream] = rt_positions_pipeline();
        check_state();
        kernels[Fallback] = fallback_pipeline();
        check_state();
        kernels[Quads] = native_position_pipeline(device);
        kernels[Auto] = native_position_packed_pipeline;
        CHECK(native_position_fit_on == 4 && native_position_width == 384);
        for (unsigned k=0; k<Routes; ++k)
            CHECK(kernels[k] && kernels[k].maxTotalThreadsPerThreadgroup >= (k <= Fallback ? 64u : 384u));

        // Untimed checks include packed mixed tails and two unmerged grids.
        prepare(3, (unsigned[]){511,512,513});
        for (unsigned k=0; k<Routes; ++k) CHECK(sample(k).groups == (k <= Fallback ? 25u : 4u));
        prepare(6, (unsigned[]){1,42,43,127,128,129});
        for (unsigned k=0; k<Routes; ++k) CHECK(sample(k).groups == (k <= Fallback ? 10u : 6u));
        unsigned mixed[Jobs];
        for (unsigned j=0; j<Jobs; ++j) mixed[j] = j < 40 ? 512 : 1 + (j%5)*40;
        prepare(Jobs, mixed);
        for (unsigned k=0; k<Routes; ++k) {
            Result r = sample(k);
            if (k == Auto) CHECK(r.groups < Jobs);
        }
        puts("Offscreen Metal: boundary, small and mixed output and diagnostics PASS");
        benchmark();
        puts("Offscreen Metal position copies PASS");
    }
    return 0;
}
