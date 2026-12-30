// SPDX-License-Identifier: GPL-3.0-or-later
// Offscreen Metal regression test for the native 1:1 finish. Uses synthetic textures.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static id<MTLDevice> device;
// These command encoders bind all resources directly, without a Metal 4 residency set.
static void make_resident(id<MTLResource> resource) { (void)resource; }
#include "../bridge/native-aa.h"

#define CHECK(c) do { if (!(c)) { fprintf(stderr, "native-aa line %d: %s\n", __LINE__, #c); exit(1); } } while (0)
enum { W = 64, H = 64 };
typedef struct { __fp16 r, g, b, a; } Pixel;
static Pixel source[H][W], result[H][W];
static uint32_t words[H][W];
static id<MTLCommandQueue> queue;
static id<MTLTexture> input, depth, output, packed;

static id<MTLTexture> texture(MTLPixelFormat format, MTLTextureUsage usage, MTLStorageMode storage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                      width:W height:H mipmapped:NO];
    d.usage = usage;
    d.storageMode = storage;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    CHECK(t);
    return t;
}

static void finish(id<MTLCommandBuffer> cb)
{
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.error) fprintf(stderr, "%s\n", cb.error.description.UTF8String);
    CHECK(cb.status == MTLCommandBufferStatusCompleted);
}

static void prepare(void)
{
    input = texture(MTLPixelFormatRGBA16Float, MTLTextureUsageShaderRead, MTLStorageModeShared);
    output = texture(MTLPixelFormatRGBA16Float, MTLTextureUsageShaderWrite, MTLStorageModeShared);
    packed = texture(MTLPixelFormatR32Uint, MTLTextureUsageShaderWrite, MTLStorageModeShared);
    depth = texture(MTLPixelFormatDepth32Float, MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget,
                    MTLStorageModePrivate);
    CHECK(native_aa_sky_depth(depth, 8, W, H));
    CHECK(!native_aa_sky_depth(depth, 0, W, H));
    CHECK(!native_aa_sky_depth(depth, 8, W / 2, H));
    CHECK(!native_aa_sky_depth(depth, 8, W, H / 2));
    CHECK(!native_aa_sky_depth(input, 8, W, H));
    CHECK(!native_aa_sky_depth(nil, 8, W, H));

    // A black and white staircase and one warm swatch across a reverse-Z horizon.
    float z[H][W];
    for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) {
        float v = x >= 8 + y / 2;
        source[y][x] = x < 48 ? (Pixel){v, v, v, 1} : (Pixel){.92f, .82f, .67f, 1};
        z[y][x] = y < H / 2 ? 0.f : .02f;
    }
    [input replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:source bytesPerRow:sizeof source[0]];
    id<MTLBuffer> values = [device newBufferWithBytes:z length:sizeof z options:MTLResourceStorageModeShared];
    CHECK(values);
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    CHECK(blit);
    [blit copyFromBuffer:values sourceOffset:0 sourceBytesPerRow:sizeof z[0] sourceBytesPerImage:sizeof z
              sourceSize:MTLSizeMake(W, H, 1) toTexture:depth destinationSlice:0 destinationLevel:0
       destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    finish(cb);
}

static void draw(bool sky, bool detail, float daylight)
{
    struct { uint32_t w, h; float sharpness, daylight; } args = {W, H, .35f, daylight};
    for (int pack = 0; pack <= 1; ++pack) {
        id<MTLComputePipelineState> ps = native_aa_variant(pack, sky, detail);
        CHECK(ps && native_grade_table());
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        CHECK(enc);
        [enc setComputePipelineState:ps];
        [enc setBytes:&args length:sizeof args atIndex:0];
        [enc setTexture:input atIndex:0];
        [enc setTexture:(pack ? packed : output) atIndex:1];
        [enc setTexture:native_grade_table() atIndex:2];
        if (sky) [enc setTexture:depth atIndex:3];
        [enc dispatchThreadgroups:MTLSizeMake(W / 8, H / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [enc endEncoding];
        finish(cb);
    }
    MTLRegion area = MTLRegionMake2D(0, 0, W, H);
    [output getBytes:result bytesPerRow:sizeof result[0] fromRegion:area mipmapLevel:0];
    [packed getBytes:words bytesPerRow:sizeof words[0] fromRegion:area mipmapLevel:0];
    for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) {
        Pixel p = result[y][x];
        CHECK(p.a == 1);
        float rgb[] = {p.r, p.g, p.b};
        uint32_t u = words[y][x];
        float step = ldexpf(1.f, (int)(u >> 27) - 24);
        // Half a shared-exponent step plus the rounding of the half-float reference.
        for (int k = 0; k < 3; ++k) {
            float decoded = step * ((u >> (9 * k)) & 511);
            CHECK(isfinite(rgb[k]) && rgb[k] >= 0);
            CHECK(fabsf(decoded - rgb[k]) <= .502f * step + .0005f * rgb[k] + 1.e-7f);
        }
    }
}

// Compare binary inputs and the finished picture to the area inside each pixel.
// Integrate 64 horizontal slices per pixel. Width zero denotes a half-plane.
static double coverage(int x, int y, int run, int width)
{
    double area = 0;
    for (int k = 0; k < 64; ++k) {
        double left = 7.5 + (y + (k + .5) / 64.) / run;
        double right = width ? left + width : W;
        area += fmax(0, fmin(x + 1, right) - fmax(x, left));
    }
    return area / 64;
}

static void edges(int width)
{
    double before = 0, after = 0, worst = 0;
    for (int run = 1; run <= 5; ++run) {
        for (int mode = 0; mode < 8; ++mode) @autoreleasepool {
            double expected = 0, measured = 0;
            for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) {
                int d = x - 8 - y / run;
                float v = (d >= 0 && (!width || d < width)) ^ (mode & 1);
                int i = mode & 2 ? W - 1 - x : x, j = mode & 1 ? H - 1 - y : y;
                source[mode & 4 ? i : j][mode & 4 ? j : i] = (Pixel){v, v, v, 1};
            }
            [input replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:source bytesPerRow:sizeof source[0]];
            draw(false, true, 0);
            for (int y = 4; y < 50; ++y) for (int x = 0; x < W; ++x) {
                int i = mode & 2 ? W - 1 - x : x, j = mode & 1 ? H - 1 - y : y;
                int u = mode & 4 ? j : i, v = mode & 4 ? i : j;
                double target = coverage(x, y, run, width);
                double a = source[v][u].r, b = result[v][u].r;
                if (mode & 1) { a = 1 - a; b = 1 - b; }
                before += (a - target) * (a - target);
                after += (b - target) * (b - target);
                expected += target;
                measured += b;
            }
            worst = fmax(worst, fabs(measured / expected - 1));
        }
    }
    printf("width=%d coverage RMS error reduction %.2f%%, max integrated coverage drift %.4f%%\n",
           width, 100 * (1 - sqrt(after / before)), 100 * worst);
    CHECK(after < before && worst < .01);
}

