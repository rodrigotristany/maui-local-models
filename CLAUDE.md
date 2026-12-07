# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A .NET MAUI (.NET 10) benchmark app that runs a quantized LLM (Qwen2.5 GGUF) **on-device** via llama.cpp, measuring load time, TTFT, tokens/sec and memory. It's an interview prep project; `INTERVIEW_PREP.md` is the author's running notes (setup log, build steps, experiment plan, results tables) — read it for history/rationale, and update its tables only when asked.

Only **Android arm64-v8a** has working native binaries today. iOS/MacCatalyst targets build but have no llama.cpp library wired in (planned: XCFramework via `<NativeReference>`, P/Invoke with `__Internal` if static).

## Commands

SDK is pinned by `global.json` (10.0.100, rollForward latestFeature). Use the official SDK at `/usr/local/share/dotnet/dotnet` (not Homebrew — it loses the `maui` workload).

```bash
dotnet build MauiTechInterview/MauiTechInterview.csproj -f net10.0-android
dotnet build MauiTechInterview/MauiTechInterview.csproj -f net10.0-android -t:Run   # deploy + launch on connected device
unzip -l MauiTechInterview/bin/Debug/net10.0-android/*-Signed.apk | grep lib/arm64-v8a   # verify .so files are packaged
```

There are no unit tests or linters in the repo. The "tests" are on-device benchmarks run by `scripts/bench.sh` (see below).

Push a model to the device by hand (app must be installed first; `run-as` only works on debuggable builds — `bench.sh` does this automatically):

```bash
adb push qwen2.5-0.5b-instruct-q4_k_m.gguf /data/local/tmp/
adb shell run-as com.companyname.mauitechinterview cp /data/local/tmp/qwen2.5-0.5b-instruct-q4_k_m.gguf files/
```

The default model path in `BenchViewModel` is `FileSystem.AppDataDirectory/qwen2.5-0.5b-instruct-q4_k_m.gguf`.

## Automated benchmarks (`scripts/bench.sh`)

```bash
scripts/bench.sh --platform android                      # all experiments: e0,e1,e2,e3,e5
scripts/bench.sh --platform android --experiments e0     # one experiment (quick check)
scripts/bench.sh --platform android --skip-build         # reuse the installed app
scripts/bench.sh --report-only reports/<run-dir>         # regenerate report.md, no device needed
```

The script builds and installs a **Debug** build (`run-as` needs a debuggable app). It copies the models from `../models` (override with `--models-dir`) only if they're missing or a different size on the phone. Then it runs each experiment in a fresh app launch and writes `reports/<date>-android/report.md`, alongside the raw `results-*.jsonl`, `battery.jsonl` and `logcat-*.txt` files. The experiments are those in `INTERVIEW_PREP.md` section 8: E0 baseline, E1 threads, E2 prompt length, E3 0.5B vs 1.5B, and E5 thermal. Prompts are in `scripts/prompts/{short,medium,long}.txt`. `--platform ios` exits with code 2 because iOS has no llama.cpp build yet. The script targets macOS's bash 3.2, so it avoids associative arrays and `mapfile`.

**Script ↔ app contract.** These files live in `FileSystem.AppDataDirectory`, which is `files/` on Android. See `BenchRunner.cs`.
- `bench_config.json`: `{runs: [BenchRun…]}`, pushed by the script. On startup, `MainPage.OnAppearing` → `BenchViewModel.AutoRunIfConfiguredAsync` reads the file and **deletes it right away**, so later launches don't re-run it.
- `bench_results.jsonl`: one camelCase `BenchResult` per run, appended after every run so a crash still leaves partial results.
- `bench_done`: written last; it contains `ok N/M` or an error.

Without a config the app behaves as a normal manual benchmark. The manual button and auto-run share `BenchRunner.Run`. JSON goes through the `BenchJson` source-generated context, so new result fields must be properties on `BenchResult`. The report's jq program in `bench.sh` reads those fields by their camelCase names. PSS (`Android.OS.Debug.Pss`) and battery temperature are Android-only (`#if ANDROID`), and `null` on other platforms.

## Architecture

