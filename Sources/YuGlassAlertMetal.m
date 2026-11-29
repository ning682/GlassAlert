#import "YuGlassAlertMetal.h"

#import "YuGlassAlertShaderSource.h"

#import <Metal/Metal.h>
#import <math.h>
#import <simd/simd.h>

typedef struct __attribute__((aligned(16))) {
    simd_float4 rect;
    simd_float4 lensIn;
    simd_float4 lensMix;
    simd_float4 blurCfg;
    simd_float4 blurAlpha;
    simd_float4 blurDist;
    simd_float4 map;
    simd_float4 faceCM[3];
    simd_float4 bleedCfg;
    simd_float4 bleedCM[3];
    simd_float4 sdr;
    simd_float4 hlKey;
    simd_float4 hlFill;
    simd_float4 hlMisc;
    simd_float4 hlCM[3];
    simd_float4 size;
} YGLUniforms;

// ----------------------------------------------------------------------- state

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLRenderPipelineState> gRenderPipe;
static id<MTLComputePipelineState> gDownsamplePipe;
static BOOL gAvailable;

static float satf(float x) { return x < 0 ? 0 : (x > 1 ? 1 : x); }
static float mixf(float a, float b, float t) { return a + (b - a) * t; }

static void yglLobe(float angle, float spread, float amount, simd_float4 *out) {
    float c = cosf(spread);
    if (c <= -1.0f && amount >= 1.0f) c = -1.01f;
    float inv = amount > 1e-6f ? 1.0f / amount - 2.0f : 0.0f;
    *out = simd_make_float4(sinf(angle), -cosf(angle), c, inv);
}

static void yglYccComposite(float white, float black, float saturation,
                            const float fill[4], simd_float4 out[3]) {
    const float luma[3] = {0.2126f, 0.7152f, 0.0722f};
    const float a = fill[3];
    const float keep = 1.0f - a;
    const float range = white - black;
    for (int r = 0; r < 3; r++) {
        float col[4] = {0, 0, 0, 0};
        for (int c = 0; c < 3; c++) {
            col[c] = keep * ((r == c ? saturation : 0.0f) + (range - saturation) * luma[c]);
        }
        col[3] = keep * black + fill[r] * a;
        out[r] = simd_make_float4(col[0], col[1], col[2], col[3]);
    }
}

static void yglVibrantMatrix(float a, float b, float c, simd_float4 out[3]) {
    const float luma[3] = {0.2125f, 0.7154f, 0.0721f};
    for (int r = 0; r < 3; r++) {
        float col[4] = {0, 0, 0, 0};
        for (int k = 0; k < 3; k++) col[k] = (r == k ? a : 0.0f) - b * luma[k];
        col[3] = c;
        out[r] = simd_make_float4(col[0], col[1], col[2], col[3]);
    }
}

static float yglHighlightSpread(float s) {
    static const float xs[4] = {160.f, 180.f, 200.f, 220.f};
    static const float ys[4] = {1.570796f, 2.055335f, 2.747534f, 2.792527f};
    if (s <= xs[0]) return ys[0];
    for (int i = 1; i < 4; i++) {
        if (s <= xs[i]) return mixf(ys[i - 1], ys[i], (s - xs[i - 1]) / (xs[i] - xs[i - 1]));
    }
    return ys[3];
}

static float yglSupercircleBlend(float halfSize, float radius) {
    if (radius <= 0) return 0;
    const float k = 1.5286649f;
    const float x = (k - halfSize / radius) / (k - 1.0f);
    return satf(x);
}

static BOOL yglInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gDevice = MTLCreateSystemDefaultDevice();
        if (!gDevice) return;
        gQueue = [gDevice newCommandQueue];

        MTLCompileOptions *options = [MTLCompileOptions new];
        options.fastMathEnabled = YES;
        NSError *error = nil;
        id<MTLLibrary> library =
            [gDevice newLibraryWithSource:[NSString stringWithUTF8String:kYuGlassAlertShaderSource]
                                  options:options
                                    error:&error];
        if (!library) {
            NSLog(@"[GlassAlert] Metal shader compile failed: %@", error);
            return;
        }

        MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"ygl_fullscreen_vertex"];
        desc.fragmentFunction = [library newFunctionWithName:@"ygl_glass_fragment"];
        desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        desc.colorAttachments[0].blendingEnabled = YES;
        desc.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
        desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
        desc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        gRenderPipe = [gDevice newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!gRenderPipe) {
            NSLog(@"[GlassAlert] render pipeline failed: %@", error);
            return;
        }

        id<MTLFunction> downsample = [library newFunctionWithName:@"ygl_downsample13"];
        if (downsample) {
            gDownsamplePipe = [gDevice newComputePipelineStateWithFunction:downsample error:&error];
            if (!gDownsamplePipe) {
                NSLog(@"[GlassAlert] downsample pipeline failed: %@", error);
            }
        }

        gAvailable = YES;
    });
    return gAvailable;
}