// What the pass costs on this Mac, at the sizes it runs at.
static void cost(int w, int h)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> from = [device newTextureWithDescriptor:d], to = [device newTextureWithDescriptor:d];
    CHECK(from && to);
    Pixel *row = malloc(sizeof(Pixel) * w * h);
    for (int i = 0; i < w * h; ++i) { float v = ((i % w) / 7 + i / w / 5) % 3 * .4f; row[i] = (Pixel){v, v * .9f, v * .8f, 1}; }
    [from replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:row bytesPerRow:sizeof(Pixel) * w];
    free(row);
    struct { uint32_t w, h; float sharpness, daylight; } args = {w, h, .35f, 0};
    double best = 1;
    for (int i = 0; i < 40; ++i) @autoreleasepool {
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        [enc setComputePipelineState:native_aa_variant(false, false, true)];
        [enc setBytes:&args length:sizeof args atIndex:0];
        [enc setTexture:from atIndex:0]; [enc setTexture:to atIndex:1]; [enc setTexture:native_grade_table() atIndex:2];
        [enc dispatchThreadgroups:MTLSizeMake((w + 7) / 8, (h + 7) / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [enc endEncoding];
        finish(cb);
        best = fmin(best, cb.GPUEndTime - cb.GPUStartTime);
    }
    printf("%dx%d: %.2f ms on the GPU\n", w, h, best * 1000);
}

int main(void)
{
    @autoreleasepool {
        CHECK(native_aa_eligible(1920,1080,1920,1080, true,false,false,false,false));
        CHECK(native_aa_eligible(2560,1440,2560,1440, true,false,false,true,true));
        CHECK(!native_aa_eligible(1264,720,1920,1080, true,false,false,true,true));
        CHECK(!native_aa_eligible(1920,1080,1920,1080, true,false,false,true,false));
        CHECK(!native_aa_eligible(1920,1080,1920,1080, false,false,false,true,true));
        CHECK(!native_aa_eligible(1920,1080,1920,1080, true,true,false,true,true));
        CHECK(!native_aa_eligible(1920,1080,1920,1080, true,false,true,true,true));
        device = MTLCreateSystemDefaultDevice();
        queue = [device newCommandQueue];
        CHECK(device && queue);
        // Off, and the game's own colours, unless asked for.
        CHECK(!native_aa_enabled() && native_aa_daylight() == 0);
        prepare();
        for (int detail = 0; detail <= 1; ++detail) {
            draw(false, detail, 0);
            // The edge x = 7.5 + y/2 cuts these cells at 75% and 25% coverage.
            for (int y = 3; y < H - 2; y += 2) {
                int x = 8 + y / 2;
                CHECK(fabsf(result[y][x].r - .75f) < .15f);
                CHECK(fabsf(result[y + 1][x].r - .25f) < .15f);
                CHECK(result[y][x - 3].r == 0 && result[y][x + 3].r == 1);
            }
            CHECK(result[16][56].b == source[16][56].b);
            draw(false, detail, 1);
            float surface = result[16][56].b;
            CHECK(surface > source[16][56].b + .05f);
            draw(true, detail, 1);
            // Identical input colours. Only the sky keeps more of its original warmth.
            CHECK(result[16][56].b < surface - .05f);
            CHECK(result[16][56].b > source[16][56].b);
            if (detail) printf("warm swatch blue, input %.5f, surface %.5f, sky %.5f\n",
                               (double)source[16][56].b, (double)surface, (double)result[16][56].b);
            CHECK(fabsf(result[48][56].b - surface) < .001f);
        }
        edges(0);
        edges(1);
        edges(3);
        cost(1280, 720);
        cost(1920, 1080);
        puts("native-aa: staircase, reverse depth, daylight and RGB9E5 passed");
        return 0;
    }
}
