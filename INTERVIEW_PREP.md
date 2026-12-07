# Interview Prep: Arionkoder, Senior Mobile Engineer (.NET MAUI + On-Device AI)

> Living document. Updated as we progress.
> Interview: ~Wed Dec 9, 2026 · Last update: Sun Dec 6 (afternoon): **LLM running on Android via P/Invoke ✅**

---

## 1. The role in one line
Build MAUI apps (and PWAs) that run LLMs **on the device**, and **measure before you demo**: TTFT, tokens/s, memory, battery/thermal, accuracy against a test set, with regression thresholds in CI. Client-facing: explain trade-offs, size effort honestly, say "no" when a device can't support the task.

### My strengths for this role
- 10 years in production, mobile since 2016 (Xamarin → MAUI)
- **Migrated two commercial apps from Xamarin to .NET MAUI while still releasing them**
- Native Android integration, CI/CD for mobile and backend, offline-first, testing
- Daily AI-assisted development (Claude Code, agentic workflows, specification-driven development)

### My gaps, and how I address them
| Gap | Plan |
|---|---|
| No on-device LLM in production | Hands-on benchmark (console → Android → iOS) with real numbers |
| Modern profiling tools | Learn the toolset (section 5), try one tool before the interview |
| Swift/Kotlin depth | Explain Native Library Interop (thin wrappers) |
| PWA / WebGPU | Nice-to-have only: know the concepts |

**Honesty framing:**
> "I haven't shipped on-device LLMs in production. The integration side is familiar to me: native interop, memory limits, threading on mobile. And I benchmarked it myself this week: here are the numbers…"

---

## 2. Study plan & status
| Day | Focus | Status |
|---|---|---|
| Fri (Day 0) | Plan, calibration questions, environment | ✅ Done |
| Sat (Day 1) | MAUI core: XAML, MVVM, bindings, DI, lifecycle | 🟡 Setup done, theory pending |
| Sun (Day 2) | Handlers, platform code, native interop, **Android + llama.cpp hands-on** | ✅ App runs on the phone · 🟡 experiments pending (section 8) |
| Mon (Day 3) | Performance, async/threading, offline-first, CI/CD and signing. Mock round 1 | ⏳ |
| Tue (Day 4) | On-device LLMs: runtimes, quantization, metrics, hybrid | ⏳ |
| Wed AM (Day 5) | Full mock interview + light review | ⏳ |

---

## 3. Environment setup log (each fix is also an interview story)
| # | Problem | Fix | Interview angle |
|---|---|---|---|
| 1 | `dotnet workload list` empty; `dotnet` came from **Homebrew** | Uninstalled the Homebrew formula, installed the official .NET 10 SDK (`/usr/local/share/dotnet`), ran `sudo dotnet workload install maui` → **maui 10.0.110**, band 10.0.400 | Workloads are per SDK feature band; Homebrew upgrades can wipe them |
| 2 | Rider used a different `dotnet` | Pointed Rider's .NET CLI path to `/usr/local/share/dotnet/dotnet` | Know which toolchain your IDE and CI use |
| 3 | `.NET for iOS 27.2 requires Xcode 27.2` (had 26.6) | Updated Xcode to 27.2 | **Pin Xcode + workload versions together in CI** (`DEVELOPER_DIR` / `xcode-select -s`) |
| 4 | `MT7199`: no `UIApplicationSceneManifest` | Added the scene manifest to `Info.plist` (wrapped in the `UIApplicationSceneManifest` dict!) + `SceneDelegate : MauiUISceneDelegate` | Xcode 27 requires the UIKit **scene lifecycle**; AppDelegate callbacks move to scene ones (`SceneDidEnterBackground`…) → e.g. pause inference when backgrounded |
| 5 | Deprecated `~/Library/Preferences/Xamarin/Settings.plist` warning | Rename to `.bak`; rely on `xcode-select` | Same as #3: explicit toolchain config |
| 6 | `No valid iOS code signing keys` | Apple ID in Xcode → Apple Development cert → profile via a throwaway Xcode project → Developer Mode + Trust on iPhone. (Simulator needs no signing) | CI signing: `.p12` + profile as secrets, temporary keychain, delete after build |

