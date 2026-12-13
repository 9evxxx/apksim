// HWUI-on-GPU spike (docs/internals/hwui-gpu-spike.md): replays frames captured from a running instance
// (`skp DIR N`) through the same Skia revision HWUI uses, on one of three backends, and reports what each costs:
//   raster  SkSurfaces::Raster, what HWUI's host CPU pipeline does today
//   metal   Ganesh on Metal
//   angle   Ganesh on GLES, through ANGLE's libEGL/libGLESv2 (--angle-dir), as SkiaOpenGLPipeline would run
// One process per run, so context creation, cold shader compiles and the footprint are each run's own.
// Not part of apksim: built by scripts/spike/build-skpbench.sh against work/aosp/skia.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <sys/stat.h>
#include <unistd.h>
#include <algorithm>
#include <map>
#include <string>
#include <vector>

#include "include/codec/SkCodec.h"
#include "include/codec/SkPngDecoder.h"
#include "include/core/SkBitmap.h"
#include "include/core/SkCanvas.h"
#include "include/core/SkColorSpace.h"
#include "include/core/SkData.h"
#include "include/core/SkFontMgr.h"
#include "include/core/SkImage.h"
#include "include/core/SkPicture.h"
#include "include/core/SkSerialProcs.h"
#include "include/core/SkStream.h"
#include "include/core/SkSurface.h"
#include "include/core/SkTypeface.h"
#include "include/encode/SkPngEncoder.h"
#include "include/gpu/ganesh/GrBackendSurface.h"
#include "include/gpu/ganesh/GrContextOptions.h"
#include "include/gpu/ganesh/GrDirectContext.h"
#include "include/gpu/ganesh/SkSurfaceGanesh.h"
#include "include/gpu/ganesh/gl/GrGLAssembleInterface.h"
#include "include/gpu/ganesh/gl/GrGLBackendSurface.h"
#include "include/gpu/ganesh/gl/GrGLDirectContext.h"
#include "include/gpu/ganesh/gl/GrGLInterface.h"
#include "include/gpu/ganesh/gl/GrGLTypes.h"
#include "include/gpu/ganesh/mtl/GrMtlBackendContext.h"
#include "include/gpu/ganesh/mtl/GrMtlDirectContext.h"
#include "include/ports/SkFontMgr_directory.h"

static double nowMs() {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return mach_absolute_time() * (double)tb.numer / tb.denom / 1e6;
}

static double footprintMB() {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1;
    return info.phys_footprint / 1048576.0;
}

// A shader cache on disk, as HWUI's ShaderCache keeps one in the app's cache folder.
class DiskCache : public GrContextOptions::PersistentCache {
public:
    explicit DiskCache(std::string dir) : fDir(std::move(dir)) { mkdir(fDir.c_str(), 0755); }
    sk_sp<SkData> load(const SkData& key) override {
        sk_sp<SkData> d = SkData::MakeFromFileName(path(key).c_str());
        (d ? hits : misses)++;
        return d;
    }
    void store(const SkData& key, const SkData& data, const SkString&) override {
        SkFILEWStream out(path(key).c_str());
        out.write(data.data(), data.size());
        stores++;
        bytes += data.size();
    }
    int hits = 0, misses = 0, stores = 0;
    size_t bytes = 0;

private:
    std::string path(const SkData& key) {
        uint64_t h = 1469598103934665603ull;
        for (size_t i = 0; i < key.size(); i++) h = (h ^ key.bytes()[i]) * 1099511628211ull;
        char name[32];
        snprintf(name, sizeof name, "/%016llx", (unsigned long long)h);
        return fDir + name;
    }
    std::string fDir;
};

// EGL, loaded from ANGLE's dylibs: nothing here links against a GL.
typedef void* EGLDisplay; typedef void* EGLConfig; typedef void* EGLSurface; typedef void* EGLContext;
typedef int EGLint; typedef unsigned EGLBoolean; typedef unsigned EGLenum; typedef intptr_t EGLAttrib;
struct Egl {
    EGLDisplay (*GetPlatformDisplay)(EGLenum, void*, const EGLAttrib*);
    EGLBoolean (*Initialize)(EGLDisplay, EGLint*, EGLint*);
    EGLBoolean (*ChooseConfig)(EGLDisplay, const EGLint*, EGLConfig*, EGLint, EGLint*);
    EGLSurface (*CreatePbufferSurface)(EGLDisplay, EGLConfig, const EGLint*);
    EGLContext (*CreateContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint*);
    EGLBoolean (*MakeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);
    void* (*GetProcAddress)(const char*);
    EGLint (*GetError)();
    const char* (*QueryString)(EGLDisplay, EGLint);
};

