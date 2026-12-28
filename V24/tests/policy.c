#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "native-position-tiles.h"
#include "native-draw-runs.h"
#include "native-short-stream.h"

static uint32_t rng=123497;
static uint32_t dice(void) {
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return rng;
}
static void positions(void) {
    unsigned accepted=0, bypassed=0, reverted=0;
    for (unsigned n=2; n<=128; ++n) for (unsigned k=0;k<48;++k) {
        NativePositionTile src[128], actual[128], ref[128];
        NativePositionPlan p={.groups=n};
        for (unsigned i=0;i<n;++i) {
            const unsigned size[] = {512, 1+dice()%42, 1+dice()%511, 511, 257, 129, 1};
            unsigned s = i*12<n*(k%12) ? 512 : size[1+dice()%(1+k%6)];
            src[i]=(NativePositionTile){4096u*i,8192u*i,32768u*i,1023,s,i%4};
            p.full+=s==512;
            p.segments+=(s*3u+127u)>>7;
        }
        size_t bytes=n*sizeof(*src);
        memcpy(actual,src,bytes);
        memcpy(ref,src,bytes);
        NativePositionGrid g=native_position_select(actual,p), other=native_position_pack(ref,n);
        const int eligible=p.full && n>=50 && n-p.full>=2 && 5*other.groups<=4*n && other.groups>=40;
        if (eligible) {
            assert(g.groups==other.groups && g.width==384 && g.width==other.width);
            assert(memcmp(actual,ref,bytes)==0);
            ++accepted;
        } else {
            NativePositionGrid old=native_position_trim(src,n);
            assert(g.groups==n && g.width==old.width && !memcmp(src,actual,bytes));
            ++bypassed;
            if (p.full && n>=50 && n-p.full>=2 && p.segments*5<=48*n && other.groups<n)
                ++reverted;
        }
    }
    assert(accepted && bypassed && reverted);
    printf("position select accepted=%u unchanged=%u including_rollback=%u\n",accepted,bypassed,reverted);
}
static void draws(void) {
    unsigned colliding=0;
    for(unsigned k=1;k<=1024;++k) {
        NativeDrawRuns direct,lazy;
        native_draw_runs_init(&direct);
        native_draw_runs_init(&lazy);
        NativeShortRange r={0};
        uint64_t ops[64][9]={0}, handles[32], slots=0;
        const uint64_t kind[]={0,1,3,4,5};
        unsigned prefix=1+dice()%32, count=2+dice()%31;
        for(unsigned i=0;i<count;++i) {
            handles[i]=1u+((uint64_t)i<<32);
            uint32_t slot=0;
            native_draw_runs_find(&direct,handles[i],&slot);
            colliding+=!!(slots&(UINT64_C(1)<<slot));
            slots|=UINT64_C(1)<<slot;
        }
        for(unsigned i=0;i<64;++i) {
            uint64_t *o=ops[i];
            o[0]=kind[dice()%5];
            o[1]=handles[i<prefix ? 0 : i==prefix ? 1 : dice()%count];
            o[2]=4*(dice()%4096);
            o[4]=1;
            o[8]=dice()%4096;
            assert(native_draw_runs_short_note(&direct,o));
            if(i<prefix) { assert(native_short_range_note(&r,o)); continue; }
            if(i==prefix) {
                assert(!native_short_range_note(&r,o));
                assert(native_draw_runs_seed(&lazy,r.handle,r.low,r.high,r.kind,prefix));
            }
            assert(native_draw_runs_short_note(&lazy,o));
        }
        assert(direct.jobs==lazy.jobs && direct.longest==lazy.longest && direct.max_kind==lazy.max_kind);
        assert(direct.count==lazy.count && direct.transitions==lazy.transitions);
        for(unsigned j=0;j<direct.count;++j) {
            assert(direct.key[j]==lazy.key[j] && direct.low[j]==lazy.low[j] && direct.high[j]==lazy.high[j]);
            direct.base[j]=lazy.base[j]=UINT64_C(0x101000000)+((j+k)%13)*65536u;
        }
        assert(native_draw_runs_prepare(&direct) && native_draw_runs_prepare(&lazy));
        for(unsigned i=0;i<64;++i) {
            uint32_t a,b;
            assert(native_draw_runs_short_code(&direct,ops[i],&a) && native_draw_runs_short_code(&lazy,ops[i],&b));
            assert(a==b && direct.origin==lazy.origin && lazy.origin+b==lazy.base[lazy.last]+ops[i][2]);
        }
    }
    assert(colliding>0);
    printf("short lazy promotion matched=1024 offsets=65536 collisions=%u\n",colliding);
}
int main(void) {positions();draws();return 0;}