**Current state:** ✅ LLM benchmark app on a physical Android phone · ✅ Xcode 27.2 + scene fix · 🟡 iOS device signing · ⏳ console benchmark numbers

---

## 4. Concept notes

### XAML + MVVM
- **Compiled bindings** (`x:DataType`): faster, and errors show up at build time
- **CommunityToolkit.Mvvm**: `[ObservableProperty]`, `[RelayCommand]` source generators
```csharp
public partial class NotesViewModel : ObservableObject
{
    [ObservableProperty] public partial string Title { get; set; }
    [RelayCommand] async Task SummarizeAsync() { /* off the UI thread */ }
}
```

### Handlers (vs Xamarin renderers)
- Handler = thin bridge between a cross-platform control (`IView`) and `PlatformView`; **Mapper** maps property → action
- Small tweak → `Mapper.AppendToMapping` (no subclass)
- Full handler → `CreatePlatformView`, `ConnectHandler` (subscribe), `DisconnectHandler` (unsubscribe, avoids leaks), registered in `MauiProgram`
- Platform code: **partial classes** in `Platforms/*` rather than lots of `#if`
- Migration: old renderers can be registered temporarily through the compatibility layer
```csharp
EntryHandler.Mapper.AppendToMapping("NoUnderline", (h, v) =>
{
#if ANDROID
    h.PlatformView.BackgroundTintList =
        Android.Content.Res.ColorStateList.ValueOf(Android.Graphics.Color.Transparent);
#endif
});
```

### Native interop: three tools
| Need | Tool |
|---|---|
| C/C++ library (llama.cpp) | **P/Invoke** (`[LibraryImport]`). iOS static → `"__Internal"` |
| Full Java/Kotlin or ObjC/Swift SDK | **Binding library** |
| Large/Kotlin-heavy SDK | **Native Library Interop** (slim bindings): thin Kotlin/Swift wrapper, bind only that |

**Android `.aar` in MAUI:**
```bash
dotnet new android-bindinglib -n Vendor.Sdk.Android
```
```xml
<AndroidLibrary Include="libs/vendor-sdk.aar" />
<AndroidMavenLibrary Include="com.squareup.okhttp3:okhttp" Version="4.12.0" />
<!-- App: conditional ProjectReference for -android only -->
```
Risks: Kotlin features (suspend, default params), transitive dependencies, `Metadata.xml` fixes.

### On-device LLM sizing
- Q4 ≈ **0.6 GB per billion parameters** + KV cache (grows with context)
- 4 GB device ≈ 1.5–2 GB usable → **~1B comfortable, 3B risky, 7B impossible**
- "Swap to storage?" llama.cpp memory-maps the weights, but if the model doesn't fit in RAM you get thrashing and the low-memory killer. **Plan to fit in RAM with margin.**
- Quantization (Qwen2.5 0.5B): fp16 1.27 GB · q8 676 MB · **q4_k_m 491 MB** · q2 415 MB. Small models gain less from quantization; lower bits cost accuracy → measure on your own test set.

---

## 5. Profiling toolset
| Platform | Tool | Use it for |
|---|---|---|
| Android | Android Studio Profiler (attach to a debuggable process) | CPU, memory, energy |
| iOS | Xcode Instruments: Time Profiler, Allocations, Leaks | CPU, leaks |
| .NET | `dotnet-trace`, `dotnet-gcdump`, `dotnet-counters` via `dotnet-dsrouter` | Managed CPU and GC on device |

(`~/.dotnet/tools` is already on my PATH for global tools.)

---

## 6. Polished answers (structure: **reframe → options → measure → connect to experience**)

**Q: Migrate 15 Xamarin renderers?**
> Sort them first: some aren't needed (MAUI built-ins), most are small tweaks (`AppendToMapping`), only the complex ones become full handlers with Connect/Disconnect. Partial classes per platform. Compatibility renderers temporarily, so the migration doesn't block releases. That's how I kept both products shipping during our migration.

