// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise the production command parser, planner and selector on the CPU.
#include "positions.h"

static Fixture f;
static uint8_t vb[VBBytes], ib[IBBytes], output[PoolBytes], touched[PoolBytes/4];
static NativeIndexSource sources[] = {{0}, {UINT64_C(0x100000000), VBBytes},
                                     {UINT64_C(0x200000000), IBBytes}};
static NativeIndexSource resolve(uint64_t handle)
{
    return handle == 1 || handle == 2 ? sources[handle] : (NativeIndexSource){0};
}

static void invalid(void)
{
    unsigned n[] = {512, 513, 1};
    fixture(&f, vb, ib, 1, 2, 3, 3, n);
    NativePositionTile tiles[NativePosCapacity];
    uint64_t *w = f.words, *second = w + NativePosWords;
    const unsigned words = 3*NativePosWords;
    // A hazard ends this run. A later valid command may never skip over it.
    const struct { unsigned word; uint64_t value; } bad[] = {
        {0, 0}, {0, (19u<<16)|33}, {0, (20u<<16)|32},
        {1, 0}, {1, 4}, {2, 1}, {2, UINT64_MAX}, {3, 3}, {3, UINT64_MAX},
        {4, UINT64_MAX}, {5, 0}, {5, UINT64_MAX}, {6, 1}, {6, 2}, {6, 3},
        {7, 0}, {7, 3}, {7, 99}, {8, 2}, {8, VBBytes}, {8, UINT64_MAX},
        {9, 8}, {10, 25}, {11, 0}, {11, 3}, {11, 99}, {12, 2}, {12, IBBytes},
        {13, 0}, {13, 3}, {14, 0}, {14, UINT64_MAX}, {16, 11}
    };
    for (unsigned j = 0; j < sizeof bad/sizeof *bad; ++j) {
        uint64_t *p = second + bad[j].word, old = *p;
        *p = bad[j].value;
        NativePositionPlan a = native_position_plan(w, words, PoolBytes, tiles, resolve);
        CHECK(a.jobs == 1 && a.groups == 1 && a.lo == 68 && a.hi == 68+36*512);
        *p = old;
    }
    // Include a gap, exact adjacency, overlap by a word, and reversed order.
    uint64_t area = second[3];
    second[3] = 4 + 36*(512-1);
    CHECK(native_position_plan(w, words, PoolBytes, tiles, resolve).jobs == 3);
    second[3] -= 4;
    CHECK(native_position_plan(w, words, PoolBytes, tiles, resolve).jobs == 1);
    second[3] = area;
    uint64_t firstArea = w[3];
    w[3] = 3*PoolStep;
    CHECK(native_position_plan(w, words, PoolBytes, tiles, resolve).jobs == 1);
    w[3] = firstArea;
    for (unsigned length = 0; length <= words; ++length)
        CHECK(native_position_plan(w, length, PoolBytes, tiles, resolve).jobs == length/20);
    CHECK(!native_position_plan(w, words, 68+36*512-1, tiles, resolve).jobs);
    CHECK(native_position_plan(w, words, 68+36*512, tiles, resolve).jobs == 1);

    // A 16-bit index at the end must fit as a complete dword for the
    // generic decoder as well. Test the exact last accessible XYZ triple.
    uint64_t *tail = second + NativePosWords;
    tail[12] = 0;
    sources[2].bytes = 6;
    CHECK(!native_position_plan(tail, 20, PoolBytes, tiles, resolve).jobs);
    sources[2].bytes = 8;
    sources[1].bytes = tail[8] + (Vertices-1)*16 + 12;
    CHECK(native_position_plan(tail, 20, PoolBytes, tiles, resolve).jobs == 1);
    --sources[1].bytes;
    CHECK(!native_position_plan(tail, 20, PoolBytes, tiles, resolve).jobs);
    sources[1].bytes = VBBytes;
    sources[2].bytes = IBBytes;
    CHECK(!native_position_limit((NativeIndexSource){1, 100}, 0));
    CHECK(!native_position_limit((NativeIndexSource){UINT64_MAX-3, 8}, 0));
    CHECK(!native_position_limit((NativeIndexSource){16, 16}, 16));

    // Capacity is a hard boundary, including when only half a job fits.
    uint64_t stream[129*20];
    for (unsigned j=0; j<129; ++j) {
        uint64_t *p = stream + j*20;
        memcpy(p, w, 20*sizeof *p);
        p[3] = 36*512*j;
    }
    CHECK(native_position_plan(stream, 129*20, UINT32_MAX, tiles, resolve).jobs == 128);
    stream[127*20+14] = 513;
    CHECK(native_position_plan(stream, 129*20, UINT32_MAX, tiles, resolve).jobs == 127);
    printf("CPU rejected %zu bad commands. Prefix, overlap, capacity and bounds verified.\n",
           sizeof bad/sizeof *bad);
}