static sk_sp<GrDirectContext> makeAngle(const std::string& dir, int w, int h, const GrContextOptions& opts,
                                        std::string* renderer) {
    void* gles = dlopen((dir + "/libGLESv2.dylib").c_str(), RTLD_NOW | RTLD_GLOBAL);
    void* egl = dlopen((dir + "/libEGL.dylib").c_str(), RTLD_NOW | RTLD_GLOBAL);
    if (!gles || !egl) { fprintf(stderr, "angle: %s\n", dlerror()); return nullptr; }
    static Egl e;
#define SYM(n) e.n = (decltype(e.n))dlsym(egl, "egl" #n); if (!e.n) { fprintf(stderr, "no egl" #n "\n"); return nullptr; }
    SYM(GetPlatformDisplay) SYM(Initialize) SYM(ChooseConfig) SYM(CreatePbufferSurface) SYM(CreateContext)
    SYM(MakeCurrent) SYM(GetProcAddress) SYM(GetError) SYM(QueryString)
#undef SYM
    // EGL_PLATFORM_ANGLE_ANGLE, type Metal.
    const EGLAttrib dattrs[] = {0x3203, 0x3489, 0x3038};
    EGLDisplay dpy = e.GetPlatformDisplay(0x3202, nullptr, dattrs);
    if (!dpy || !e.Initialize(dpy, nullptr, nullptr)) { fprintf(stderr, "eglInitialize %x\n", e.GetError()); return nullptr; }
    const EGLint cattrs[] = {0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, 0x3026, 8, /*SURFACE_TYPE PBUFFER*/ 0x3033, 0x0001,
                             /*RENDERABLE_TYPE ES3*/ 0x3040, 0x0040, 0x3038};
    EGLConfig cfg; EGLint n = 0;
    if (!e.ChooseConfig(dpy, cattrs, &cfg, 1, &n) || n < 1) { fprintf(stderr, "eglChooseConfig %x\n", e.GetError()); return nullptr; }
    const EGLint sattrs[] = {0x3057, w, 0x3056, h, 0x3038};
    EGLSurface surf = e.CreatePbufferSurface(dpy, cfg, sattrs);
    const EGLint xattrs[] = {0x3098, 3, 0x3038};
    EGLContext ctx = e.CreateContext(dpy, cfg, nullptr, xattrs);
    if (!surf || !ctx || !e.MakeCurrent(dpy, surf, surf, ctx)) { fprintf(stderr, "egl context %x\n", e.GetError()); return nullptr; }
    sk_sp<const GrGLInterface> iface = GrGLMakeAssembledInterface(
            nullptr, [](void*, const char* name) { return (GrGLFuncPtr)e.GetProcAddress(name); });
    if (!iface) { fprintf(stderr, "no GL interface\n"); return nullptr; }
    typedef const unsigned char* (*GetString)(unsigned);
    GetString gs = (GetString)e.GetProcAddress("glGetString");
    if (gs) *renderer = std::string((const char*)gs(0x1F01)) + " / " + (const char*)gs(0x1F02);
    return GrDirectContexts::MakeGL(iface, opts);
}