**Q: Integrate a native Android SDK (.aar)?**
> Small, Java-friendly API → binding library with `AndroidLibrary` + Maven dependencies, referenced conditionally. Kotlin-heavy → Native Library Interop: a thin Kotlin wrapper with simple types, so the binding surface stays small and SDK updates don't break us.

**Q: LLM summarizing field notes offline on a 4 GB tablet?**
> First the problem: free text or structured extraction (maybe deterministic code or a tiny model is enough)? Note length (context → memory)? Truly offline, or sync later (hybrid)? Privacy? Exact device fleet? Then target a quantized model of about 1B parameters, and before any demo, benchmark on the real device: TTFT, tok/s, peak memory, battery/thermal over 10 minutes, accuracy on about 50 client-approved notes. If it can't hit the bar, I say so with data and propose a hybrid or better hardware.

---

## 7. Hands-on benchmark

### Models (`~/models/`)
```bash
curl -L -o qwen2.5-0.5b-instruct-q4_k_m.gguf \
  https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf
curl -L -o qwen2.5-1.5b-instruct-q4_k_m.gguf \
  https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf
```

### Stage A: console on Mac (LLamaSharp + LLamaSharp.Backend.Cpu), `dotnet run -c Release`
| Model | Run | Load | TTFT | tok/s | Memory |
|---|---|---|---|---|---|
| 0.5B q4_k_m | CPU cold | | | | |
| 0.5B q4_k_m | CPU warm | | | | |
| 0.5B q4_k_m | GPU (Metal, `GpuLayerCount=99`) | | | | |
| 1.5B q4_k_m | CPU warm | | | | |

### Packages: what each one is for
| Package | What it is | Console (Mac) | MAUI Android/iOS |
|---|---|---|---|
| `LLamaSharp` | Managed C# wrapper: P/Invoke declarations + high-level API (`ModelParams`, executors) | ✅ | Optional (needs a native lib from the exact matching llama.cpp version) |
| `LLamaSharp.Backend.Cpu` | Prebuilt native `libllama` for **desktop** (Win/Linux/macOS) | ✅ | ❌ No mobile binaries → I build llama.cpp myself |

**Decision:** console keeps both. On mobile: **my own minimal P/Invoke** over the llama.cpp C API, with no LLamaSharp packages in the MAUI project. Full control of the llama.cpp version and no version coupling.

### Stage B: Android physical device ✅ DONE (Sun Dec 6)

**Architecture**
```
MainPage.xaml ──binding──▶ BenchViewModel (MVVM Toolkit, Task.Run, MainThread)
                                │
                                ▼
                         LlamaEngine.cs  (tokenize → prefill → sample loop, UTF-8 decoder)
                                │ P/Invoke ([LibraryImport])
                 ┌──────────────┴──────────────┐
                 ▼                              ▼
       libllama_shim.so (my C shim)      libllama.so ──▶ libggml*.so
       hides structs passed by value     opaque pointers + simple types
```