// Walk segment markers from left to right, independently of the shader's
// popcount/clz routing. Recover every original descriptor exactly once and
// verify FIFO order for ties. Distinct sizes may move only inside this run.
static void replay(const NativePositionTile *src, unsigned count,
                   const NativePositionTile *tiles, NativePositionGrid grid)
{
    unsigned seen[NativePosCapacity] = {0}, previous[13] = {0}, corners = 0;
    uint32_t diag[DiagWords] = {0};
    memset(output, Canary, sizeof output);
    memset(touched, 0, sizeof touched);
    CHECK(grid.groups && grid.groups <= count && grid.width && grid.width <= 384 && !(grid.width%32));
    for (unsigned j = 0; j < grid.groups; ++j) {
        NativePositionTile a = tiles[j];
        unsigned starts = a.layout >> 16, follower = (a.layout >> 8) & 255u, first = 0;
        CHECK(!(starts & 1u) && !(starts >> (grid.width/32)));
        for (unsigned seg = 0; seg < grid.width/32; ++seg) {
            if (starts & (1u << seg)) {
                CHECK(follower > grid.groups && follower <= count);
                a = tiles[--follower];
                CHECK(a.layout <= 3);
                first = seg;
            }
            if (first == seg) {
                a.layout &= 3;
                unsigned id = 0;
                while (id < count && src[id].dst != a.dst) ++id;
                CHECK(id < count && !seen[id] && !memcmp(src+id, &a, sizeof a));
                unsigned bucket = (3*a.count+127)/128;
                CHECK(bucket && bucket <= 12 && previous[bucket] <= id);
                previous[bucket] = id+1;
                seen[id] = 1;
            }
            unsigned begin = (seg-first)*128;
            for (unsigned k=begin; k<begin+128 && k<3*a.count; ++k) {
                unsigned size = (a.layout & 1) ? 4 : 2, stride = (a.layout & 2) ? 16 : 12;
                uint64_t io = a.ib - sources[2].base + size*k;
                CHECK(io <= IBBytes-size);
                uint32_t v = 0;
                memcpy(&v, ib + io, size);
                if (v > a.last) v = a.last;
                uint64_t vo = a.vb - sources[1].base + stride*v, dst = a.dst + 12ull*k;
                CHECK(vo <= VBBytes-12 && dst <= PoolBytes-12 && !(dst&3));
                for (unsigned word=0; word<3; ++word) CHECK(!touched[dst/4+word]++);
                memcpy(output+dst, vb+vo, 12);
                float y;
                memcpy(&y, vb+vo+4, 4);
                diag[5] += y > 100000.0f || y < -100000.0f;
                ++corners;
            }
        }
    }
    for (unsigned j=0; j<count; ++j) CHECK(seen[j] == 1);
    CHECK(corners == 3*f.triangles);
    check_output(&f, output, diag);
}

static unsigned run(unsigned jobs, const unsigned *counts)
{
    fixture(&f, vb, ib, 1, 2, 3, jobs, counts);
    NativePositionTile tiles[NativePosCapacity], original[NativePosCapacity];
    NativePositionPlan p = native_position_plan(f.words, jobs*20, PoolBytes, original, resolve);
    CHECK(p.jobs == jobs && p.groups == f.tiles);
    unsigned at = 0;
    for (unsigned j=0; j<jobs; ++j) {
        for (unsigned t=0; t<counts[j]; t+=512) {
            const NativePositionTile *a = original + at++;
            CHECK(a->layout == j%4 && a->count == (counts[j]-t > 512 ? 512 : counts[j]-t));
            CHECK(a->dst == 64 + PoolStep*j + 4 + 36*(j%2+t));
        }
    }
    CHECK(at == p.groups);
    size_t bytes = p.groups*sizeof *tiles;
    replay(original, p.groups, original, (NativePositionGrid){p.groups, 384});
    memcpy(tiles, original, bytes);
    NativePositionGrid g = native_position_select(tiles, p);
    if (g.groups == p.groups) CHECK(!memcmp(tiles, original, bytes));
    replay(original, p.groups, tiles, g);
    return g.groups;
}

int main(void)
{
    invalid();
    unsigned n[Jobs];
    for (unsigned j=0; j<Jobs; ++j) n[j] = 513;
    CHECK(run(Jobs, n) == 70 && f.tiles == 128);
    printf("CPU auto: 64 x 513 triangles, 128 -> 70 groups, %u corners verified\n", f.triangles*3);
    CHECK(run(5, n) == 10);
    CHECK(run(24, n) == 48);
    CHECK(run(25, n) == 50); // Selective pack must undo tentative head metadata.
    CHECK(run(3, (unsigned[]){511,512,513}) == 4);
    CHECK(run(6, (unsigned[]){1,42,43,127,128,129}) == 6);
    for (unsigned j=0; j<Jobs; ++j) n[j] = j < 40 ? 512 : 1 + (j%5)*40;
    CHECK(run(Jobs, n) < 64);
    printf("CPU: small, rollback, 511/512/513, mixed tails, 16/32-bit indices and 12/16-byte strides PASS\n");
    return 0;
}