```
MainPage.xaml ──compiled bindings──▶ BenchViewModel (CommunityToolkit.Mvvm)
                                          │ Task.Run (off UI thread), MainThread.BeginInvokeOnMainThread per token
                                          ▼
                                    LlamaEngine (Load / Generate iterator / Dispose)
                                          │ [LibraryImport] in Native.cs
                         ┌────────────────┴────────────────┐
                         ▼                                 ▼
               libllama_shim.so (native/llama_shim.c)   libllama.so → libggml*.so
```

Key points that span files:

- **No LLamaSharp.** The MAUI project calls the llama.cpp C API directly via its own P/Invoke layer (`Native.cs`). The `.so` files in `Platforms/Android/libs/arm64-v8a/` are built from llama.cpp pinned at commit **`845648f8a`**; `Native.cs` signatures must match the `llama.h` header *at that commit*.
- **Opaque batch API.** At the pinned commit `llama_decode`/`llama_batch` are deprecated; the code uses `llama_batch_ext_*` + `llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch)`. Don't "fix" this back to the old API.
- **C shim for by-value structs.** Anything taking `llama_model_params` / `llama_context_params` / sampler chain setup goes through `native/llama_shim.c` so C# only passes primitives. Adding a new parameter (e.g. GPU layers, batch size) means editing the shim, recompiling `libllama_shim.so`, and updating `Native.cs`.
- **Marshalling conventions in `Native.cs`:** handles are `IntPtr`; C `bool` needs `[MarshalAs(UnmanagedType.U1)]`; buffers are `byte*`/`int*` pinned with `fixed`; strings use `StringMarshalling.Utf8`. Library names are `"llama"` and `"llama_shim"`.
- **Iterator + unsafe:** `Generate` is a `yield` iterator, so all pointer code lives in helper methods (`Tokenize`, `Decode`, `TokenToBytes`). Token bytes go through a stateful `Encoding.UTF8.GetDecoder()` because a token can be half a UTF-8 character.
- **Prompt format:** `BenchViewModel` wraps the prompt in Qwen ChatML tags (`<|im_start|>…`); tokenization uses `parseSpecial: true` so those become special tokens.
- **MVVM:** CommunityToolkit.Mvvm 8.4 with **partial properties** (`[ObservableProperty] public partial string X { get; set; }`). Partial properties can't have initializers — set defaults in the constructor. `[RelayCommand] RunAsync` generates `RunCommand`.
- **Packaging:** the csproj has an Android-only `<AndroidNativeLibrary Include="Platforms/Android/libs/arm64-v8a/*.so" Abi="arm64-v8a" />`, so any `.so` dropped in that folder ships. `AllowUnsafeBlocks` is required for `[LibraryImport]` and the pointer code.
- **iOS scene lifecycle:** Xcode 27 requires `UIApplicationSceneManifest` in `Info.plist` plus a `SceneDelegate : MauiUISceneDelegate` (present for iOS and MacCatalyst; the MacCatalyst one is excluded from compilation in the csproj).

## Rebuilding native libraries (Android)

From a llama.cpp checkout at `845648f8a`, with `$ANDROID_NDK` set:

```bash
cmake -B build-android -DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK/build/cmake/android.toolchain.cmake \
  -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-28 -DBUILD_SHARED_LIBS=ON \
  -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DLLAMA_CURL=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_SERVER=OFF \
  -DCMAKE_C_FLAGS="-march=armv8.2-a+dotprod" -DCMAKE_CXX_FLAGS="-march=armv8.2-a+dotprod"
cmake --build build-android -j8 --target llama   # library only; other targets need disabled common/tools
```

```bash
aarch64-linux-android28-clang -shared -fPIC -Iinclude -Iggml/include llama_shim.c -Lbuild-android/bin -lllama -o libllama_shim.so
llvm-readelf -d libllama_shim.so | grep NEEDED   # must be libllama.so (unversioned), libdl.so, libc.so
```

Copy `libllama.so`, `libggml.so`, `libggml-base.so`, `libggml-cpu.so`, `libllama_shim.so` into `MauiTechInterview/Platforms/Android/libs/arm64-v8a/`. A versioned soname (e.g. `libllama.so.0`) or missing dependency only fails at runtime on the phone.
