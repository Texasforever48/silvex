// SPDX-License-Identifier: GPL-3.0-or-later
// Native-resolution AA and daylight finish for MetalFX. Runs before UI composition.
// Off unless SVX_NATIVE_AA=1: it takes the place of the steadying of blinking edges, and the two were not compared in a game yet.
// SVX_NATIVE_DAYLIGHT=1 also changes the colours of sunlit surfaces. No second temporal history.
#pragma once

// The CPU tabulates brightness and chroma weights once at pipeline warm-up.
// The square-root axis spends more samples on dark tones. This is a table
// of coefficients, not image colours: an exact neutral remains neutral.
enum { GradeWidth=64, GradeHeight=32 };
// The shader below uses these dimensions to fold the LUT scale and offset.
_Static_assert(GradeWidth == 64 && GradeHeight == 32, "Update native_finish LUT dimensions");
static float grade_fade(float lo, float hi, float x)
{
    float t=fminf(1.f,fmaxf(0.f,(x-lo)/(hi-lo)));
    return 1.f-t*t*(3.f-2.f*t);
}

static id<MTLTexture> native_grade_table(void)
{
    static id<MTLTexture> table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        __fp16 weights[GradeHeight][GradeWidth][4];
        for (int y=0; y<GradeHeight; ++y) {
            float s=(float)y/(GradeHeight-1);
            float surface=grade_fade(.40f,.90f,s);
            for (int x=0; x<GradeWidth; ++x) {
                float t=(float)x/(GradeWidth-1), peak=4.f*t*t;
                float lift=.16f*grade_fade(0,.83f,peak)+.23f*grade_fade(.032f,.15f,peak);
                weights[y][x][0]=lift*grade_fade(.64f,.9f,s);
                weights[y][x][1]=surface*grade_fade(1.5f,4.f,peak);
                weights[y][x][2]=.16f*grade_fade(.36f,.82f,s)*(1.f-grade_fade(.08f,.42f,peak))
                                     *grade_fade(1.5f,4.f,peak);
                // Preserve the engine's warm light in bright far-field pixels.
                // This coefficient never changes neutral white or local exposure.
                weights[y][x][3]=.84f*(1.f-grade_fade(.18f,.95f,peak));
            }
        }
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                  width:GradeWidth height:GradeHeight mipmapped:NO];
        d.storageMode=MTLStorageModeShared;
        d.usage=MTLTextureUsageShaderRead;
        table=[device newTextureWithDescriptor:d];
        if (!table) return;
        [table replaceRegion:MTLRegionMake2D(0,0,GradeWidth,GradeHeight) mipmapLevel:0
                   withBytes:weights bytesPerRow:sizeof weights[0]];
        make_resident(table);
    });
    return table;
}

