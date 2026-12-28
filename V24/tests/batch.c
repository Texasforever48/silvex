#include <assert.h>
#include <stdio.h>
#include <stdint.h>
enum { K_BARRIER=2, K_DRAW=14, K_DRAW_INDEXED=15, K_DRAW_MESH=16, K_DRAW_GEOMETRY=19, K_INDIRECT=21 };
#include "native-batch.h"

enum { FILL=4+(5<<16), CLEAR=25+(8<<16), BARRIER=2+(1<<16) };
static unsigned seed=137;
static unsigned next(void)
{
    seed=1664525u*seed+1013904223u;
    return seed;
}

// Verify every byte written, including the order of overlapping ranges.
// A barrier also acts as a read of all buffers, so crossing it fails.
static void test_fills(void)
{
    uint64_t cmds[5*96];
    NativeRuns stats={0};
    unsigned joined=0;
    for (unsigned trial=0;trial<10000;trial++) {
        uint8_t expected[3][256]={{0}}, actual[3][256]={{0}};
        unsigned n=0;
        for (unsigned j=0;j<96;j++) {
            if (next()%13==0) { cmds[n++]=BARRIER; continue; }
            unsigned handle=1+next()%2, bytes=1+next()%24, start=next()%(257-bytes), value=next()%256;
            if (n>=5 && cmds[n-5]==FILL && next()%3==0 && cmds[n-3]+cmds[n-2]+bytes<=256) {
                handle=(unsigned)cmds[n-4]; start=(unsigned)(cmds[n-3]+cmds[n-2]); value=(unsigned)cmds[n-1];
            }
            cmds[n++]=FILL; cmds[n++]=handle; cmds[n++]=start; cmds[n++]=bytes; cmds[n++]=value;
        }
        for (unsigned p=0;p<n;) {
            if (cmds[p]==BARRIER) { ++p; continue; }
            FillRun run=native_fill_run(cmds+p,n-p,&stats);
            assert(run.extra_words%5==0 && p+run.extra_words+5<=n);
            assert(run.offset+run.bytes<=256);
            memset(actual[cmds[p+1]]+run.offset,(int)cmds[p+4],run.bytes);
            for (unsigned i=p;i<=p+run.extra_words;i+=5) {
                assert(cmds[i]==FILL);
                memset(expected[cmds[i+1]]+cmds[i+2],(int)cmds[i+4],cmds[i+3]);
            }
            assert(!memcmp(actual,expected,sizeof actual));
            joined+=(unsigned)run.extra_words/5;
            p+=5+(unsigned)run.extra_words;
        }
    }
    assert(joined>0 && stats.merged==joined);
    assert(stats.input==stats.merged+stats.end+stats.barrier+stats.other+stats.handle+stats.value+stats.gap+stats.invalid);
    uint64_t overflow[]={FILL,1,UINT64_MAX-5,4,0,FILL,1,UINT64_MAX-1,8,0};
    assert(!native_fill_run(overflow,10,&stats).extra_words);
    assert(!native_fill_run(overflow,4,&stats).bytes);
    uint64_t reverse[]={FILL,1,24,16,1,FILL,1,8,16,1,FILL,1,4,8,1,FILL,1,6,8,1};
    FillRun union_run=native_fill_run(reverse,20,&stats);
    assert(union_run.offset==4 && union_run.bytes==36 && union_run.extra_words==15);
    for (unsigned i=5; i<10; ++i) assert(!native_fill_run(reverse,i,&stats).extra_words);
    reverse[7]=7;
    assert(!native_fill_run(reverse,20,&stats).extra_words); // one-byte gap
    reverse[7]=8; reverse[9]=2;
    assert(!native_fill_run(reverse,20,&stats).extra_words);
    reverse[5]=K_BARRIER+(2<<16);
    NativeRuns split={0};
    assert(!native_fill_run(reverse,20,&split).extra_words && split.barrier==1);
    printf("10000 synthetic fill streams byte-equivalent, merges exercised=%u\n",joined);
}

static void test_cpu_state(void)
{
    // Reconstruct the full state from only the setters the new path emits.
    const unsigned fields[]={NB_CULL,NB_WIND,NB_FILL,NB_BIAS,NB_BIAS,NB_BIAS,NB_CLIP};
    for (unsigned mask=0;mask<128;++mask) {
        uint64_t cur[7]={0}, req[7]={0};
        for (unsigned k=0;k<7;++k) if (mask & (1u<<k)) req[k]=UINT64_MAX-k;
        unsigned call=native_raster_changes(cur,req);
        assert((call==0)==(mask==0));
        for (unsigned k=0;k<7;++k) if (call & fields[k]) cur[k]=req[k];
        assert(!memcmp(cur,req,sizeof cur));
    }
    NativeBuffer ib={0};
    assert(!native_buffer_hit(&ib,0));
    for (unsigned k=0;k<10000;++k) {
        uint64_t handle=next()%5;
        if (!native_buffer_hit(&ib,handle)) ib=(NativeBuffer){handle,handle*4096,handle*103};
        unsigned offset=next()%512;
        int wide=next()%2;
        uint64_t bytes=handle && offset<handle*103 ? ((handle*103-offset)&~(wide?3ull:1ull)):0;
        assert(native_index_bytes(ib.length,offset,wide)==bytes);
        if (bytes) assert(ib.address+offset==handle*4096+offset);
    }
    assert(!native_index_bytes(24,UINT64_MAX,1));
    assert(native_index_bytes(32,29,0)==2 && !native_index_bytes(32,29,1));
}