**The 13 steps**
| # | Step | Key command / detail |
|---|---|---|
| 1 | Check tools | Installed **NDK (Side by side)** + CMake from Rider's SDK manager; `adb devices` shows the phone |
| 2 | Check CPU features | `adb shell cat /proc/cpuinfo \| grep -m1 Features` → look for `asimddp` (dotprod) - It is a hardware instruction set feature introduced in the ARMv8.2-A processor architecture that significantly speeds up specific mathematical calculations.|
| 3 | Clone + **pin** llama.cpp | `git clone https://github.com/ggml-org/llama.cpp` → commit **`845648f8a`** |
| 4 | Cross-compile for `arm64-v8a` | `cmake -B build-android -DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK/build/cmake/android.toolchain.cmake -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-28 -DBUILD_SHARED_LIBS=ON -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DLLAMA_CURL=OFF -DLLAMA_BUILD_{TESTS,EXAMPLES,TOOLS,SERVER}=OFF -DCMAKE_{C,CXX}_FLAGS="-march=armv8.2-a+dotprod"` then **`cmake --build build-android -j8 --target llama`** Link https://github.com/ggml-org/llama.cpp/blob/master/docs/android.md#cross-compile-cli-using-android-ndk |
| 5 | Find the libraries | `libllama.so`, `libggml.so`, `libggml-base.so`, `libggml-cpu.so` |
| 6 | Package them in MAUI | Copy to `Platforms/Android/libs/arm64-v8a/` + `<AndroidNativeLibrary Include="Platforms/Android/libs/arm64-v8a/*.so" Abi="arm64-v8a" />` (Android-only `ItemGroup`) |
| 7 | Verify the APK | `unzip -l bin/Debug/net10.0-android/*-Signed.apk \| grep lib/arm64-v8a` |
| 8 | **C shim** (`native/llama_shim.c` → `libllama_shim.so`) | **What:** a ~20-line C file with 3 functions (`shim_load_model`, `shim_new_context`, `shim_new_sampler`) that build llama.cpp's parameter structs on the C side and return plain pointers.<br>**Why:** loading a model and creating a context take **big structs by value** (`llama_context_params` has 40+ fields, some experimental). Copying that exact memory layout into C# is fragile: one wrong field or padding and you get silent corruption or crashes, and the layout changes between llama.cpp versions. The shim lets C# pass only simple values (string, int, float).<br>**How:** compiled with the NDK's clang for Android API 28: `aarch64-linux-android28-clang -shared -fPIC -Iinclude -Iggml/include llama_shim.c -Lbuild-android/bin -lllama -o libllama_shim.so`, straight into `Platforms/Android/libs/arm64-v8a/` (the `*.so` wildcard packages it).<br>**Check:** `llvm-readelf -d libllama_shim.so \| grep NEEDED` → `libllama.so`, `libdl.so`, `libc.so`. The Android loader opens dependencies by these exact names, so a missing library or a versioned name (`libllama.so.0`) would only fail at runtime on the phone. |
| 9 | Project setup (`.csproj`) | **What / why, per setting:**<br>• `CommunityToolkit.Mvvm` 8.4.2: source generators for `[ObservableProperty]` and `[RelayCommand]`, so no hand-written `INotifyPropertyChanged`/`ICommand` boilerplate.<br>• `<AllowUnsafeBlocks>true</AllowUnsafeBlocks>`: `[LibraryImport]` generates `unsafe` marshalling code, and my own code uses pointers (`byte*`, `int*`) to pass buffers to C.<br>• `<LangVersion>preview</LangVersion>`: MVVM Toolkit 8.4 only generates code for **partial properties** with the preview language version; without it you get "partial property must have an implementation part". |
| 10 | `Llm/Native.cs`: the P/Invoke layer | **What:** one `static partial class` with a C# declaration for every native function I call: 3 from the shim, the rest straight from `libllama.so` (backend init, free, vocab, memory clear, tokenize, token→text, end-of-generation check, batch, process, sampler).<br>**Why `[LibraryImport]` and not `[DllImport]`:** the marshalling code is **generated at compile time** (no runtime IL stubs), so it's faster and trimming/AOT-friendly, which matters on iOS where there's no JIT.<br>**Marshalling rules I applied:**<br>• Library name `"llama"` → .NET resolves `libllama.so` on Android.<br>• Native handles (`llama_model*`, `llama_context*`, batch, sampler) → `IntPtr`: C# never looks inside them.<br>• C `bool` is 1 byte → `[MarshalAs(UnmanagedType.U1)]`, otherwise .NET assumes a 4-byte Win32 BOOL.<br>• `const char*` path → `StringMarshalling.Utf8`.<br>• Buffers (`char*`, `llama_token*`) → `byte*` / `int*`, pinned with `fixed` so the GC can't move them during the call.<br>• Enum `LLAMA_PROCESS_TYPE_DECODE` → `int` constant `1`. |
| 11 | `Llm/LlamaEngine.cs`: the generation loop | **What:** a small C# class that turns the raw C API into `Load()` + `IEnumerable<string> Generate(prompt)` + `Dispose()`.<br>**The flow:**<br>1. **Load:** `llama_backend_init` (once) → model (`n_gpu_layers = 0`, CPU only) → context (`n_ctx = 2048`, threads) → vocab → reusable batch.<br>2. **Reset:** `llama_memory_clear` empties the KV cache so each run starts fresh.<br>3. **Tokenize:** text → UTF-8 bytes → token ids (`parse_special = true`, so the chat tags `<\|im_start\|>` become real tokens).<br>4. **Prefill:** the whole prompt goes in **one batch** with positions 0..n-1, asking for logits **only on the last token**. One `llama_process` call. This is the work TTFT measures.<br>5. **Loop:** `llama_sampler_sample` picks the next token (top-k 40 → top-p 0.9 → temperature 0.7 → random draw) → stop if `llama_vocab_is_eog` → token to bytes → **UTF-8 `Decoder`**, because a token can be half of a character (`ñ`, `á`, emoji) → `yield return` text → feed that single token back with the next position (`Decode([token], pos++)`). This is the work tok/s measures.<br>6. **Cleanup:** `finally` frees the sampler; `Dispose` frees batch → context → model (reverse order of creation).<br>**C# detail:** iterators can't contain pointer code across `yield`, so all `unsafe`/`fixed` work lives in helper methods (`Tokenize`, `Decode`, `TokenToBytes`). |
| 12 | `BenchViewModel` + `MainPage`: UI and metrics | **What:** an MVVM page with model path, prompt, a Run button, metrics and the streamed output.<br>**Threading:** the whole load + generation runs inside `Task.Run`, because native inference blocks for seconds and would freeze the UI. Each new piece of text is sent to the UI with `MainThread.BeginInvokeOnMainThread`, because UI controls may only be touched from the main thread. In production I'd batch updates (e.g. every 50–100 ms) instead of per token.<br>**Metrics (`Stopwatch`):** **Load** = model + context creation · **TTFT** = start of generation → first text piece (≈ prefill) · **tok/s** = (pieces − 1) / time after the first piece · **Memory** = working-set difference (approximate; `dumpsys meminfo` PSS is more reliable).<br>**MVVM details:** compiled bindings (`x:DataType`), partial properties with defaults set in the constructor (partial properties can't have initializers), `[RelayCommand]` generates `RunCommand`. |
| 13 | Model onto the phone | **What:** copy the 491 MB `.gguf` into the app's private folder, which is what `FileSystem.AppDataDirectory` points to (`/data/user/0/<APP_ID>/files`).<br>**How:** install the app once from Rider (the folder only exists after install), then:<br>`adb push model.gguf /data/local/tmp/` (a temp folder that adb can write to)<br>`adb shell run-as <APP_ID> cp /data/local/tmp/model.gguf files/` (`run-as` runs the command *as the app*, so it can write into the app's private storage; it only works for debuggable builds)<br>**Why not bundle the model in the APK:** slow deploys, double storage (llama.cpp needs a real file path to mmap, so an asset must be copied out first), and store size limits. **Production:** download on first launch (see the paragraph below). |