// -------------------------------------------------------------------- helpers

static id<MTLTexture> yglBackdropTexture(CGImageRef snapshot, BOOL *ok) {
    *ok = NO;
    size_t w = CGImageGetWidth(snapshot);
    size_t h = CGImageGetHeight(snapshot);
    if (w < 2 || h < 2) return nil;

    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                           width:w
                                                          height:h
                                                       mipmapped:YES];
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> texture = [gDevice newTextureWithDescriptor:desc];
    if (!texture) return nil;

    const size_t bpr = w * 4;
    void *bytes = malloc(bpr * h);
    if (!bytes) return nil;

    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(bytes, w, h, 8, bpr, space,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) {
        free(bytes);
        return nil;
    }
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), snapshot);
    CGContextRelease(ctx);

    [texture replaceRegion:MTLRegionMake2D(0, 0, w, h)
               mipmapLevel:0
                 withBytes:bytes
               bytesPerRow:bpr];
    free(bytes);
    *ok = YES;
    return texture;
}

static void yglBuildPyramid(id<MTLCommandBuffer> cb, id<MTLTexture> texture) {
    NSUInteger levels = texture.mipmapLevelCount;
    for (NSUInteger level = 1; level < levels; level++) {
        NSUInteger w = MAX((NSUInteger)1, texture.width >> level);
        NSUInteger h = MAX((NSUInteger)1, texture.height >> level);
        if (w == 1 && h == 1 && level > 1) break;

        id<MTLTexture> src =
            [texture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                        textureType:MTLTextureType2D
                                             levels:NSMakeRange(level - 1, 1)
                                             slices:NSMakeRange(0, 1)];
        id<MTLTexture> dst =
            [texture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                        textureType:MTLTextureType2D
                                             levels:NSMakeRange(level, 1)
                                             slices:NSMakeRange(0, 1)];

        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        [enc setComputePipelineState:gDownsamplePipe];
        [enc setTexture:src atIndex:0];
        [enc setTexture:dst atIndex:1];
        MTLSize threads = MTLSizeMake(8, 8, 1);
        MTLSize groups = MTLSizeMake((w + 7) / 8, (h + 7) / 8, 1);
        [enc dispatchThreadgroups:groups threadsPerThreadgroup:threads];
        [enc endEncoding];
    }
}

static void yglFreeBuffer(void *info, const void *data, size_t size) {
    (void)info; (void)size;
    free((void *)data);
}

// -------------------------------------------------------------------- public

BOOL YuGlassAlertMetalAvailable(void) {
    return yglInit();
}

static int gMetalState = 0;
static dispatch_once_t gWarmUpOnce;

void YuGlassAlertMetalWarmUp(void) {
    dispatch_once(&gWarmUpOnce, ^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            gMetalState = YuGlassAlertMetalAvailable() ? 1 : -1;
        });
    });
}

int YuGlassAlertMetalState(void) {
    return gMetalState;
}