// One pass after the 1:1 temporal resolve, before UI composition.
// No second history or reprojection. Optionally read the existing reversed
// depth attachment, only when aligned with the output. Read diagonals
// only at likely steps. Luminance selects neighbours, RGB is mixed in linear light.
static const char *NATIVE_AA_SOURCE =
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "constant bool packedOut [[function_constant(0)]];\n"
    "constant bool floatOut = !packedOut;\n"
    "constant bool enableDetail [[function_constant(1)]];\n"
    "constant bool useDetail = enableDetail;\n"
    "constant bool enableSky [[function_constant(2)]];\n"
    "constant bool useSky = enableSky;\n"
    "struct Args { uint w; uint h; float sharpness; float daylight; };\n"
    // For a positive finite float the mantissa at 511.5/256 is 0x7fc000.
    // Add the remaining 0x4000 before extracting the RGB9E5 exponent.
    // This includes the possible carry at exponent 0. Clamp first so
    // the maximum finite packed value still has exponent 31.
    // For binary32, only +0 and positive finite values have an unsigned
    // representation below +infinity. Both signs of NaN, all negatives
    // and infinities map to zero before the RGB9E5 upper clamp.
    "static inline uint pack9(float3 v) { float3 c = min(select(float3(0.0f), v, as_type<uint3>(v)<uint3(0x7f800000u)), 65408.0f);\n"
    "    float peak = max(c.r, max(c.g, c.b));\n"
    // The nonnegative clamp above bounds the biased exponent by 142
    // after the carry. Unsigned saturating subtraction also handles zero.
    "    uint e = subsat((as_type<uint>(peak) + 0x4000u) >> 23u,111u);\n"
    "    float scale = as_type<float>(uint(151 - e) << 23u);\n"
    "    uint3 q = uint3(c * scale + 0.5f);\n"
    "    return q.r | (q.g << 9u) | (q.b << 18u) | (uint(e) << 27u); }\n"
    "inline float Y(float3 v) { return dot(v,float3(0.2126f,0.7152f,0.0722f)); }\n"
    // No frame readback. Scale only the warm component shared by red and
    // green. The correction vector has near-zero Rec.709 luminance.
    "inline float3 daylight_grade(float3 rgb, float amount, float sky, texture2d<half> lut) {\n"
    "    float peak=max(rgb.r,max(rgb.g,rgb.b)), inv=1.f/(peak+0.0001f);\n"
    "    float sat=(peak-min(rgb.r,min(rgb.g,rgb.b)))*inv;\n"
    "    float2 uv=float2(sqrt(saturate(peak*.25f)),sat);\n"
    "    constexpr float2 grid=float2(64.f,32.f);\n"
    "    constexpr sampler linearLut(filter::linear,address::clamp_to_edge);\n"
    "    float4 w=float4(lut.sample(linearLut,fma(uv,(grid-1.f),float2(.5f))/grid,level(0)));\n"
    "    if (useSky) w.gb *= 1.f-sky*w.a*float2(1.f,0.65f);\n"
    "    float warm=max(0.f,min(rgb.r,rgb.g)-rgb.b);\n"
    "    float blue=saturate(6.f*(rgb.b-rgb.r)*inv);\n"
    "    float3 correction=float3(-.161f,-.031f,.78f)*(w.g*warm)+w.b*blue*(rgb-Y(rgb));\n"
    "    return max(0.f,(rgb+amount*correction)*(1.f+amount*w.r));\n"
    "}\n"
    // The original reader already returns half components. After removing
    // negatives and non-finite values their unsigned bits sort numerically.
    // Select the neighbourhood extrema on these exact bits and widen the
    // winners. All luminance, blending and clamp arithmetic remains float.
    "inline ushort3 clean(texture2d<half,access::read> img, uint2 at) {\n"
    "    half3 v = img.read(at).xyz;\n"
    "    return select(ushort3(0),as_type<ushort3>(v),as_type<ushort3>(v)<ushort3(0x7c00));\n"
    "}\n"
    "inline float3 widen(ushort3 bits) { return float3(as_type<half3>(bits)); }\n"
    "inline float3 color(texture2d<half,access::read> img, uint2 at) { return widen(clean(img,at)); }\n"
    "kernel void native_finish(constant Args &a [[buffer(0)]], texture2d<half,access::read> img [[texture(0)]],\n"
    "    texture2d<half> lut [[texture(2)]],\n"
    "    depth2d<float,access::read> depth [[texture(3),function_constant(useSky)]],\n"
    "    texture2d<float,access::write> dst [[texture(1),function_constant(floatOut)]],\n"
    "    texture2d<uint,access::write> packed [[texture(1),function_constant(packedOut)]], uint2 p [[thread_position_in_grid]]) {\n"
    "    if (p.x>=a.w || p.y>=a.h) return;\n"
    "    uint l=subsat(p.x,1u), r=min(a.w-1,p.x+1), t=subsat(p.y,1u), b=min(a.h-1,p.y+1);\n"
    "    ushort3 hc=clean(img,p), hn=clean(img,uint2(p.x,t)), hs=clean(img,uint2(p.x,b));\n"
    "    ushort3 hw=clean(img,uint2(l,p.y)), he=clean(img,uint2(r,p.y));\n"
    "    float3 c=widen(hc), n=widen(hn), s=widen(hs), w=widen(hw), e=widen(he), out=c;\n"
    "    float yc=Y(c), yn=Y(n), ys=Y(s), yw=Y(w), ye=Y(e);\n"
    "    float lo=min(yc,min(min(yn,ys),min(yw,ye))), hi=max(yc,max(max(yn,ys),max(yw,ye)));\n"
    // Nonnegative input and positive Y weights give hi >= 0. Inside
    // contrast > 0.16 below, span exceeds 0.16 * 0.06, well above 1e-6.
    "    float span=hi-lo, contrast=span/(hi+0.06f);\n"
    // The reverse-Z clear value may include distant geometry. Ramp in depth,
    // not local contrast: a dark roof must not tint the adjacent bright sky.
    "    float sky=0.f;\n"
    "    if (useSky) {\n"
    "        float z=depth.read(p);\n"
    "        if (as_type<uint>(z)<as_type<uint>(5.e-6f))\n"
    "            sky=1.f-smoothstep(0.f,5.e-6f,z);\n"
    "    }\n"
    "    float dx=abs(ye-yw), dy=abs(ys-yn);\n"
    // The in-bounds check above makes subtraction safe, even for a
    // single row or column. Both AA radii reuse the nearest border.
    "    uint2 edge=min(p,uint2(a.w-1u,a.h-1u)-p);\n"
    "    uint border=min(edge.x,edge.y);\n"
    // The glint branch requires at least .30 contrast and a two-pixel
    // border. Reject it and the AA classifier together on smooth regions.
    "    if (contrast>0.16f && border>0u) {\n"
    "        float vert=min(abs(yc-yn),abs(yc-ys)), horiz=min(abs(yc-yw),abs(yc-ye));\n"
    "        float bend=min(dx,dy), lineX=min(vert,dx), lineY=min(horiz,dy), point=min(vert,horiz);\n"
    "        if (any(float3(bend,max(lineX,lineY),point)>float3(.50f,.65f,.75f)*span)) {\n"
        // Each AA mix multiplies its blend by weight. With finite sanitized
        // inputs, zero leaves the centre unchanged. Reject before reading
        // the four diagonals and the two optional outer samples.
    "            float weight=smoothstep(0.16f,0.36f,contrast) * smoothstep(0.55f,0.95f,abs(2*yc-hi-lo)/span);\n"
    "            if (weight>0.f) {\n"
    "                float corner=smoothstep(0.50f,0.60f,bend/span);\n"
    "                float isolated=smoothstep(0.75f,0.85f,point/span);\n"
    "                float sign=yc>0.5f*(lo+hi) ? -1.0f : 1.0f;\n"
    "                bool east=sign*(ye-yw)>0.0f, south=sign*(ys-yn)>0.0f;\n"
    "                float3 acrossX=east?e:w, acrossY=south?s:n;\n"
    "                float4 diag=float4(Y(color(img,uint2(l,t))),Y(color(img,uint2(r,t))),\n"
    "                                  Y(color(img,uint2(l,b))),Y(color(img,uint2(r,b))));\n"
    "                float4 opp=smoothstep(0.40f,0.80f,sign*(diag-yc)/span);\n"
    "                float3 aa=c;\n"
    "                if (isolated>0.0f) {\n"
        // A narrow 45-degree rail continues through both opposite corners.
        // A checkerboard or isolated specular point has no such direction.
    "                    float rail=saturate(abs((opp.x+opp.w)-(opp.y+opp.z))-1.0f);\n"
    "                    aa=mix(c,0.25f*(n+s+w+e),weight*rail*0.25f*isolated);\n"
    "                } else if (corner>0.0f) {\n"
        // A single opposite quadrant is the tip of a 45-degree stair. Two
        // indicate a shallower run. Leave right angles and noisy crossings alone.
    "                    float support=dot(opp,float4(1));\n"
    "                    float4 near=east?opp.yxwz:opp;\n"
    "                    near=south?near.zwxy:near;\n"
    "                    float flank=near.y+near.z;\n"
    "                    float step=near.x*(1.0f-near.w) * (0.125f+0.175f*min(flank,1.0f)) * saturate(2.0f-flank);\n"
        // One pixel outside a thin stepped rail. Match the amount removed
        // from the inside of the bend, so the line keeps its integrated energy.
    "                    float wire=(1.0f-near.x)*(1.0f-near.w)*min(1.0f,flank)*0.20f;\n"
    "                    if (support<0.1f && border>1u) {\n"
    "                        int2 d=int2(east?1:-1,south?1:-1);\n"
    "                        float v0=Y(color(img,uint2(int2(p)+d*int2(2,-1))));\n"
    "                        float v1=Y(color(img,uint2(int2(p)+d*int2(-1,2))));\n"
    "                        float thin=smoothstep(0.75f,0.85f,min(sign*(v0-yc),sign*(v1-yc))/span);\n"
    "                        wire=mix(wire,0.125f,thin*(1.0f-smoothstep(0.0f,0.1f,support)));\n"
    "                    }\n"
    "                    aa=mix(c,0.5f*(acrossX+acrossY),weight*corner*(step+wire));\n"
    "                } else {\n"
    "                    float support=dot(opp,float4(1));\n"
    "                    float2 line=smoothstep(0.65f,0.75f,float2(lineX,lineY)/span);\n"
    "                    float pair=line.x>0.0f ? (east ? opp.y+opp.w : opp.x+opp.z) : (south ? opp.z+opp.w : opp.x+opp.y);\n"
    "                    float wire=saturate(1.0f-abs(pair-1.0f))*saturate(support-2.0f);\n"
    "                    aa=mix(c,line.x>0.0f?acrossX:acrossY,weight*wire*max(line.x,line.y)*0.20f);\n"
    "                }\n"
    "                out=aa;\n"
    "            }\n"
        // Use only the existing finish pass. The centre and its immediate
        // neighbours must be a neutral ridge. Fade the correction if either
        // outer tap drops out. Reject slight variations and one-sided slopes.
        // Cap peaks and troughs separately to preserve isolated glints.
    "        } else if (useSky && useDetail && border>=2u && sky==0.f &&\n"
    "                   contrast>=.30f && hi>.24f && yc>.065f) {\n"
    "            float ridge=min(yc,min(yw,ye))-max(yn,ys);\n"
    "            float3 sum=c+w+e;\n"
    "            float gray=min(sum.r,min(sum.g,sum.b))-.55f*max(sum.r,max(sum.g,sum.b));\n"
    "            if (ridge>.018f && gray>0.f) {\n"
    "                float3 left=color(img,p-uint2(2,0)), right=color(img,p+uint2(2,0));\n"
    "                float yl=Y(left), yr=Y(right), foot=min(yl,yr)-max(yn,ys);\n"
    "                float support=saturate((min(ridge,foot)-.018f)/(.13f*hi+.012f));\n"
    "                float3 mean=.20f*(e+w)+.30f*(left+right);\n"
    "                float d=Y(mean)-yc;\n"
    "                float limit=d>0.f ? min(.24f*hi,.62f*yc) : .105f*yc;\n"
    "                float envelope=saturate((abs(d)-.035f*hi-.15f*abs(yl-yr))/(.12f*hi));\n"
    "                float weight=min(.44f*support*envelope,limit/max(.001f,abs(d)));\n"
    "                out=mix(c,mean,weight*saturate(gray/(.20f*hi)));\n"
    "            }\n"
    "        }\n"
    "    } else if (!useDetail && contrast<0.16f) {\n"
    // Mild detail recovery, limited to the current neighbourhood. Do not
    // amplify a strong silhouette, specular point, or alternating pattern.
    "        float gain=saturate(a.sharpness)*smoothstep(0.01f,0.06f,contrast)*(1.0f-smoothstep(0.09f,0.16f,contrast));\n"
    "        float3 low=widen(min(hc,min(min(hw,he),min(hn,hs)))), high=widen(max(hc,max(max(hw,he),max(hn,hs))));\n"
    "        out=clamp(c+gain*(c-0.25f*(n+s+w+e)),low,high);\n"
    "    }\n"
    // Enhance texture shoulders, never their extrema. Reuse the cross above,
    // limiting the correction on each axis by its end-to-end slope. Apply
    // the same gain to RGB and keep the result inside the input colour box.
    // Full sky makes detail gain zero. At contrast <= .16 AA cannot
    // change the centre either, so clamping it to its own box is redundant.
    // Keep the clamp on higher-contrast AA edges, including in full sky.
    "    if (useDetail && all(float2(contrast,-contrast)<float2(.30f,sky==1.f ? -.16f : -.022f))) {\n"
    "        float2 curvature=float2(2.f*yc-yw-ye,2.f*yc-yn-ys);\n"
    "        float2 limit=.75f*float2(dx,dy);\n"
    "        float2 hp=clamp(curvature,-limit,limit);\n"
    "        float gain=saturate(a.sharpness)*smoothstep(.022f,.07f,contrast)*(1.f-smoothstep(.14f,.30f,contrast));\n"
    "        gain *= (1.f-sky)*(1.f-smoothstep(.80f,2.f,hi));\n"
    "        float delta=clamp(.34f*gain*(hp.x+hp.y),lo-yc,hi-yc);\n"
    "        float3 low=widen(min(min(min(hw,he),hc),min(hn,hs))), high=widen(max(max(max(hw,he),hc),max(hn,hs)));\n"
    "        out=clamp(out+c*(delta/max(yc,.01f)),low,high);\n"
    "    }\n"
    "    if (a.daylight>0.0f) out=daylight_grade(out,saturate(a.daylight),sky,lut);\n"
    "    if (packedOut) packed.write(uint4(pack9(out),0,0,0),p); else dst.write(float4(out,1),p);\n"
    "}\n";