**Problems hit and how I solved them (interview stories)**
| Problem | Cause | Fix | Lesson |
|---|---|---|---|
| No NDK | Never installed | Rider SDK manager → NDK (Side by side) | Side-by-side NDKs → pin the NDK version in CI too |
| Build failed: `arg.h` / `build-info.h` not found | New `llama-app` target needs the `common`/tools I disabled | Build only the library: `--target llama` | Build only what you ship |
| `llama_decode` / `llama_batch` **deprecated** at my commit | Fast-moving C API | New opaque API: `llama_batch_ext_*` + `llama_process(DECODE)` | Read the header at *your* pinned commit; opaque pointers are easy to P/Invoke |
| Large structs passed by value (`llama_context_params`, 40+ fields) | Mirroring the layout in C# is fragile and version-dependent | ~20-line **C shim** exposing simple parameters | Native Library Interop idea, applied to C |
| "Only auto-properties … can have an initializer" | Partial properties can't have `= value` | Defaults in the constructor | |
| "Partial property must have an implementation part" | MVVM Toolkit 8.4 needs `LangVersion preview` for partial properties | `<LangVersion>preview</LangVersion>` | Source generators depend on the compiler/language version |
| Pointers inside an iterator | C# doesn't allow `unsafe` code across `yield` | Unsafe work moved to helper methods (`Tokenize`, `Decode`, `TokenToBytes`) | |
| Tokens can split UTF-8 characters | One token ≠ one character | `Encoding.UTF8.GetDecoder()` keeps partial bytes | Matters for accents/emoji (Spanish!) |

