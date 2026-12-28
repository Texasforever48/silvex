// SPDX-License-Identifier: GPL-3.0-or-later
// Shared synthetic geometry. No game data or engine process is involved.
#pragma once
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "native-position-tiles.h"

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #expr); exit(1); \
} } while (0)

enum {
    Jobs = 64, MaxTriangles = 513, Vertices = 257, DiagWords = 8,
    VBStep = 16 * Vertices + 64, IBStep = 6208, PoolStep = 18560,
    VBBytes = Jobs * VBStep, IBBytes = Jobs * IBStep, PoolBytes = 64 + Jobs * PoolStep + 64,
    Canary = 0xa5
};
_Static_assert(NativePosWords == 20 && NativePosWidth == 512 && NativePosCapacity == 128,
               "Review fixture for a new command or tile layout");
_Static_assert(16 + 12 * MaxTriangles <= IBStep && 40 + 36 * MaxTriangles < PoolStep,
               "Guard space required");

typedef struct {
    uint64_t words[Jobs * NativePosWords];
    unsigned jobs, triangles, tiles;
    uint8_t expected[PoolBytes];
    uint32_t diag[DiagWords];
} Fixture;

// o[0..5] are the copy operands, g[0..12] the geometry. Nonzero base,
// area and first exercise all three contributions to the destination.
static void fixture(Fixture *f, uint8_t *vb, uint8_t *ib, uint64_t vertex,
                    uint64_t index, uint64_t pool, unsigned jobs, const unsigned *counts)
{
    CHECK(f && vb && ib && jobs && jobs <= Jobs);
    memset(f, 0, sizeof *f);
    memset(f->expected, Canary, PoolBytes);
    memset(vb, 0xcc, VBBytes);
    memset(ib, 0xdd, IBBytes);
    f->jobs = jobs;
    for (unsigned j = 0; j < jobs; ++j) {
        unsigned n = counts[j], stride = (j & 2) ? 16 : 12, size = (j & 1) ? 4 : 2;
        CHECK(n && n <= MaxTriangles);
        f->triangles += n;
        f->tiles += n > 512 ? 2 : 1;
        uint64_t *w = f->words + NativePosWords*j, *o = w+1, *g = o+6;
        *w = (20u << 16) | 33u;
        o[0] = pool;
        o[1] = 64;
        o[2] = PoolStep*j + 4;
        o[3] = j % 2;
        o[4] = Vertices;
        g[0] = vertex;
        g[1] = VBStep*j + 4*(1 + j%3);
        g[2] = stride;
        g[3] = 30; // float3
        g[4] = index;
        g[5] = IBStep*j + size*(1 + j%4);
        g[6] = size / 2;
        g[7] = n;
        uint8_t *src = vb + g[1], *indices = ib + g[5];
        for (unsigned i = 0; i < Vertices; ++i) {
            float v[3] = {(float)(Vertices*j + i), i ? -(float)i : 125000.0f, (float)j + 0.25f};
            memcpy(src + stride*i, v, sizeof v);
        }
        // Build the oracle from each original geometry in input order,
        // independently of both the tile planner and its shader routing.
        uint8_t *dst = f->expected + 64 + j*PoolStep + 4 + 36*(j%2);
        for (unsigned k = 0; k < 3*n; ++k) {
            uint32_t i = (k*5 + j*17) % Vertices;
            // If a 32-bit index were narrowed to 16 bits, this would select
            // vertex 2 instead of the last vertex required by the clamp.
            if (k % 41 == 0) i = size == 2 ? UINT16_MAX : 0x10002u;
            memcpy(indices + k*size, &i, size);
            if (i >= Vertices) i = Vertices-1;
            f->diag[5] += !i;
            memcpy(dst + k*12, src + i*stride, 12);
        }
    }
}

static void check_output(const Fixture *f, const uint8_t *pool, const uint32_t *diag)
{
    if (memcmp(pool, f->expected, PoolBytes)) {
        size_t i = 0;
        while (i < PoolBytes && pool[i] == f->expected[i]) ++i;
        fprintf(stderr, "position pool mismatch at byte %zu\n", i);
        exit(1);
    }
    CHECK(!memcmp(diag, f->diag, sizeof f->diag));
}