// skpbench --diff A.png B.png: how far two replays of one frame are apart (largest channel difference per pixel).
static int diffImages(const char* fa, const char* fb) {
    SkCodecs::Register(SkPngDecoder::Decoder());
    SkBitmap a, b;
    for (auto [f, bm] : {std::pair{fa, &a}, std::pair{fb, &b}}) {
        sk_sp<SkData> d = SkData::MakeFromFileName(f);
        sk_sp<SkImage> img = d ? SkImages::DeferredFromEncodedData(d) : nullptr;
        if (!img) { fprintf(stderr, "cannot read %s\n", f); return 1; }
        bm->allocPixels(SkImageInfo::Make(img->width(), img->height(), kRGBA_8888_SkColorType, kUnpremul_SkAlphaType));
        img->readPixels(nullptr, bm->pixmap(), 0, 0);
    }
    if (a.width() != b.width() || a.height() != b.height()) { fprintf(stderr, "sizes differ\n"); return 1; }
    long over[256] = {0}; double sum = 0; int max = 0; long n = (long)a.width() * a.height();
    for (int y = 0; y < a.height(); y++) {
        const uint8_t* pa = (const uint8_t*)a.getAddr(0, y); const uint8_t* pb = (const uint8_t*)b.getAddr(0, y);
        for (int x = 0; x < a.width() * 4; x += 4) {
            int d = 0;
            for (int c = 0; c < 4; c++) d = std::max(d, abs(pa[x + c] - pb[x + c]));
            over[d]++; sum += d; max = std::max(max, d);
        }
    }
    auto share = [&](int t) { long c = 0; for (int i = t + 1; i < 256; i++) c += over[i]; return c * 100.0 / n; };
    printf("pixels differing by more than 0: %.3f%%, 1: %.3f%%, 2: %.3f%%, 4: %.3f%%, 16: %.3f%%; mean %.3f max %d\n",
           share(0), share(1), share(2), share(4), share(16), sum / n, max);
    return 0;
}

