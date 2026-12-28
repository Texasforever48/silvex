// CPU-only checks for the exact header included by the Metal 4 bridge.
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { K_DISPATCH = 1, K_BARRIER = 2, K_INDIRECT = 21 };
// Same direct-dispatch predicate as tools/macos/metal-bridge.sh.
static inline int direct_dispatch(const uint64_t *o, int mode)
{
    return mode > 0 && o[0] == 2 && o[1] && o[4] == 1 && !o[5];
}
#include "native-rt.h"
#include "native-rt-pack.h"

static uint32_t seed = 0x48b117;
static uint32_t pick(uint32_t n)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed % n;
}

static uint64_t header(unsigned kind, unsigned length)
{
    return ((uint64_t)length << 16) | kind;
}

static void job(uint64_t *w)
{
    // Deliberately non-dereferenceable handles and argument pointer.
    const uint64_t cmd[17] = {
        (17u << 16) | K_INDIRECT, 2, UINT64_MAX, 12, 12, 1, 0, 0, 65535,
        17, 0, 0, UINT64_MAX, 8, 64, 1, 1
    };
    memcpy(w, cmd, sizeof cmd);
}

static void boundaries(void)
{
    uint64_t w[64] = {0}, offsets[3] = {0};
    job(w); job(w+17); job(w+34);
    NativeComputePlan p = native_compute_plan(w, 0, 51, offsets, 0, 3, 0, 1);
    assert(p.jobs == 3 && p.end == 51 && p.consecutive);
    p = native_compute_plan(w, 0, 51, offsets, 0, 3, 0, 0);
    assert(p.jobs == 3 && p.end == 51 && !p.consecutive);
    p = native_compute_plan(w, 0, 51, offsets, 0, 3, 1, 1);
    assert(!p.jobs && p.end == 51 && !p.consecutive);
    offsets[1] = UINT64_MAX;
    p = native_compute_plan(w, 0, 51, offsets, 0, 3, 0, 1);
    assert(p.jobs == 2 && p.end == 51 && !p.consecutive);
    offsets[1] = 0;
    // A counted last job, even after two valid jobs, forces the entire fallback.
    w[34+6] = 7;
    p = native_compute_plan(w, 0, 51, offsets, 0, 3, 0, 1);
    assert(p.jobs == 3 && p.end == 51 && !p.consecutive);
    p = native_compute_plan(w, 0, 51, offsets, 0, 3, 3, 1);
    assert(p.jobs == 1 && p.end == 51 && !p.consecutive);
    w[17] = header(K_BARRIER, 1);
    p = native_compute_plan(w, 0, 51, offsets, 0, 3, 0, 1);
    assert(p.jobs == 1 && p.end == 17 && p.consecutive);
    w[17] = header(K_DISPATCH, 12);
    job(w+29);
    p = native_compute_plan(w, 0, 46, offsets, 0, 2, 0, 1);
    assert(p.jobs == 2 && p.end == 46 && !p.consecutive);
    for (unsigned n=0; n<=18; ++n) {
        w[17] = header(K_INDIRECT, n);
        w[18] = 2;
        if (n == 17) continue;
        p = native_compute_plan(w, 0, 46, offsets, 0, 2, 0, 1);
        assert(p.jobs == 1 && p.end == 17);
    }
    // The truncated header must not cause even an op[0] or offsets[k] read.
    job(w+17);
    for (unsigned size=18; size<34; ++size) {
        uint64_t *exact = malloc(size*sizeof *exact);
        assert(exact);
        memcpy(exact,w,size*sizeof *exact);
        p = native_compute_plan(exact, 0, size, offsets, 0, 2, 0, 1);
        assert(p.jobs == 1 && p.end == 17 && !p.consecutive);
        free(exact);
    }
    p = native_compute_plan(w, 0, 34, NULL, 0, 0, 0, 1);
    assert(!p.jobs && !p.end && !p.consecutive);
    p = native_compute_plan(NULL, UINT64_MAX, UINT64_MAX, NULL, 0, 0, 0, 1);
    assert(!p.jobs && p.end == UINT64_MAX);
}