**Why `adb push` and not bundling the model** (production answer): bundling makes every deploy slow; APK assets aren't plain files (llama.cpp needs a real path to mmap), so you'd copy them and double the storage; and store size limits apply. Production approach: **download on first launch** with a free-space check, resumable Wi-Fi download, SHA-256 checksum, versioned models (update without a store release), and graceful degradation until the model is ready.

**Interview line:**
> "I built a MAUI app that runs a quantized Qwen 0.5B on a physical Android phone. I cross-compiled llama.cpp for arm64-v8a with the NDK, pinned to one commit, and called its C API directly with `[LibraryImport]`. Where the API passed large structs by value I added a tiny C shim, and I used the new opaque batch API. Generation runs off the UI thread and streams to the UI, and I measured load, TTFT, tokens per second and memory on the device."

### Stage C: iOS (optional)
llama.cpp XCFramework → `<NativeReference Include="llama.xcframework" Kind="Framework" />` → P/Invoke (`__Internal` if static).

### Talking point (fill in with the results from section 8)
> "I built a small MAUI benchmark harness. The 1.5B model was __× slower and used __ MB more than the 0.5B; on the phone, TTFT was __ ms vs __ ms on the Mac. I streamed tokens on a background thread and marshalled UI updates to the main thread, and in production I'd batch them."

---

## 8. Experiments to run on the phone

**Rules for clean numbers:** run each configuration **3 times** and record the median · first run = cold (note it separately) · same prompt unless the experiment changes it · phone on battery, screen on, nothing else open · let the phone cool down between experiments.

### Useful commands
```bash
ADB=~/Library/Android/sdk/platform-tools/adb
APP_ID=com.companyname.mauitechinterview        # your <ApplicationId>

$ADB shell getprop ro.product.model              # phone model
$ADB shell getprop ro.soc.model                  # chip (may be empty on some phones)
$ADB shell cat /proc/meminfo | head -3           # total / free RAM
$ADB shell dumpsys meminfo $APP_ID | grep TOTAL  # real memory of the app (PSS), more reliable than WorkingSet
$ADB shell dumpsys battery | grep -E "level|temperature"   # temperature is in tenths of °C (e.g. 312 = 31.2 °C)
```

### E0: Baseline (must, 10 min)
Device: model moto g200 5G · chip SM8350 · RAM ______

| Run | Load (ms) | TTFT (ms) | tok/s | Memory (MB) | PSS TOTAL (MB) |
|---|---|---|---|---|---|
| 1 (cold) | | | | | |
| 2 | | | | | |
| 3 | | | | | |

### E1: Threads (must, 15 min)
Change `nThreads` in `BenchViewModel` (`engine.Load(..., nThreads: X)`).

| Threads | TTFT (ms) | tok/s | Notes |
|---|---|---|---|
| 2 | | | |
| 4 | | | |
| 6 | | | |
| 8 | | | |

**Expect:** more isn't always faster. Phones mix fast and slow cores, and generation is limited by memory bandwidth. **Say:** "The best thread count is device-specific, so I'd make it configurable and pick it from a benchmark on the target devices."

### E2: Prompt length → TTFT (must, 15 min)
| Prompt | Approx. words | TTFT (ms) | tok/s |
|---|---|---|---|
| Short (default) | ~25 | | |
| Medium (1 paragraph) | ~150 | | |
| Long (3–4 paragraphs) | ~500 | | |