int main(int argc, char** argv) {
    @autoreleasepool {
    if (argc == 4 && !strcmp(argv[1], "--diff")) return diffImages(argv[2], argv[3]);
    std::string backend = "raster", angleDir, cacheDir, outPrefix, fontDir;
    int loops = 20;
    bool readback = false, sync = true;
    double paceMs = 0;   // frames start on a grid, as vsync starts them, instead of back to back
    std::vector<std::string> files;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "--backend") backend = argv[++i];
        else if (a == "--angle-dir") angleDir = argv[++i];
        else if (a == "--cache") cacheDir = argv[++i];
        else if (a == "--out") outPrefix = argv[++i];
        else if (a == "--fonts") fontDir = argv[++i];
        else if (a == "--loops") loops = atoi(argv[++i]);
        else if (a == "--readback") readback = true;
        else if (a == "--nosync") sync = false;
        else if (a == "--pace-ms") paceMs = atof(argv[++i]);
        else files.push_back(a);
    }
    if (files.empty()) { fprintf(stderr, "usage: skpbench --backend raster|metal|angle [--angle-dir DIR] [--cache DIR] "
                                         "[--loops N] [--readback] [--nosync] [--out PREFIX] [--fonts DIR] FRAME.skp...\n"); return 2; }
    double tStart = nowMs();
    double fp0 = footprintMB();

    // Pictures. A Bitmap an app draws in every frame is one image on a device, so identical encoded images are one
    // SkImage here too (one upload); they are decoded now, as HWUI's Bitmaps already are.
    SkCodecs::Register(SkPngDecoder::Decoder());
    sk_sp<SkFontMgr> fonts = fontDir.empty() ? nullptr : SkFontMgr_New_Custom_Directory(fontDir.c_str());
    static std::map<std::pair<uint64_t, size_t>, sk_sp<SkImage>> images;
    SkDeserialProcs procs;
    procs.fImageDataProc = [](sk_sp<SkData> data, std::optional<SkAlphaType>, void*) -> sk_sp<SkImage> {
        uint64_t h = 1469598103934665603ull;
        for (size_t i = 0; i < data->size(); i += 7) h = (h ^ data->bytes()[i]) * 1099511628211ull;
        auto key = std::make_pair(h, data->size());
        auto it = images.find(key);
        if (it != images.end()) return it->second;
        sk_sp<SkImage> lazy = SkImages::DeferredFromEncodedData(data);
        sk_sp<SkImage> img = lazy ? lazy->makeRasterImage() : nullptr;
        if (!img && getenv("SKPBENCH_DEBUG")) fprintf(stderr, "image %zu bytes: lazy=%d\n", data->size(), lazy != nullptr);
        if (img && getenv("SKPBENCH_DEBUG")) fprintf(stderr, "image %dx%d from %zu bytes\n", img->width(), img->height(), data->size());
        images[key] = img;
        return img;
    };
    // In a picture file the proc is handed the stream itself (SkPictureData::parseStreamTag), not bytes.
    procs.fTypefaceProc = [](const void* data, size_t length, void* ctx) -> sk_sp<SkTypeface> {
        if (length != sizeof(SkStream*)) return nullptr;
        sk_sp<SkTypeface> tf = SkTypeface::MakeDeserialize(*(SkStream* const*)data, sk_ref_sp((SkFontMgr*)ctx));
        if (!tf && getenv("SKPBENCH_DEBUG")) fprintf(stderr, "typeface: none\n");
        return tf;
    };
    procs.fTypefaceCtx = fonts.get();
    std::vector<sk_sp<SkPicture>> pics;
    int w = 0, h = 0;
    for (auto& f : files) {
        sk_sp<SkData> d = SkData::MakeFromFileName(f.c_str());
        sk_sp<SkPicture> p = d ? SkPicture::MakeFromData(d.get(), &procs) : nullptr;
        if (!p) { fprintf(stderr, "cannot read %s\n", f.c_str()); return 1; }
        w = std::max(w, (int)p->cullRect().width());
        h = std::max(h, (int)p->cullRect().height());
        pics.push_back(p);
    }
    double fpLoaded = footprintMB();

    SkImageInfo info = SkImageInfo::Make(w, h, kRGBA_8888_SkColorType, kPremul_SkAlphaType, SkColorSpace::MakeSRGB());
    SkSurfaceProps props(0, kUnknown_SkPixelGeometry);
    sk_sp<GrDirectContext> gr;
    sk_sp<SkSurface> surface;
    std::string renderer = "Skia CPU";
    DiskCache* cache = cacheDir.empty() ? nullptr : new DiskCache(cacheDir);
    GrContextOptions opts;   // RenderThread::initGrContextOptions
    opts.fPreferExternalImagesOverES3 = true;
    opts.fDisableDistanceFieldPaths = true;
    opts.fReduceOpsTaskSplitting = GrContextOptions::Enable::kYes;
    opts.fPersistentCache = cache;
    double tInit0 = nowMs();
    if (backend == "raster") {
        surface = SkSurfaces::Raster(info, &props);
    } else if (backend == "metal") {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        GrMtlBackendContext bc;
        bc.fDevice.retain((__bridge GrMTLHandle)device);
        bc.fQueue.retain((__bridge GrMTLHandle)queue);
        opts.fShaderCacheStrategy = GrContextOptions::ShaderCacheStrategy::kBackendSource;
        gr = GrDirectContexts::MakeMetal(bc, opts);
        renderer = std::string("Metal / ") + device.name.UTF8String;
        if (gr) surface = SkSurfaces::RenderTarget(gr.get(), skgpu::Budgeted::kNo, info, 0, &props);
    } else if (backend == "angle") {
        opts.fShaderCacheStrategy = GrContextOptions::ShaderCacheStrategy::kBackendBinary;
        gr = makeAngle(angleDir, w, h, opts, &renderer);
        if (!gr) fprintf(stderr, "angle: no GrDirectContext (%s)\n", renderer.c_str());
        if (gr) {
            GrGLFramebufferInfo fb{0, 0x8058 /*GL_RGBA8*/};
            GrBackendRenderTarget rt = GrBackendRenderTargets::MakeGL(w, h, 0, 8, fb);
            surface = SkSurfaces::WrapBackendRenderTarget(gr.get(), rt, kBottomLeft_GrSurfaceOrigin, kRGBA_8888_SkColorType,
                                                          SkColorSpace::MakeSRGB(), &props);
        }
    }
    if (!surface) { fprintf(stderr, "no surface for backend %s\n", backend.c_str()); return 1; }
    // CacheManager's budget: 12 screens of RGBA.
    if (gr) gr->setResourceCacheLimit((size_t)w * h * 12 * 4);
    double initMs = nowMs() - tInit0;
    double fpInit = footprintMB();

    SkBitmap pixels;
    pixels.allocPixels(info);
    auto drawFrame = [&](SkPicture* p) {
        double t0 = nowMs();
        SkCanvas* c = surface->getCanvas();
        if (getenv("SKPBENCH_EMPTY")) c->clear(SK_ColorBLUE); else c->drawPicture(p);
        if (gr) gr->flushAndSubmit(surface.get(), sync ? GrSyncCpu::kYes : GrSyncCpu::kNo);
        if (readback && gr) surface->readPixels(pixels.pixmap(), 0, 0);
        return nowMs() - t0;
    };

    // First pass: cold (shader compiles, uploads, glyph atlas).
    std::vector<double> first;
    for (auto& p : pics) first.push_back(drawFrame(p.get()));
    double firstFrameAt = tInit0 - tStart + initMs + first[0];
    double fpFirst = footprintMB();
    std::vector<double> steady;
    double next = nowMs();
    double fpPeak = 0;
    for (int l = 0; l < loops; l++)
        for (auto& p : pics) {
            if (paceMs > 0) {
                next += paceMs;
                double wait = next - nowMs();
                if (wait > 0) usleep((useconds_t)(wait * 1000)); else next = nowMs();
            }
            steady.push_back(drawFrame(p.get()));
            if ((steady.size() & 63) == 0) fpPeak = std::max(fpPeak, footprintMB());
        }
    if (gr) gr->flushAndSubmit(GrSyncCpu::kYes);
    double fpSteady = footprintMB();
    int resCount = 0; size_t resBytes = 0;
    if (gr) gr->getResourceCacheUsage(&resCount, &resBytes);

    if (!outPrefix.empty()) {
        for (size_t i = 0; i < pics.size(); i++) {
            drawFrame(pics[i].get());
            if (gr) gr->flushAndSubmit(surface.get(), GrSyncCpu::kYes);
            surface->readPixels(pixels.pixmap(), 0, 0);
            char name[512];
            snprintf(name, sizeof name, "%s-%03zu.png", outPrefix.c_str(), i);
            SkFILEWStream out(name);
            SkPngEncoder::Encode(&out, pixels.pixmap(), {});
        }
    }
    // Idle: what a quiet screen keeps (HWUI trims its caches on idle too).
    if (gr) { gr->performDeferredCleanup(std::chrono::milliseconds(0)); gr->flushAndSubmit(GrSyncCpu::kYes); }
    // The GPU driver hands its transient pools back a while after the last frame: read again after a rest.
    if (getenv("SKPBENCH_IDLE_MS")) usleep(atoi(getenv("SKPBENCH_IDLE_MS")) * 1000);
    double fpIdle = footprintMB();

    if (getenv("SKPBENCH_VMMAP")) {
        char cmd[256];
        snprintf(cmd, sizeof cmd, "vmmap --summary %d | awk '/^REGION TYPE/,0' | sort -k3 -n -r -t'|' | head -40 1>&2", getpid());
        system(cmd);
        snprintf(cmd, sizeof cmd, "footprint %d 2>&1 | head -40 1>&2", getpid());
        system(cmd);
    }
    std::vector<double> s = steady;
    std::sort(s.begin(), s.end());
    auto pct = [&](double q) { return s.empty() ? 0.0 : s[std::min(s.size() - 1, (size_t)(s.size() * q))]; };
    double sum = 0; for (double v : s) sum += v;
    double firstSum = 0, firstMax = 0; for (double v : first) { firstSum += v; firstMax = std::max(firstMax, v); }
    printf("{\"backend\":\"%s\",\"renderer\":\"%s\",\"size\":\"%dx%d\",\"frames\":%zu,\"loops\":%d,\"readback\":%s,\"sync\":%s,"
           "\"init_ms\":%.2f,\"first_frame_ms\":%.2f,\"first_frame_at_ms\":%.2f,\"first_pass_avg_ms\":%.2f,\"first_pass_max_ms\":%.2f,"
           "\"avg_ms\":%.3f,\"p50_ms\":%.3f,\"p95_ms\":%.3f,\"p99_ms\":%.3f,\"max_ms\":%.3f,"
           "\"fp_start_mb\":%.1f,\"fp_loaded_mb\":%.1f,\"fp_init_mb\":%.1f,\"fp_first_mb\":%.1f,\"fp_steady_mb\":%.1f,\"fp_running_peak_mb\":%.1f,\"fp_idle_mb\":%.1f,"
           "\"gpu_cache_mb\":%.1f,\"gpu_resources\":%d,\"cache_hits\":%d,\"cache_misses\":%d,\"cache_stores\":%d,\"cache_kb\":%zu}\n",
           backend.c_str(), renderer.c_str(), w, h, pics.size(), loops, readback ? "true" : "false", sync ? "true" : "false",
           initMs, first[0], firstFrameAt, firstSum / first.size(), firstMax,
           s.empty() ? 0 : sum / s.size(), pct(0.5), pct(0.95), pct(0.99), s.empty() ? 0 : s.back(),
           fp0, fpLoaded, fpInit, fpFirst, fpSteady, fpPeak, fpIdle, resBytes / 1048576.0, resCount,
           cache ? cache->hits : 0, cache ? cache->misses : 0, cache ? cache->stores : 0, cache ? cache->bytes / 1024 : 0);
    }
    return 0;
}