CGImageRef YuGlassAlertMetalRenderGlass(CGImageRef snapshot, CGSize ptSize, CGFloat radius,
                                        CGFloat outputScale, BOOL dark) {
    if (!yglInit() || snapshot == NULL || ptSize.width < 40 || ptSize.height < 30) return NULL;
    if (outputScale < 1) outputScale = 1;

    BOOL uploadOK = NO;
    id<MTLTexture> backdrop = yglBackdropTexture(snapshot, &uploadOK);
    if (!backdrop || !uploadOK) return NULL;

    const NSUInteger outW = (NSUInteger)llround(ptSize.width * outputScale);
    const NSUInteger outH = (NSUInteger)llround(ptSize.height * outputScale);
    if (outW < 2 || outH < 2) return NULL;

    MTLTextureDescriptor *outDesc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                           width:outW
                                                          height:outH
                                                       mipmapped:NO];
    outDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    outDesc.storageMode = MTLStorageModeShared;
    id<MTLTexture> output = [gDevice newTextureWithDescriptor:outDesc];
    if (!output) return NULL;

    // ---- pack uniforms (Glassify's calibrated Regular glass, dark/light) ----
    const float w = (float)ptSize.width;
    const float h = (float)ptSize.height;
    const float s = w < h ? w : h;
    const float t = satf((s - 48.f) / 112.f);

    YGLUniforms uni;
    memset(&uni, 0, sizeof(uni));

    const float radiusPts = (float)radius;
    uni.rect = simd_make_float4(w * 0.5f, h * 0.5f, radiusPts,
                                yglSupercircleBlend((w < h ? w : h) * 0.5f, radiusPts));

    const float innerAmount = -fminf(0.8f * s, 60.f);
    const float innerHeight = fminf(0.25f * s, 20.f);
    const float outerAmount = 0.2f * s;
    const float outerHeight = 0.125f * s;
    uni.lensIn = simd_make_float4(innerAmount, 1.f / fmaxf(innerHeight, 1e-3f),
                                  outerAmount, 1.f / fmaxf(outerHeight, 1e-3f));
    uni.lensMix = simd_make_float4(-1.f, -0.666667f, 0.3f, 1.f);

    const float backdropPxPerPt = (float)backdrop.width / w;
    const float maxLod = log2f((float)MIN(backdrop.width, backdrop.height));
    uni.blurCfg = simd_make_float4(4.f / 3.f + 8.f / 3.f * t, backdropPxPerPt, 0.5f, maxLod);
    uni.blurAlpha = simd_make_float4(1.f, 0.5f, 0.f, -0.5f);
    uni.blurDist = simd_make_float4(-0.5f * s, -1.f, 0.f, 0.f);
    uni.map = simd_make_float4(0.f, 0.f, 1.f / w, 1.f / h);

    // Face.
    float faceFill[4] = {0, 0, 0, 0.4f};
    if (dark) {
        yglYccComposite(0.6f, 0.2f, 1.0f, faceFill, uni.faceCM);
    } else {
        float lightFill[4] = {1, 1, 1, 0.4f};
        yglYccComposite(1.03f, 0.5f, 1.0f, lightFill, uni.faceCM);
    }

    // Colour bleed at the rim.
    const float bleedAmount = 0.35f * s;
    uni.bleedCfg = simd_make_float4(bleedAmount, 1.f / fmaxf(bleedAmount, 1e-3f),
                                    dark ? 0.8f : 0.5f, 1.f);
    float bleedFill[4] = {0, 0, 0, 0};
    if (dark) yglYccComposite(0.5f, 0.f, 1.0f, bleedFill, uni.bleedCM);
    else yglYccComposite(1.f, 0.9f, 1.2f, bleedFill, uni.bleedCM);

    uni.sdr = simd_make_float4(1.f, -0.666667f, -0.333333f, 0.97f);

    const float spread = yglHighlightSpread(s);
    yglLobe(-M_PI_4, spread, 0.5f, &uni.hlKey);
    yglLobe(3.f * (float)M_PI_4, spread, 0.5f, &uni.hlFill);
    uni.hlMisc = simd_make_float4(1.f, 0.7f, 1.f, 1.f);
    if (dark) yglVibrantMatrix(3.f, 1.65f, 0.15f, uni.hlCM);
    else yglVibrantMatrix(1.5f, 1.4f, 0.9f, uni.hlCM);

    uni.size = simd_make_float4(w, h, (float)outputScale, 0.f);

    // ---- encode ----
    id<MTLCommandBuffer> cb = [gQueue commandBuffer];
    yglBuildPyramid(cb, backdrop);

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = output;
    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);

    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
    [enc setRenderPipelineState:gRenderPipe];
    simd_float4 surfaceSize = simd_make_float4(w, h, 0, 0);
    [enc setVertexBytes:&surfaceSize length:sizeof(surfaceSize) atIndex:0];
    [enc setFragmentBytes:&uni length:sizeof(uni) atIndex:0];
    [enc setFragmentTexture:backdrop atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];

    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status == MTLCommandBufferStatusError) return NULL;

    // ---- read back ----
    const NSUInteger outBPR = outW * 4;
    void *pixels = malloc(outBPR * outH);
    if (!pixels) return NULL;
    [output getBytes:pixels bytesPerRow:outBPR fromRegion:MTLRegionMake2D(0, 0, outW, outH) mipmapLevel:0];

    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixels, outBPR * outH, yglFreeBuffer);
    CGImageRef image = CGImageCreate(outW, outH, 8, 32, outBPR, space,
                                     kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast,
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
    return image;
}