// Generate a semantic sequence and a list of expected jobs first, then
// compare the plan and the bridge's two traversal modes against that list.
static void streams(void)
{
    enum { Runs=20000, Limit=64 };
    unsigned dense=0, fallback=0;
    for (unsigned trial=0; trial<Runs; ++trial) {
        uint64_t w[17*(Limit+3)]={0}, offsets[Limit+8]={0}, expected[Limit];
        unsigned start=pick(8), at=start, first=pick(8), k=first, jobs=0;
        int plain=trial%5==0, direct=plain ? 0 : (int)pick(5);
        int enabled=plain || pick(2), fast=enabled;
        unsigned count=1+pick(Limit);
        for (unsigned j=0;j<count;++j) {
            unsigned op=plain ? 0 : pick(15);
            if (op==1) {
                w[at]=header(K_DISPATCH,12);
                at+=12; fast=0;
                continue;
            }
            job(w+at);
            uint64_t *data=w+at+1;
            int take=!direct;
            switch (op) {
            case 2: offsets[k]=16+pick(4096); take=0; break;
            case 3: data[1]=0; take=0; break;
            case 4: data[4]=0; take=0; break;
            case 5: data[4]=2+pick(100); take=1; break;
            case 6: data[5]=1; take=1; break;
            case 7: data[2]+=1+pick(3); break;
            case 8: data[8]=0; break;
            case 9: case 10: case 11: data[13+op-9]=0; break;
            default: data[2]=4ull*pick(65536); op=0; break;
            }
            if (op || !take) fast=0;
            if (take) expected[jobs++]=at;
            ++k; at+=17;
        }
        unsigned stop=at;
        switch (pick(7)) {
        case 0: w[at++]=header(K_BARRIER,1); job(w+at); at+=17; break;
        case 1: job(w+at); w[at+1]=pick(2); at+=17; break; // indirect render
        case 2: w[at++]=0; fast=0; break;
        case 3: w[at++]=header(K_DISPATCH,12); fast=0; break;
        case 4: job(w+at); at+=17; fast=0; break; // exhausted offset table
        case 5: w[at++]=header(99,1); break;
        default: break;
        }
        NativeComputePlan plan=native_compute_plan(w,start,at,offsets,first,k,direct,enabled);
        assert(plan.jobs==jobs && plan.end==stop);
        if (jobs) {
            assert(plan.consecutive==fast);
            if (fast) ++dense; else ++fallback;
        }
        unsigned found=0, cursor=first;
        for (unsigned p=start;p<plan.end;) {
            if (!plan.consecutive && (w[p]&0xffff)==K_DISPATCH) { p+=12; continue; }
            const uint64_t *o=w+p+1;
            assert(cursor<k);
            if (plan.consecutive || (!offsets[cursor] && o[4] && o[1] && !direct_dispatch(o,direct))) {
                assert(found<jobs && expected[found]==p);
                if (plan.consecutive) assert(((o[4]*20+15)&~UINT64_C(15))==32);
                ++found;
            }
            ++cursor; p+=17;
        }
        assert(found==jobs && cursor==k);
    }
    assert(dense && fallback);
    printf("%d streams, %u dense, %u fallback, %u empty\n",Runs,dense,fallback,Runs-dense-fallback);
}

static void bindings(void)
{
    NativeRTBinding slots[6]={{0}}, actual[6]={{0}};
    NativeRTStats s={0};
    assert(native_rt_rebind(&slots[0],7,16,0,&s));
    assert(!native_rt_rebind(&slots[0],7,16,1,&s));
    assert(native_rt_rebind(&slots[0],7,32,1,&s));
    assert(native_rt_rebind(&slots[0],8,32,1,&s));
    assert(native_rt_rebind(&slots[0],8,32,0,&s)); // encoder reset
    assert(native_rt_rebind(&slots[1],8,32,1,&s)); // different slot
    assert(native_rt_rebind(&slots[1],0,0,1,&s));
    assert(native_rt_rebind(&slots[1],0,0,1,&s));
    assert(native_rt_rebind(&slots[0],9,12,1,NULL));
    assert(slots[0].handle==8 && slots[0].offset==32);
    assert(s.bindings==8 && s.setters_saved==1);

    // A barrier or a pass change invalidates the encoder, even if the cached
    // identities happen to match. Model both sets of slots in the real code.
    static const unsigned used[2][5]={{0,1,3},{0,1,2,3,5}};
    uint64_t writes=0;
    int previous=-1;
    s=(NativeRTStats){0};
    for (unsigned i=0;i<50000;i++) {
        int pass=(int)pick(2);
        int independent=pass==previous && pick(10);
        if (!independent) memset(actual,0xff,sizeof actual);
        for (unsigned j=0;j<(pass ? 5u : 3u);j++) {
            unsigned slot=used[pass][j];
            uint64_t h=pick(5) ? slots[slot].handle : pick(4)+(UINT64_C(1)<<47);
            uint64_t off=pick(4) ? slots[slot].offset : 16*pick(8);
            if (!pick(37)) h=0;
            int want=!independent || !h || actual[slot].handle!=h || actual[slot].offset!=off;
            int set=native_rt_rebind(&slots[slot],h,off,independent,&s);
            assert(set==want);
            if (set) { actual[slot]=(NativeRTBinding){h,off}; ++writes; }
            assert(actual[slot].handle==h && actual[slot].offset==off);
        }
        previous=pass;
    }
    assert(s.setters_saved && s.bindings==writes+s.setters_saved);
    assert(!s.batches && !s.jobs && !s.fast_jobs && !s.restarts_saved);
    printf("bindings verified=%" PRIu64 " saved=%" PRIu64 "\n",s.bindings,s.setters_saved);
}

static void descriptors(void)
{
    assert(strstr(NATIVE_PACK_SOURCE, "kernel void native_single"));
    assert(sizeof(NativeSingleJob) == 16);
    assert(!native_pack_size(0) && !native_pack_size(1) && native_pack_size(2));
    for (unsigned n = 2; n <= 8; ++n) assert(native_pack_size(n));
    assert(!native_pack_size(9) && !native_pack_size(UINT64_MAX));
    uint64_t op[16] = {2, 1, 4, 32, 1, 0, 0, 65535, 128};
    for (unsigned j = 0; j < 256; ++j) {
        uint32_t off = j ? pick(UINT32_MAX) & ~15u : 0xfffffff0u;
        uint64_t input = UINT64_C(0x1234567800000000) + j*4u;
        op[7] = j ? pick(UINT32_MAX) : UINT32_MAX;
        NativeSingleJob rec = native_single_job(input, off, op);
        assert(rec.offset == off && rec.input == input && rec.limit == op[7]);
    }
}

int main(void)
{
    boundaries();
    streams();
    bindings();
    descriptors();
    puts("rt_plan: PASS");
}