static bool native_aa_sky_depth(id<MTLTexture> depth, uint64_t flags, unsigned w, unsigned h)
{
    if (!(flags & 8) || !depth || depth.textureType != MTLTextureType2D || depth.sampleCount != 1 ||
        depth.width != w || depth.height != h || !(depth.usage & MTLTextureUsageShaderRead))
        return false;
    return depth.pixelFormat == MTLPixelFormatDepth32Float ||
           depth.pixelFormat == MTLPixelFormatDepth32Float_Stencil8;
}


// Select using the actual image extent, not the allocation or the launcher preset.
// The Smart path supplies two finished real frames. Other interpolators retain
// their existing input colour and edge treatment.
static bool native_aa_eligible(unsigned w, unsigned h, unsigned out_w, unsigned out_h,
                               bool metalfx, bool cas, bool hdr, bool generating, bool smart)
{
    return metalfx && !cas && !hdr && w && h && w == out_w && h == out_h && (!generating || smart);
}

static bool native_aa_enabled(void)
{
    static bool enabled;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *s = getenv("SVX_NATIVE_AA");
        enabled = s && !strcmp(s, "1");
    });
    return enabled;
}

// The picture keeps the game's own colours unless this is asked for.
static float native_aa_daylight(void)
{
    static float amount;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *s = getenv("SVX_NATIVE_DAYLIGHT");
        amount = s && !strcmp(s, "1") ? 1.0f : 0.0f;
    });
    return amount;
}