static uint64_t base[5], resolves;
static uint64_t test_address(uint64_t handle)
{
    assert(handle < 5);
    ++resolves;
    return base[handle];
}

static void test_indirect_addresses(void)
{
    NativeBatch stats = {0};
    uint64_t jobs = 0, counts = 0;
    // Reuse handles across submissions, but never their previous addresses.
    for (unsigned pass = 0; pass < 8; ++pass) {
        NativeClampCache cache = {0};
        for (unsigned i = 1; i < 5; ++i) base[i] = UINT64_C(0x100000000) * (pass + 1) + 4096 * i;
        base[4] = 0; // An address of zero must not be confused with a missing handle.
        for (unsigned i = 0; i < 4096; ++i) {
            uint64_t op[16] = {i % 6, 1 + i / 32 % 4, i * 32, 20, 1, i % 3 ? 1 + i / 7 % 4 : 0, i * 4};
            NativeClampAddresses a = native_clamp_addresses(&cache, op, &stats, test_address);
            assert(a.input == base[op[1]] + op[2]);
            assert(a.count == (op[5] ? base[op[5]] + op[6] : 0));
            ++jobs;
            counts += op[5] != 0;
        }
    }
    assert(stats.clamp_input.queries == jobs && stats.clamp_count.queries == counts);
    assert(stats.clamp_input.hits == jobs - jobs / 32);
    assert(resolves == jobs + counts - stats.clamp_input.hits - stats.clamp_count.hits);

    NativeBuffer scratch = {0};
    uint64_t before = resolves;
    for (unsigned i = 0; i < 128; ++i)
        assert(native_cached_address(&scratch, 1, &stats.scratch, test_address) == base[1]);
    assert(stats.scratch.queries == 128 && stats.scratch.hits == 127 && resolves == before + 1);
    // With batching disabled there must be one lookup per original property access.
    NativeClampCache disabled = {0};
    uint64_t op[16] = {2, 3, 256, 20, 1, 2, 16};
    for (unsigned i = 0; i < 5; ++i) {
        NativeClampAddresses a = native_clamp_addresses(&disabled, op, NULL, test_address);
        assert(a.input == base[3] + 256 && a.count == base[2] + 16);
    }
    assert(resolves == before + 11 && !disabled.input.handle && !disabled.count.handle);
    assert(native_cached_address(&scratch, 0, &stats.scratch, test_address) == 0);
    assert(resolves == before + 12 && stats.scratch.queries == 128);
    puts("32768 synthetic indirect jobs address-equivalent, lookup counts verified");
}

int main(void)
{
    test_fills();
    test_cpu_state();
    test_indirect_addresses();
    uint64_t draws[]={1,1,1,1,1,1,1,1};
    assert(!native_empty_draw(K_DRAW,6,draws) && !native_empty_draw(K_DRAW_INDEXED,9,draws));
    assert(!native_empty_draw(K_DRAW_MESH,7,draws));
    draws[2]=0;
    assert(native_empty_draw(K_DRAW,6,draws) && native_empty_draw(K_DRAW_MESH,7,draws));
    assert(!native_empty_draw(K_DRAW_INDEXED,9,draws));
    draws[5]=0;
    assert(native_empty_draw(K_DRAW_INDEXED,9,draws));
    assert(!native_empty_draw(K_DRAW,1,NULL) && !native_empty_draw(99,9,NULL));
    assert(!native_empty_draw(K_INDIRECT,17,NULL) && !native_empty_draw(K_DRAW_GEOMETRY,11,NULL));
    uint64_t indexed[]={0,1,0,UINT64_MAX,0,1,0,0};
    assert(!native_empty_draw(K_DRAW_INDEXED,9,indexed));
    uint64_t clear[24]={CLEAR,3,99,123,34,11,0,42};
    NativeRuns stats={0};
    memcpy(clear+8,clear,8*sizeof *clear);
    memcpy(clear+16,clear,8*sizeof *clear);
    assert(native_duplicate_clear_words(clear,24,&stats)==16);
    assert(stats.input==3 && stats.merged==2 && stats.end==1);
    assert(native_duplicate_clear_words(clear,23,&stats)==8);
    assert(stats.input==5 && stats.merged==3 && stats.invalid==1);
    for (unsigned i=8;i<16;++i) {
        clear[i]^=1;
        assert(native_duplicate_clear_words(clear,24,&stats)==0);
        clear[i]^=1;
    }
    clear[8]=BARRIER;
    assert(!native_duplicate_clear_words(clear,24,&stats) && stats.barrier==1);
    clear[8]=CLEAR;
    for (unsigned mode=0;mode<12;++mode) {
        clear[1]=clear[9]=clear[17]=mode;
        assert(native_duplicate_clear_words(clear,24,&stats)==(mode<10?16:0));
    }
    puts("batch: PASS");
    return 0;
}