**Expect:** TTFT grows with prompt length (prefill), while tok/s stays about the same. **Say:** "For long field notes TTFT dominates the user experience, so I'd consider chunking, a shorter system prompt, or showing progress."

### E3: Model size, 0.5B vs 1.5B (must, 20 min)
```bash
$ADB push ~/models/qwen2.5-1.5b-instruct-q4_k_m.gguf /data/local/tmp/
$ADB shell run-as $APP_ID cp /data/local/tmp/qwen2.5-1.5b-instruct-q4_k_m.gguf files/
```
Then change the file name in the **ModelPath** field of the app (no rebuild needed).

| Model | File size | Load (ms) | TTFT (ms) | tok/s | PSS (MB) | Summary quality (1–5) |
|---|---|---|---|---|---|---|
| 0.5B q4_k_m | 491 MB | | | | | |
| 1.5B q4_k_m | ~1 GB | | | | | |

**Say:** "The 1.5B was __× slower and used __ MB more, but the summaries were noticeably better/worse. That's the trade-off I'd show the client with numbers."

### E4: Mini accuracy test set (should, 20 min)
Write **5 short field notes** with the summary you'd expect for each. Run each one on both models and mark ✅/❌.

| # | Note (short) | Expected key facts | 0.5B | 1.5B |
|---|---|---|---|---|
| 1 | | | | |
| 2 | | | | |
| 3 | | | | |
| 4 | | | | |
| 5 | | | | |

**Say:** "Even a 5-note test set changed my opinion of the model. In a real project it would be about 50 client-approved notes, run in CI with a regression threshold."

### E5: Sustained load / thermal (should, 15 min)
Run the 1.5B model (or the 0.5B) **10 times in a row**. Record tok/s per run and the battery temperature before and after.

| Run | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
|---|---|---|---|---|---|---|---|---|---|---|
| tok/s | | | | | | | | | | |

Temperature: before ____ °C → after ____ °C · Battery: before ___% → after ___%

**Expect:** tok/s drops as the phone heats up (thermal throttling). **Say:** "A single benchmark run hides throttling. I measure sustained performance, because that's what a technician using it all day experiences."

### E6: Quantization, q4_k_m vs q8_0 (nice-to-have)
Download `qwen2.5-0.5b-instruct-q8_0.gguf` (676 MB) from the same Hugging Face repo and compare it to q4_k_m: size, tok/s, PSS, quality on E4's notes.

### E7: Mac vs phone (nice-to-have)
Run the Stage A console on the Mac with the same prompt and compare tok/s. **Say:** "The Mac was __× faster. That's why you never decide feasibility from a laptop demo."

### Results summary (fill in last, then use it in the interview)
> On a ______ (__ GB RAM), Qwen2.5 0.5B Q4 loads in __ ms, first token in __ ms, __ tok/s, using __ MB. The 1.5B gives __ tok/s and __ MB, with better/worse quality on my 5-note test. Best thread count was __. After 10 runs, speed dropped __% from heat.

---

## 9. Story bank (STAR, to fill in)
- [ ] Xamarin → MAUI migration while still releasing (Loyalti)
- [ ] Native Android integration in Xamarin (Darwoft)
- [ ] CI/CD for mobile + signing
- [ ] Offline-first / sync conflict
- [ ] A time I challenged the framing of a problem / said "no"
- [ ] Explaining a technical trade-off to a non-technical stakeholder
- [ ] This week's toolchain fixes (Xcode/workload pinning, scene lifecycle)

---

## 10. Next steps
- [x] Day 2: llama.cpp on Android (13 steps, section 7)
- [ ] Experiments E0–E5 (section 8)
- [ ] Run the console benchmark → fill in the Stage A table (for E7)
- [ ] iOS: simulator run (scene fix check), then device signing (optional)
- [ ] Day 1 theory: DI, Shell navigation, lifecycle, then 5 rapid questions + mini mock
- [ ] Day 3: performance, offline-first, CI/CD + mock round 1
