# Plan: gaps found against droidsim (2026-12-12)

Not started: this is a plan, nothing here is built. It comes from running apksim 0.88.0 beside the simulator the
Android CLI ships as a preview (`ANDROID_CLI_APKSIM=1 android apksim`, CLI 1.1.17205650, which calls itself droidsim:
real ART and the Android 17 framework built for macOS, HWUI on ANGLE, a bundled Chromium WebView) on nine APKs: the
test app, the owner's app (a large debug build) and seven of `scripts/corpus.json`.

**Decisions (the owner's, 2026-12-12):**
- apksim does **not** move to ART. HotSpot, the translator and Robolectric stay.
- **Speed and memory are the product.** Every item below has a budget for both, and an item that cannot meet its
  budget is cut down or dropped, not merged.
- HWUI moves from its CPU pipeline to a GPU one, and the hand-written Metal paths it makes unnecessary go (track B).
- Flutter apps must run (track C).
- droidsim is offered as a backup engine for apps apksim cannot run, if the licence allows (track G: it does, with
  the rules there).
- The other gaps get fixed (tracks D, E, F).

**ART, looked at again (2026-12-19).** The question came back: droidsim runs real ART, so does it have fewer
compatibility failures, and is a port of ART to macOS worth it? Partly, and not now.
- What ART gives without work is the VM: any DEX file loads, at run time too, and verification, reflection, class
  loading order and JNI are a device's. Here each of those is the translator's or a shadow's, and a gap in one shows
  as a failure (D6 was one: every class of a `DexClassLoader` was not found).
- What was measured failing is mostly elsewhere. Of the three apps that failed here, one was the class path (D1),
  one Flutter's native side (C) and one a Go library's system calls (D3). droidsim failed the last two as well, and
  the owner's app besides, in its framework's code. ART does not supply a framework, native EGL or a WebView: those
  are the same work on either VM.
- The port is large. Apple Silicon gives a process no memory below 4 GB (checked on macOS 26.1: fixed mappings
  there fail with ENOMEM, and a binary linked with a small page zero is killed at exec), ART keeps heap references
  as 32-bit addresses, AOSP's ART build has macOS turned off, and the one public port (`tiann/art-darwin`) is an
  interpreter-only Android 13 ART. Generated code then needs macOS's rules for writable and executable pages. And
  the framework on ART is a second project of the same size: Robolectric's jar is built for a JVM.
- What it would cost the product: the 0.22 s warm launch (a pre-booted HotSpot standby and its AOT cache), the
  footprints in "What was measured", and the ~4,100 device tests that pass today all rest on HotSpot.
- So: the five items of "Compatibility first" below, in that order, then droidsim as the backup engine (G2) for
  what is left. Look again when D5's launch run shows a steady share of failures that are the VM's (a class that
  will not translate or verify, reflection or class loading that differs from a device's) rather than the
  framework's or native code's, or when JVMTI tooling for app code becomes a goal.

## Compatibility first (updated 2026-12-20)

The five things that buy the most compatibility without changing the VM, in order. The state is origin/main's on
2026-12-20; each item's own section below has the detail.

| | Item | State | What is left |
|---|---|---|---|
| 1 | **D1.** The runtime's libraries hide the app's | Shipped (#775, #977): Guava, its annotation jars, the test-parameter injector, SnakeYAML and Bouncy Castle are relocated | Done. ASM, ICU4J, Conscrypt, sqlite4java, `javax.inject` and the test API (JUnit, Hamcrest, the AndroidX test monitor) stay on the shared path, each for a reason written in translator-and-caches.md "The runtime's libraries" |
| 2 | **D6.** Code loaded at run time | Shipped (#964, #982): `DexClassLoader`, `PathClassLoader`, `DelegateLastClassLoader` and `InMemoryDexClassLoader`, reflective `pathList` patching on `Context.getClassLoader()`, class cache, plugin native libraries, system-loader isolation, DEX 041 containers, checksum check and `close()` freeing bytes | One corpus app that loads a plugin or dynamic feature at start (D5); `SomeClass.class.getClassLoader()` still has no `pathList`; hot-fixing a class already loaded on the same launch |
| 3 | **C, D3.** Flutter and other native stacks | C1 shipped (#785): Flutter's system calls. D3 shipped (#983): Go libraries (WireGuard, syncup) run on arm64 (raw `svc #0` rewriting, per-thread TLS, `mincore` page-size fix, `setresuid`/`setresgid`) | C2-C5 (Flutter native EGL/GLES, `ANativeWindow`, `FlutterActivity`/`FlutterJNI`, Dart VM AOT guest, fixture & corpus) |
| 4 | **F1.** A WebView | Not started. A provider package answers (#885), pages do not load | All of F1 |
| 5 | **D5.** The corpus, run | Shipped (#780, #924, #975): weekly headless launch run with baseline comparison and failure-kind classification (`vm`, `framework`, `native`, `other`) | More apps per stack (including a dynamic-loading app) |

Also shipped since this plan was written: A1 (#776), A2 (#783), A3 (#773), A4 (#784, #793, #830, #921), B0 closed as no-go (#787), D2 (#782), D4 (#777), E1 (#774), E2 (#781), E3 (#778), E4 (#779), G1 (#978, state folder moved out of `~/.apksim`; separate Caches split left as optional follow-up), G2 (#979, `--engine droidsim`).

## What was measured

The Mac's load average was 25-40 throughout (other sessions' builds), so the launch figures are a loaded machine's.
Six interleaved rounds; first frame is wall time from starting the command.

| | apksim 0.88.0 | droidsim |
|---|---|---|
| Test app, first frame under load (median / best) | cold 2.34 / 0.76 s, warm 2.29 / 1.24 s | 3.10 / 1.53 s |
| Wikipedia, first frame under load | cold 4.36 / 1.67 s, warm 4.40 / 1.07 s | **1.92 / 1.42 s** |
| Warm launch on a quiet machine | ~0.22 s (bench.py; 0.24 s seen once here) | not measured; no standby, 0.5-1 s is its wrapper |
| Footprint 10 s after first frame, test app | **142 MB** (plus a ~155-175 MB standby) | 246 MB |
| Footprint, Wikipedia | **181 MB** | 286 MB |
| Shader tab at 120 Hz | 117-119 fps, 82-84% on the grid | 118 fps (its default is 60 Hz) |
| Apps that reach a screen | 7 of 9 | 6 of 9 |

What failed here: a Media3 player (the runtime's Guava hides the app's own, D1), a Flutter app (`pipe2`, epoll,
native EGL, C), a Go library app (hangs after framework-ready, D3). droidsim failed on the owner's app (a crash in
its framework's Health Connect code) and on the Flutter and Go apps too. Other gaps the comparison showed: no WebView
at all (the `webview` feature is not listed; F), no split APKs (D2), no ANR watchdog, no documented exit statuses
(E), and both tools keep state in `~/.apksim` (G1).

Things droidsim has that apksim already has, so nothing to do: GPX location routes (`location gpx FILE`), device
presets (`--device`), an adb endpoint, `am instrument`, JDWP.

## Who does what

Each task names the model for the session that builds it. The rule behind the names:

| Model | Gets | Why |
|---|---|---|
| **Fable 5.2** | Work with no known answer: a mechanism to find, native code, a design that later tasks build on (A1, A2, B0-B2, C2-C4, F1) | A wrong guess here costs the most (CLAUDE.md: two guesses once broke hundreds of tests) |
| **Opus 5.5** | Large changes whose shape is known (B3, C1, D1-D3, D6, G2, memory work in A4) | Needs care across the translator, loader and caches, not discovery |
| **Sonnet 5.5** | Specified features with a clear test (A3, D4, D5, E1-E4, G1), and the review of every pull request as today | The spec below is the hard part |
| **Haiku 5.5** | Docs, site pages, bookkeeping rows, merges, PR text | Mechanical |

Every task follows AGENTS.md: a branch in its own worktree, a failing fixture or check before the fix, interleaved
A/B numbers in the pull request, the bookkeeping rows (launch options, stub census, docs nav), the `pr-reviewer`
pass. A task that changes launch or memory states its numbers against the budgets in track A.

## Track A: speed and memory (first, and a gate on everything after)

**A1. Launches under CPU load. Fable 5.2. 1-2 weeks.** The largest weakness found. With the machine busy a warm
launch took 1.2-2.7 s for the test app and up to 4.6 s for Wikipedia, though the hand-off itself stayed fast
(`jvm-main` 76-180 ms); droidsim slowed down far less. One run logged `memory pressure: collected in 52 ms` between
activity-resumed and first-frame.
- First build the measurement: `bench.py --load N` starts N busy threads (N = cores, 2x cores) so the result does
  not depend on what else the Mac is doing. Interleave loaded and quiet runs.
- Then trace, do not guess. Candidates to confirm or rule out: the standby's threads carrying a background QoS into
  the launch they become (a process that sat idle for minutes); the main thread waiting on translator or class-cache
  worker threads that a busy machine starves; JIT compile threads competing with the main thread where the AOT cache
  has no code (an app that is not the one trained on); the memory-pressure collection firing mid-launch.
- Budget to reach: warm first frame of the test app under a load of 2x cores within 2x its quiet time; Wikipedia
  warm under load faster than droidsim's 1.9 s.
- Check: `bench.py` quiet numbers unchanged (`startup-gate`), the loaded numbers in the pull request.

**A2. Launch of apps the cache was not trained on. Fable 5.2. 1-2 weeks, after A1.** Wikipedia's best warm launch
was 1.07 s against the test app's 0.22 s, and droidsim's best was 1.42 s: the lead is thin on real apps. Measure
what the second is made of (translation on a cold class cache against a warm one, class loading, interpreted app
code before the JIT, resources) on three corpus apps, then pick: translating ahead from the app's baseline profile
(already read: "3677 classes to translate ahead"), a per-APK archive of loaded classes written at first exit, or
startup work moved off the main thread. Budget: every corpus app that launches reaches first frame warm in under
0.6 s on a quiet machine.

**A3. Numbers that stay honest. Sonnet 5.5. 2-3 days.** `scripts/compare.py` (from this session's harness): the
same APK on apksim and, when the Android CLI is installed, on droidsim, interleaved, wall time to first frame and
footprint at 10 s. Not in CI (it needs droidsim's download); run by hand before a release note quotes a comparison.
Read G0 before publishing droidsim's numbers anywhere.

**A4. Memory. Opus 5.5. 1-2 weeks.**
- A footprint gate beside `startup-gate`: the test app's footprint after the 3 s idle trim, failing a pull request
  that raises it by more than 5%. (docs/startup-gate.md has no memory check today.)
- Count the standby. An instance is 142 MB but a ~155-175 MB standby waits beside it, which the comparison above
  leaves out. Measure instance plus standby as users pay for it; try trimming an idle standby harder and a shorter
  idle lifetime when memory is tight. Budget: one app plus its standby under droidsim's 246 MB.
- Native memory towards collection: HotSpot does not count Bitmap pixels and HWUI's memory as ART does (AGENTS.md
  "Free native-backed objects eagerly"). Try a native-bytes counter that asks for a young collection past a
  threshold. Keep only if scrolling an image list uses less at the same frame times.

## Track B: HWUI on the GPU

Today: Robolectric's native runtime is the real HWUI and Skia, built with the CPU pipeline only (`HwRenderer`),
single-threaded raster at ~6-7 ms for a busy full-screen frame, which is what keeps 15-35% of frames off the 120 Hz
grid (open-work.md). Around it apksim has its own Metal code for what the CPU cannot do in time: `AgslTranslator`,
`TrackedRuntimeShader`, `GpuRenderNode`, `GpuBitmaps`. With HWUI drawing on the GPU, Skia compiles runtime shaders,
effect layers and bitmap scaling itself, and those four go. droidsim shows the pipeline works on a Mac (SkiaGL on
ANGLE on Metal, 118 fps on the Shader tab).

**B0. Spike. Fable 5.2. 2 weeks, timeboxed, ends in a written go/no-go.**
- Build `libandroid_runtime`/HWUI for macOS arm64 from the AOSP revision of the android-all jar in `work/lib`
  (Android 16, build 13921718: the JNI tables must match the framework's Java exactly), with a GPU pipeline compiled in,
  beside the CPU one. An AOSP checkout is large and this Mac's disk is 92% full: fetch only the projects the host
  build needs, or build on another machine.
- Compare two ways to the GPU: (a) `SkiaOpenGLPipeline` on ANGLE, the least new code, and ANGLE already ships for
  `gl/`; (b) a small Metal pipeline on Skia's Metal backend, no ANGLE in the path. Measure each on the Shader tab
  and one effect-heavy screen of the owner's app.
- Go only if all hold: frame times at least as good as today on both screens and better on busy full-screen frames;
  idle footprint within +20 MB of today's; first frame no later (GPU context creation and shader compiles are the
  risk: droidsim paid a 1.9 s probe once and 45-180 ms after, and a ~1 s first frame; a pipeline cache on disk and
  a context made by the standby are the answers to try); pictures within the tolerance `diff` uses.
- If no-go, the fallback is the smaller win: keep the CPU pipeline, and move only raster to a second thread.

**B1. Surfaces and presenting. Fable 5.2. 2-3 weeks.** HWUI's GPU pipeline draws into a Surface: a stand-in backed
by IOSurfaces that `simwindow.m` presents without a copy, and that `SharedSurface`, beam's `FrameStream`, `shot` and
`record` read. An observer must not change what it observes: `observer-gate.py` covers it. C3 and F1 use the same
stand-in (a SurfaceView's or a web page's layer), so its interface is designed for all three here.

**B2. Both pipelines, chosen at start. Fable 5.2. 1 week.** GPU where a window or beam shows frames; CPU stays for
`--instrument`, `--snapshot`, the Linux image (Mesa's llvmpipe would be slower than Skia's CPU raster) and wherever
no GPU context can be made. Snapshot baselines are CPU pictures and stay so. `--renderer auto|gpu|cpu`.

**B3. Remove what Skia now does. Opus 5.5. 1-2 weeks.** With `-Dapksim.cpuLayerEffects`-style switches, A/B each of
`TrackedRuntimeShader`, `GpuRenderNode`, `GpuBitmaps` and `AgslTranslator` against HWUI's GPU result on the owner's
app's shader and effect screens (the figures in open-work.md are the bar: 130, 86 and 30 fps), then delete the ones
that no longer win. The CPU pipeline keeps whichever of them test runs and the image still need; say which in
rendering.md.

## Track C: Flutter

Found: `libflutter.so` loads, then the Dart VM aborts at `pipe2` ("native code called unsupported function");
`bionic.c` answers ENOSYS for `epoll_*` and `eventfd`; 46 of the library's imports have no implementation (the EGL
calls, `__system_property_find`, `ANativeWindow_*`); `/system/etc/fonts.xml` is not there for its Skia. droidsim
crashes on the same app (SIGBUS in `JNI_OnLoad`), so this would be something neither tool does today.

**C1. The syscalls. Opus 5.5. 1 week.** `pipe2`, `eventfd` (on a pipe), `epoll_create1/ctl/wait/pwait` on kqueue
including edge-triggered and one-shot modes as the Dart event handler uses them, `__system_property_find` and
`__system_property_read_callback`, thread priority calls that may fail quietly. Each as a `loader-fixture` case
first. `scripts/so-imports.py` on three Flutter APKs lists what else is missing.

**C2. Native EGL and GLES. Fable 5.2. 2 weeks.** `libEGL.so` and `libGLESv2.so` as the loader sees them, bound to
ANGLE (plan.md step 11, which waited for an app that needs it), and `libandroid.so`'s `ANativeWindow_*` over B1's
surface. No `libvulkan.so`, so Flutter's Impeller takes its GLES path. Android's font files under the paths its Skia
reads (`DevicePaths`).

**C3. The Java side. Fable 5.2. 1-2 weeks.** `FlutterActivity` draws into a SurfaceView or a TextureView through
`FlutterJNI`: `Surface` to `ANativeWindow_fromSurface`, the surface's frames composed with the HWUI frame in the
right order, resize and rotation, vsync from Host's clock (nothing but Host's loop moves the clock), touch and
keyboard through the framework's normal path, `shot` and `nodes` (Flutter's accessibility bridge) seeing the result.

**C4. The Dart VM as a guest. Fable 5.2. 1-2 weeks.** Release builds first: `libapp.so` is an AOT snapshot, no
writable-and-executable pages. Its signal handlers beside `Crashes`'s, its threads named so `Crashes` does not take
them for a crash of the app, thread stack sizes. Debug builds run Dart's JIT, which macOS allows only on `MAP_JIT`
pages toggled per thread: a stretch, decided after release builds run.

**C5. Fixture and corpus. Sonnet 5.5. 3 days.** A small Flutter app built in `testapks/` (a list, a text field, an
animation) run in a `ci-smoke.sh` leg; localsend and two more Flutter apps in the corpus's launch run (D5). Done
when localsend's first screen draws, scrolls at 120 Hz and takes input, and the fixture's footprint is within the
budget set in C2's pull request.

C1 can start now. C2 and C3 need B1.

## Track D: apps that fail today

**D1. The runtime's libraries hide the app's. Opus 5.5. 1 week.** Confirmed cause of the Media3 player's crash:
`NoSuchMethodError: com.google.common.base.Joiner.<init>(String, int)` from the app's own (R8-merged) class, because
`guava-33.6.0-jre.jar` in `work/lib` answers for `com.google.common` before the app's DEX does. On a device an app
sees only the framework. Two fixes to weigh: relocate the runtime's third-party packages when `setup.sh` prepares
`work/lib` (complete, and costs nothing at run time, but the AOT cache and Robolectric upgrades must follow), or
resolve app-first for every package the framework does not own. A fixture APK carrying its own differing `Joiner`
fails before the fix. `corpus.py`'s link check resolved this app-first and found nothing, so it must resolve as the
runtime does. List what else of `work/lib` an app could bring its own copy of (Guava, ASM, anything Kotlin).

**D2. Split APKs. Opus 5.5. 1-2 weeks.** `.apks`, `.xapk` and `.apkm` archives on the command line and `adb
install-multiple`: the base plus its ABI, density, language and feature splits seen as one app (resource tables
through the copies of `CppApkAssets`, libraries from the ABI split, DEX from feature splits), `ApkCache` keyed by
the set. adb.md and the site's adb page list it as not supported today.

**D3. Go libraries. Opus 5.5. 1 week, after C1.** WireGuard: `setresuid` and `setresgid` are missing, then no
frame arrives after framework-ready. Add the two, then trace the hang (the Go runtime's own signal use and thread
setup are the suspects, unconfirmed). Lower priority than C.

**D4. Small gaps. Sonnet 5.5. 2 days.** `VMRuntime.setHiddenApiExemptions` (the `gaps` line in the Media3 run); the
`setpriority` failure Flutter logs.

**D6. Code loaded at run time. Opus 5.5. 1 week for the first version, 1-2 weeks for what is left.** Found
2026-12-19, by a fixture rather than an app: a class from `DexClassLoader`, `PathClassLoader`,
`DelegateLastClassLoader` or `InMemoryDexClassLoader` was `ClassNotFoundException`. libcore's loaders ran as they
are, but `dalvik.system.DexFile`'s natives, where ART opens a file and defines a class, were not implemented. Plugin
frameworks, hot-fix libraries, dexmaker's generated classes and SDKs that download their code all end there.
- First version (#964, merged): `DexLoading` implements the natives. A file or buffer is read and checked, and
  a class is translated when its loader first asks and defined in that loader, so class identity, statics and
  parent delegation per loader are the JVM's own. `DelegateLastClassLoader`'s order, Java resources of a loaded
  archive, `DexFile.entries()`, and Android 14's refusal of a writable file. The fixture is a `plugin` module of the
  test app whose APK the test APK carries: 18 device tests, 13 of the first 14 failing before, those 14 passing on
  an API 37 emulator.
- Second version (#982, merged): all five follow-up items below landed (32 tests in `DexLoadingTest` plus `scripts/dex-cache-check.sh` in CI):
  1. **Files added to the app's own loader by reflection** (`Context.getClassLoader()` is a `PathClassLoader` with a patchable `pathList`, `AppClasses` serves added elements and `ReplacedClasses` protects hot-fixed classes and their subclasses on later launches).
  2. **A class cache for loaded files** (first launch translates, second launch translates 0 classes; zero overhead when no code is loaded).
  3. **Native libraries on a loader's library path** (`librarySearchPath`, `findLibrary`, `System.load(path)`, inside-APK `.so` entries).
  4. **System-loader parent isolation** (`ClassLoader.getSystemClassLoader()` no longer exposes app classes).
  5. **DEX containers (format 41)**, Adler-32 checksum & version checks, and `close()` freeing off-heap bytes when unused.
- Left: one corpus app that loads a plugin or a dynamic feature at start (D5), and `SomeClass.class.getClassLoader()` still being the JVM loader (no `pathList`).

**D5. The corpus, run. Sonnet 5.5. 1 week.** `corpus.py` reads APKs without running them. Add a launch run: each
app headless for 15 s, recording first frame or the failure's first line, in `corpus.yml` weekly, with the table in
corpus.md. Add apps for the stacks missing from this plan's findings (three Flutter, one React Native that runs,
one Unity or other native-GLES app once C2 lands).

## Track E: for agents and CI

**E1. Exit statuses and an ANR watchdog. Sonnet 5.5. 3-4 days.** Write down what the launcher already returns
(10 for an uncaught exception, 134 for a native abort) as a table in the docs, and add what is missing: `--timeout
SEC` with a status of its own, and the main thread not answering for N seconds (`--anr-timeout`, default 5, 0 off) dumps every thread and
exits with its own status. Off in `--debug` runs. Must not fire while Host itself holds the main thread (a
`settle`, a snapshot).

**E2. Device profiles as files. Sonnet 5.5. 3 days.** `--device` has presets; add a JSON file form (size, density,
locale, night, font scale, refresh rate, sensors, location) and defaults from a user config file, so a team shares
one. Named `wear` and `auto` presets if the framework features they need are there.

**E3. A service report. Sonnet 5.5. 3-4 days.** `--trace-services` in droidsim reports the system-service calls an
app made. Here: extend `gaps` to list, per system service, the calls made and which a stand-in answered with a
default. It is the list of what to build next for a given app.

**E4. `dumpsys`. Sonnet 5.5. 2-3 days.** `AdbShell` has `dumpsys activity top` and `bluetooth_manager`. Add
`activity activities`, `window windows`, `package PKG`, `alarm`, `jobscheduler`, `notification` from state Host
already keeps, in adb's formats where tools parse them.

## Track F: WebView

**F1. A WebView. Fable 5.2 for the design and the first version, 3-4 weeks; Opus 5.5 after.** There is none today:
apps that are a native shell around a web page (the Home Assistant and Wikipedia apps past their first screens) show
nothing. droidsim bundles Chromium's (231 MB, and it needs ART). For apksim: `android.webkit.WebView` over the
Mac's WKWebView, which costs no download and little memory in this process (it renders out of process).
- First version: `loadUrl`/`loadData`, navigation and `WebViewClient`/`WebChromeClient` callbacks, cookies,
  `evaluateJavascript`, `addJavascriptInterface`, the page's layer composed into the frame through B1's surface,
  touch, scroll and text input, `shot`.
- Known hard parts to design before coding: JavaScript-interface calls that return a value synchronously (WebKit's
  message handlers are asynchronous), the user agent and features sites sniff, headless runs, the network tap and
  `--no-network` applying to page loads, and the Linux image (none at first: say so in the limits).
- Budget: no cost to an app that never makes a WebView; under +40 MB in this process for one page.

## Track G: living beside droidsim

**G0. The licence (checked 2026-12-12; the owner should read the agreement once too).** The Android CLI shows its
terms on first run: the Android Software Development Kit License Agreement
(https://developer.android.com/studio/terms). The pack carries one notice file, SDL2's. Read as: a licence to use
the SDK to develop Android apps; no copying beyond backup, redistribution, modification, derivative works or
reverse engineering; open-source components stay under their own licences. So:
- **Allowed:** apksim starting the user's own installed `android apksim` to run the user's own app, with nothing of
  the vendor's shipped, fetched, changed or wrapped by apksim. That is the user using the SDK for what it is licensed
  for.
- **Not allowed, and not done:** bundling or mirroring any file of the pack (the engine, `libart`, the WebView
  APK), patching it, or building on anything learnt by taking the binaries apart. The adapter (G2) is written
  against the tool's own `help` output only.
- **Rules for G2:** the user installs the Android CLI and accepts its terms themselves; apksim never installs,
  updates or accepts for them, and asks before a run that would start its 277 MB download. Docs say whose tool it
  is, that it is a preview behind an environment variable that may change or go, and that apksim is not affiliated.
- **Open:** whether the agreement limits publishing benchmark results (read before a README or site page quotes
  droidsim's numbers; A3). If droidsim's source is published under an open licence, this section and the ART
  decision are worth a second look.
- AOSP itself (ART, HWUI, Skia, ANGLE) is Apache 2.0 or BSD: building HWUI from source for track B is fine, with
  its notices added to `THIRD-PARTY-NOTICES.md`, which releases ship.

**G1. One state folder, two tools. Sonnet 5.5. 2-3 days.** An installed apksim keeps `app.aot`, `cache/`, `serve`,
`beam` and `tmp` in `~/.apksim`; droidsim's default root is the same folder (`run/`, `cache/webview/`). Nothing
collides today. Move apksim's state to `~/Library/Application Support/apksim` and its caches to
`~/Library/Caches/apksim` (Linux: the XDG folders), moving an existing `~/.apksim` once and leaving `run/` and
`cache/webview/` where they are. The AOT cache is tied to its path, so the move retrains once: say so in the release
note. The launcher stays builtins-only up to the hand-off.

**G2. droidsim as a backup engine. Opus 5.5. 1-2 weeks, after G0's rules are agreed.** `apksim --engine droidsim
APK`: finds the Android CLI, starts the app there, and maps what has an equivalent: `--headless`, `--activity`,
`--device` to its profiles, and the control commands `tap`, `swipe`, `type`, `key`, `back`, `shot`, `nodes`,
`rotate`, `size`, `appearance`, `location`, `sensor`, `logcat`, `quit`. Anything else answers "not supported by the
droidsim engine" in one line. When an app dies at startup with a failure of a kind another engine would not have
(a missing class or method, an unimplemented native import), the exit message suggests the flag; it never switches
by itself (other data, other timings, a download). Not in the first version: `--instrument`, beam, the MCP server,
`apksim os`. Checked by a script that skips when the Android CLI is absent; not in CI.

## Order

Within compatibility work the order is "Compatibility first" above: D1's rest, D6, C with D3, F1, D5's failure
kinds. The steps below are the whole plan's, as first written.

1. **Now, in parallel:** A1 (Fable), D1 (Opus), C1 (Opus), E1 and G1 (Sonnet), A3 (Sonnet).
2. **Next:** A2 (Fable), B0 (Fable), D2 (Opus), A4 (Opus), E2-E4 and D4-D5 (Sonnet).
3. **After B0 says go:** B1, B2 (Fable), then C2-C4 and F1 on B1's surface (Fable), B3 and G2 (Opus), C5 (Sonnet).
4. **Last:** D3, Flutter debug builds, WebView in the Linux image.

Rough total: 5-6 months of sessions if tracks run one after another, about half that with the parallel steps above.
B0 is the one decision point: a no-go leaves C2 and F1 needing a smaller surface of their own, and B3 undone.

## Not planned

- Moving to ART, or building a system server (the decision above, and "ART, looked at again" for when to ask again).
- Chromium's WebView.
- Shipping any part of droidsim.