// Compile only the formats in use. Fine detail can change while playing.
static id<MTLComputePipelineState> native_aa_variant(bool pack, bool sky, bool detail)
{
    static id<MTLLibrary> library;
    static dispatch_once_t compile;
    dispatch_once(&compile, ^{
        NSError *error = nil;
        if (native_grade_table())
            library = [device newLibraryWithSource:@(NATIVE_AA_SOURCE) options:nil error:&error];
        if (!library) fprintf(stderr, "silvex_metal: native AA unavailable: %s\n",
                              error.localizedDescription.UTF8String ?: "no grade texture");
    });
    if (!library) return nil;
    static id<MTLComputePipelineState> pipelines[8];
    static dispatch_once_t once[8];
    const unsigned index = (pack ? 1 : 0) | (sky ? 2 : 0) | (detail ? 4 : 0);
    dispatch_once(&once[index], ^{
        NSError *error = nil;
        MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
        bool flags[] = {pack, detail, sky};
        for (unsigned i = 0; i < 3; ++i)
            [values setConstantValue:&flags[i] type:MTLDataTypeBool atIndex:i];
        id<MTLFunction> fn = [library newFunctionWithName:@"native_finish" constantValues:values error:&error];
        if (fn) pipelines[index] = [device newComputePipelineStateWithFunction:fn error:&error];
        if (!pipelines[index]) fprintf(stderr, "silvex_metal: native AA variant %u unavailable: %s\n",
                                        index, error.localizedDescription.UTF8String ?: "unknown");
    });
    return pipelines[index];
}
