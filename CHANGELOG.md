## 1.5.0

* **Strict One-Type-Per-File Native Architecture Refactor (All 5 Native Platforms)**:
  * Refactored all handwritten native source files across **Android** (Kotlin), **iOS** (Swift), **macOS** (Swift), **Windows** (C++), and **Linux** (C++) into clean `config/`, `model/`, `storage/`, `download/`, `plugin/`, and `util/` subdirectories so every native source file defines at most one type (141 source files, 0 violations) while keeping 100% public Dart API, Pigeon protocol, and error-code compatibility.
  * Updated `windows/CMakeLists.txt` and `linux/CMakeLists.txt` to register all split source files cleanly, and verified recursive `**/*.swift` matching in both `ios/` and `macos/` `.podspec` files.
* **Cross-Subdirectory Index Flush Race Fixes (All 5 Native Platforms)**:
  * **Android, iOS & macOS**: Fixed `flushIndexNow` guard condition (`targetSubdir != currentSubdir || !indexLoaded`) so delayed debounced flushes from a previous subdirectory can no longer overwrite the old subdirectory's index file with the newly switched subdirectory's entries.
  * **Windows & Linux**: Made `FlushIndexSnapshot` / `FlushIndexSnapshotImpl` acquire `config_mutex` then `index_mutex` in the same lock order as config updates, atomically validating `override_subdir` and capturing the entry snapshot before writing to disk.
* **iOS & macOS (`ChunkedDownloadEngine`) Shutdown & Continuation Safety**:
  * Added an `isShutDown` lifecycle guard and dedicated `PendingAfterStopItem` callbacks so `shutdown()` cancels and resumes all queued `pendingAfterStop` continuations with a cancellation error (preventing Swift `CheckedContinuation` leaks and indefinite hangs), rejects new `executeDownload` calls after shutdown, and prevents `ensureSessionReady` from recreating a leaked `URLSession` after teardown.
* **Windows & Linux Concurrency & Checkpoint Safety**:
  * **Windows & Linux**: Moved cache file deletion (`fs::remove` / `std::remove`) inside the index mutex critical section in `PutRecord`, `RemoveFile`/`RemoveEntry`, `RemoveByTag`/`RemoveEntriesByTag`, and `ClearAll`/`ClearAllEntries` to eliminate ABA races where a concurrent write to the same deterministic cache path could be deleted.
  * **Windows**: Fixed `ChunkedDownloadEngine::IsKeyActive` to also match `SafeFileStem(key)` so active downloads with non-alphanumeric `customKey` values never have their `.partial` / `.partial.meta.*.tmp` files deleted by cleanup routines.
  * **Windows & Linux**: Guarded asynchronous `cancelDownload` residual partial-file cleanup callbacks with active-key checks (including `SafeFileStem` matching) before deleting checkpoints, preventing races against newly restarted downloads for the same key.
* **Web (`304 Not Modified` Cache-Control TTL)**:
  * Fixed `_handle304Revalidated` to honor `Cache-Control: max-age` response headers when `request.ttlSeconds == null` and `respectHttpCacheHeaders` is enabled, with dedicated unit test coverage.

## 1.4.1

* **Cross-Platform Security & Disk Filename Hardening (All 5 Native Platforms)**:
  * Unified safe disk filename mapping (`safeFileStem` / `SafeFileStem`) across Android, iOS, macOS, Windows, and Linux: keys matching `^[A-Za-z0-9_-]{1,120}$` (excluding `cache_index_v1` and Windows reserved device names `CON`/`PRN`/`AUX`/`NUL`/`COM1`–`COM9`/`LPT1`–`LPT9`) keep identical on-disk names for 100% `1.4.0` cache compatibility, while all other keys are hashed to `k_<sha256>` to prevent path traversal and reserved-name collisions.
  * Strictly validated `explicitExtension` (`^[a-z0-9]{1,16}$`), sanitized `cacheSubdirectory` (rejecting `..`, path separators, `:`, and control characters with safe fallback to `xue_hua_network_cache`), tightened `Content-Range` (`end < total`) and `Cache-Control: max-age` boundary parsing, and excluded `CHECKSUM_MISMATCH` from `fallbackToCacheOnError` stale fallbacks across all 6 platforms.
* **Dart Core & Widgets**:
  * Fixed immediate resume/retry after `pauseDownload` or `cancelDownload` coalescing onto a stopping in-flight `Future` by awaiting prior stopping transfers before launching a fresh request.
  * Fixed `CachedNetworkImage` `gaplessPlayback: true` flickering/fading when switching images, relaxed tight `imageBuilder` constraints for unbounded parents via `SizedBox` + `LimitedBox`, added `cacheManager` and `forceRefresh` to `CachedNetworkImageProvider` equality/hashCode with live `ImageCache` eviction on `forceRefresh`, and fixed aspect-ratio preservation without upscaling in `image_file_loader_io.dart`.
* **Web**:
  * Fixed `WebAsyncSemaphore` permit leaks and slow abort wakeups by adding `isAborted` / stop listeners, guarded `configure()` subdirectory switching, purged ghost HTTP 304 entries, persisted logical `web-cache://` paths instead of ephemeral `blob:` URLs, validated HTTP 2xx in `putFile`, percent-encoded synthetic `CacheStorage` keys, and fixed stopping-flight deduplication races.
* **Android (Kotlin)**:
  * Fixed `ConnectionPermitLimiter` leak paths and added `shouldStop` sibling-abort predicates; added a 5-hop manual redirect handler stripping `Authorization`/`Cookie` cross-origin and enforcing `Accept-Encoding: identity`; tightened 206 `Content-Range`/`Content-Encoding`/validator checks and single-stream truncation detection; serialized index/partial metadata writes with unique temp files; purged ghost 304 records; clamped `Long` to `Int` config values; and hardened `putBytes`/`putFile` atomic commits and shutdown ordering.
* **iOS & macOS (Swift)**:
  * Fixed iOS Simulator double permit release and double continuation resume via once-only `SimulatorSettlement`; guarded async continuations with `NSLock`; fixed `pwriteAll` `n < 0` vs `n == 0` error handling and `DISK_WRITE_ERROR` propagation; broke `URLSession` retain cycles in `shutdown()` (and verified macOS `FlutterAppLifecycleDelegate` termination hook); prioritized non-2xx `HTTP_ERROR` over `-999`; enforced POSIX `Darwin.rename` atomic commits, streaming POSIX file hashing, strict 206 validation, and stopping-flight re-scheduling.
* **Windows (C++)**:
  * Fixed plugin teardown UAF ordering (`CacheHostApi::SetUp(..., nullptr)` and `dispatch->alive = false` before worker/engine/dispatcher teardown); added RAII `ScopedConnectionPermit` and `WorkerJoinGuard`; serialized index and partial metadata writes with unique temp files; hardened WinHTTP status-code verification, `Accept-Encoding: identity` enforcement, strict 206 validation, and single-stream truncation checks; purged ghost 304 records; and queued stopping-flight resumes.
* **Linux (C++)**:
  * Fixed cross-thread `GObject` UAF via `MainThreadObjectRef` and `GTask` leaks via `GAsyncReadyCallback` (`*_on_progress_finish`); hardened `curl` invocation (`-g`, `--proto =http,https`, `--proto-redir =http,https`, `--speed-limit 1 --speed-time`, `--`) and unregistered child PIDs before `waitpid` with `kill()` under `pid_mutex` to prevent PID reuse races; fixed `IsTransientFileName` mistakenly dropping valid `.json` cache entries; added checkpoint continuity validation, strict 206 validation, single-thread sequential chunk mode, and stopping-flight queuing.

## 1.4.0

* Added a full 6-platform (**Android**, **iOS**, **macOS**, **Windows**, **Linux**, and **Web**) multi-threaded chunked download and disk-backed resumable download engine with 100% backward compatibility with `1.3.x` public APIs:
  * **Zero-Extra-RTT First-Chunk Range Probe**: Sends `GET` with `Range: bytes=0-(minChunkedDownloadBytes - 1)` and `Accept-Encoding: identity` (never `HEAD`). Small files (`<= minChunkedDownloadBytes`) complete in a single round-trip with zero overhead; larger files automatically preallocate `<key>.partial`, persist `<key>.partial.meta`, and fan out remaining byte ranges across concurrent chunk workers.
  * **Disk-Backed Pause, Resume & Checkpoint Lifecycle**: Added `pauseDownload(keyOrUrl)`, `resumeDownload(request)`, `cancelDownload(keyOrUrl, {bool deletePartial = true})`, `listIncompleteDownloads()`, `clearIncompleteDownloads()`, `CacheTransferState.paused`, and `CacheIncompleteDownload`. `PAUSED` and `CANCELED` errors never trigger `fallbackToCacheOnError`. Resuming an active/paused download with `forceRefresh: true` preserves valid on-disk checkpoints while validating freshness via `If-Range`.
  * **`If-Range` Safety, Retries, Connection Pooling & Streaming Checksums**: Detects remote file mutations (`200`, `412`, `416`, mismatched `totalBytes`, or changed strong `ETag`) with at most 1 automatic restart, retries transient chunk errors (including Chunk 0 mid-stream interruptions) with interruptible exponential backoff (`maxChunkRetries`, `chunkRetryDelayMs`), enforces a global active-connection cap (`maxTotalDownloadConnections`), and verifies `MD5` / `SHA-256` via 64 KB streaming I/O on all 5 native platforms.
  * **Modular Native & Web Engine Refactoring**:
    * **Android**: Split into `XueHuaNaviteCacheManagerPlugin.kt`, `CacheConfig.kt`, `CacheModels.kt`, `CacheStorageIndex.kt`, `CacheCryptoUtils.kt`, and `ChunkedDownloadEngine.kt` with `FileChannel` positional writes, dynamic interruptible `ConnectionPermitLimiter`, and zero Kotlin compiler warnings.
    * **iOS & macOS**: Split into 6 focused Swift modules per platform with serialized `URLSession` delegate callbacks (`maxConcurrentOperationCount = 1`), lock-protected chunk metadata, key-aware `ConnectionPermitPool` cancellation wakeup, POSIX `pwrite`, streaming `CryptoKit`, and preserved iOS Simulator TLS 1.2 compatibility.
    * **Windows**: Split into modular `windows/src/` C++ sources with `NOMINMAX`, streaming `WinHTTP`, per-thread `SetFilePointerEx` / `WriteFile`, active `HINTERNET` handle interruption on pause/cancel, and streaming `BCryptHashData`.
    * **Linux**: Split into modular `linux/src/` C++ sources with zero new system dependencies, replacing blocking `g_spawn_command_line_sync` with `g_spawn_async_with_pipes` `curl` pipes + POSIX `pwrite`, immediate parallel sibling worker launch on 206 headers, `SIGTERM` abort, and streaming `GChecksum`.
    * **Web**: Split helper models, controls, and HTTP utilities into `lib/src/web/`, with `CacheStorage` chunk persistence, non-retryable 4xx protection, and guarded CORS fallback.
  * **Extended Configuration, Telemetry, Tests & Workbench**: Added 9 backward-compatible chunked/resumable fields to `CacheManagerConfig`, 4 per-request overrides to `CacheRequest` / `getSingleFile` / `CachedNetworkImage` / `CachedNetworkImageProvider`, live speed/thread/chunk fields to `CacheProgressEvent` and `CacheFetchResult`, capability flags to `CachePlatformCapabilities`, expanded unit/native/9-scenario loopback Range integration tests, and updated the example workbench.

## 1.3.2

* Fixed Windows Release builds failing with MSVC `error C2589` (`std::max` expanded by the `<windows.h>` `max` macro). `NOMINMAX` is now defined before the plugin header includes `<windows.h>`, and the Windows plugin CMake target defines `NOMINMAX`, so host apps can `flutter build windows --release` without extra compiler flags.

## 1.3.1

* Fixed iOS TestFlight / Xcode Archive (and macOS Archive) image loading failures caused by Xcode stripping statically linked Pigeon Objective-C FFI trampoline symbols (`_1uef25_wrapListenerBlock_*`, `_1uef25_protocolTrampoline_*`, `_1uef25_CacheProgressFlutterApiBridge`) when archiving with default `STRIP_STYLE = all`:
  * Added a Dart Native Code Asset build hook (`hook/build.dart`) using `code_assets` and `hooks` to compile `CacheMessages.g.m` into a dedicated bundled dynamic framework (`xue_hua_navite_cache_manager_objc_gen.framework`) with `.dSYM` generation and `strip -x -S` preservation of global FFI symbols on both iOS and macOS, requiring zero host-app `STRIP_STYLE` changes across SwiftPM and CocoaPods (static or dynamic).
  * Updated `tool/generate_pigeon.dart`, `tool/pigeon/cache_messages_ffigen_config.dart`, and `lib/src/pigeon/cache_messages.g.ffi.dart` to bind `@ffi.DefaultAsset('package:xue_hua_navite_cache_manager/xue_hua_navite_cache_manager_objc_gen.dylib')`.
  * Removed duplicate `CacheMessages.g.m` compilation from iOS and macOS `Package.swift` and `.podspec` files so ObjC helper classes are never duplicated in the host app binary.

## 1.3.0

* Migrated native platform communication from manual `MethodChannel`/`EventChannel` + `plugin_platform_interface` to **Pigeon Native Interop**:
  * **iOS & macOS (`ios/`, `macos/`)**: Independent Pigeon Swift FFI (`useFfi: true`) + `@FlutterApi` progress callbacks via `@async` listener bindings, eliminating `DispatchQueue.main.sync` deadlocks on `URLSession` creation and keeping `cancelDownload` lock-free from disk I/O.
  * **Android (`android/`)**: Pigeon Kotlin JNI (`useJni: true`) with coroutine `suspend` host handlers and daemon progress dispatching.
  * **Windows (`windows/`) & Linux (`linux/`)**: Pigeon C++ and GObject channel handlers generated from `pigeons/cache_messages.dart`, moving disk/index work onto bounded worker pools and dispatching progress events on platform threads.
  * **Dart (`lib/`)**: Removed `plugin_platform_interface` and manual channel boilerplate, introducing an internal `CacheBackend` interface (`PigeonCacheBackend` on native platforms, `XueHuaNaviteCacheManagerWeb` on Web) while preserving 100% public Dart API compatibility.

## 1.2.0

* Added high-performance `borderRadius` support (`BorderRadiusGeometry?`) to `CachedNetworkImage`. Rounded corners are rendered directly on the canvas via a custom leaf `RenderBox` (`ui.ImageShader` + `Canvas.drawRRect` single-pass GPU draw call with shader caching) without allocating heavyweight `ClipRRect` / `Container` widgets, `ClipRRectLayer` compositing layers, or `saveLayer` offscreen buffers during fade-in transitions.
* Fixed `CachedNetworkImage.imageBuilder` rendering blank (`0x0` layout collapse) when returning a childless `Container` with `BoxDecoration(image: DecorationImage(image: imageProvider))`:
  * Preserved `CachedNetworkImage`'s `width` and `height` constraints on the `imageBuilder` subtree and added decoded `ui.Image` intrinsic-dimension `LimitedBox` fallbacks when placed inside unbounded parents (`Column`, `Row`, `ListView`, `SingleChildScrollView`).
  * Shared active `ImageStreamCompleter` instances in `CachedNetworkImageProvider` while mounted so `DecorationImage` inside `imageBuilder` resolves synchronously from the already-decoded frame without duplicate decoding or network requests.
  * Prevented late asynchronous `chunkEvents` from overriding `loadingBuilder` after the first frame has decoded, and ensured fade-in animations paint on frame 0 so `RenderDecoratedBox` resolves `DecorationImage` immediately.
* **Breaking Change**: Renamed `CachedNetworkImage.errorWidget` to `CachedNetworkImage.errorBuilder` to align with Flutter's `Image.errorBuilder` naming convention.

## 1.1.6

* Example Fetch, preset, and gallery URLs no longer use `flutter.github.io` or `picsum.photos`. Android API 24 rejects those certificate chains (`CertPathValidatorException: Trust anchor`). Default Fetch is `https://httpbin.org/image/jpeg`, sample images are `https://www.gstatic.com/webp/gallery/1.jpg` and `2.jpg`, the sample video is `https://filesamples.com/samples/video/mp4/sample_640x360.mp4`, and the other gallery slots are distinct `https://placehold.co/` JPEGs.
* Expanded example `integration_test` coverage, silenced `avoid_print` in the driver entrypoint, and disabled the Xcode quoted-include warning in the example iOS project.
* Restored Android background-executor delivery for `clearAll` / `trimToSize` / `removeByTag` / `removeExpired` / `removeFile` / `listEntries` / `getStats` so it matches the 1.1.5 pub.dev build (main had drifted after the 1.1.5–1.1.10 collapse).

## 1.1.5

* Aggregates unpublished work since 1.1.4.
* Fixed iOS simulator Fetch after the download itself succeeds. 1.1.9 capped TLS at 1.2, so CFNetwork finishes the owl GET (HTTP/2, status 200). The example still never showed Last Fetch Result: the simulator session had an empty `URLSessionDelegate`, and `URLSession.data(for:)` resumes only through that delegate. The anchor implements no task callbacks, so the async continuation never ran, `finishNetworkDownload` / `finishInFlight` never ran, and the main-queue `FlutterResult` was never posted. The driver poll (~45s) also ends before the 46s watchdog, which is why Download error did not appear either. The simulator now uses a delegate-free `dataTask` completion handler. That handler is what URLSession calls when the task finishes; it hops to the download queue, `finishNetworkDownload` stores the file, and `finishInFlight` runs the waiter, which calls `FlutterResult` on the main thread. Device downloads still use the delegate `downloadTask`. macOS and Windows are unchanged.
* Fixed iOS simulator Fetch so the example can show Last Fetch Result. `assumesHTTP3Capable = false` does not disable HTTP/3 (it is the default), so the iOS 27 simulator still tried QUIC and the download never finished. `downloadTask` completion handlers and `didCompleteWithError` were both silent, so `downloadFile` never replied. The simulator session now caps TLS at 1.2 (HTTP/1.1 only) and loads the body with `URLSession.data(for:)` on an explicit serial delegate queue. `finishNetworkDownload` then posts `FlutterResult` on the main queue, which is what the example turns into Last Fetch Result (or Download error). Devices still stream with a delegate `downloadTask`. macOS is unchanged.
* Fixed iOS compilation. The `main.async` closure that starts the first download used optional chaining (`self?.resumeDownloadTask`), so its type was `() -> ()?` and `DispatchQueue.async(execute:)` selected the `DispatchWorkItem` overload. The hop is now a `Void` closure. The 1.1.7 download-completion behavior is unchanged.
* Fixed iOS simulator `downloadFile` never completing. Delegate-based `URLSessionDownloadTask` did not deliver `didCompleteWithError` on the simulator (macOS on the same commit did), and the watchdog called `task.cancel()` before scheduling its fallback, so a stuck session queue swallowed the timeout. iOS now uses a completion-handler download task, creates the first `URLSession` on the main thread without `DispatchQueue.main.sync`, and on the simulator uses an ephemeral session with HTTP/3 disabled so the request is not stuck in the simulator HTTP stack.
* Fixed Darwin plugin compilation. `permitKeys` was initialized with a dictionary literal (`[:]`), which Swift cannot use for `Set<String>`. Both iOS and macOS now use an empty set (`[]`), so the 1.1.5 plugins build again.
* Fixed Darwin `flutter_driver` stalls after the example gallery scrolls. `flutter_driver` `waitFor` does not search until `transientCallbackCount` is 0. The gallery's indeterminate `CircularProgressIndicator` (no `Content-Length` yet) and the status banner's indeterminate `LinearProgressIndicator` (latest event `started` / `failed` / `canceled`) never stop ticking, so every later `tapText` hit the 20s command timeout while the isolate itself stayed alive. Loading placeholders are now static unless byte progress is known, and the banner never passes a null progress value.
* Fixed iOS `URLSession` startup. The session was first created on a GCD worker inside `downloadFile`; CFNetwork can abort the process from that thread, which matches the simulator fetch dying before `Last Fetch Result` and the Dart VM restarting. The session is now created on the main thread, with `waitsForConnectivity = false`, explicit request/resource timeouts, and a background delegate queue.
* Darwin downloads stream to disk with `URLSessionDownloadTask` instead of buffering the whole body in a `dataTask`. Progress events are throttled to 50ms and include the expected byte count. A watchdog cancels a task that never completes and releases its download permit exactly once. Nil fields are omitted from event and download payloads so the iOS codec does not see `NSNull`.
* iOS index load now recovers orphaned cache files when `cache_index_v1.json` is missing, matching macOS, and ignores in-flight `.partial` downloads.

## 1.1.4

* Fixed Windows platform-thread delivery for the event channel and download method results. `EventSink` and `MethodResult` are no longer invoked from WinHTTP worker threads. Flutter 3.50 and newer SDKs use `PluginRegistrarWindows::PostPlatformThreadTask` when that API is present; earlier 3.47+ SDKs post to a message-only window created on the platform thread, which is the thread the engine requires.
* Throttled Windows `inProgress` events to one per 50ms so gallery downloads do not flood the platform thread.
* Windows cache-index writes are now debounced (600ms) and flushed off the platform thread, matching the documented 10,000-entry index engine, so the example stress benchmark does not rewrite the full index on every `putBytes`.
* Replaced deprecated `package:flutter/material.dart` imports with `package:material_ui/material_ui.dart` (`material_ui: ^1.0.0`) so root `flutter analyze` is clean on Flutter 3.47+.

## 1.1.3

* Corrected the example integration test checksum expectation for the loopback payload.
* Added an example flutter_driver UI harness under `example/test_driver/`.
* Fixed Linux conditional HTTP revalidation. Downloads now store `ETag` and `Last-Modified`, and an HTTP `304 Not Modified` response is reported as `revalidated` instead of another `networkDownload`.

## 1.1.2

* Shortened the pubspec `description` so it meets pub.dev's 60–180 character guidance and search engines can show the full text.

## 1.1.1

* Fixed Windows `CMakeLists.txt` native-test gate: `if(FALSE AND ${include_..._tests})` expanded to invalid `if(FALSE AND)` when the variable was unset, breaking host app `flutter build windows`.

## 1.1.0

* Added a bounded native download concurrency pool controlled by `maxConcurrentDownloads` across Android, iOS, macOS, Windows, Linux, and Web, so large batches (e.g. 100+ images) stay controlled instead of flooding the network stack.
* Reworked iOS/macOS downloads to pure async `URLSession` completion callbacks with a download permit queue (removed blocking `semaphore.wait()` on GCD workers).
* Made `prefetchAll` run through the same bounded concurrent pool on every platform instead of serial one-by-one downloads.
* Added in-flight request deduplication by cache key on native platforms and in Dart `downloadFile`, so concurrent callers for the same URL/key share one network transfer and fan out one result.
* Moved Windows WinHTTP and Linux curl downloads onto background worker threads so MethodChannel / UI threads are no longer blocked during transfers.
* Fixed Windows `cancelDownload` so custom keys that are still only in the in-flight table (not yet indexed) can be canceled, matching Linux/Apple/Android behavior.
* Added `CachedNetworkImage` widget and `CachedNetworkImageProvider` for high-performance, zero-jank 60/120 FPS network image rendering and caching across all 6 platforms.
* Implemented zero-copy native file decoding (`ui.ImmutableBuffer.fromFilePath`) and C++ codec target-size downsampling (`memCacheWidth`, `memCacheHeight`, `maxWidth`, `maxHeight`) to prevent GPU/RAM spikes on high-resolution images.
* Added synchronous `ImageCache` fast-path short-circuiting (`wasSynchronouslyLoaded`) to eliminate fade-in flicker during rapid list/grid scrolling.
* Upgraded cache index engine across Android, iOS, macOS, Windows, Linux, and Web to support **10,000+ cached entries** (`maxEntries` default raised to `20,000`) with `O(1)` running byte quota tracking, 600ms debounced asynchronous disk flushing, and 50ms progress event throttling.
* Split data models and enums into dedicated modular files under `lib/src/models/`.
* Added a 5-tab example workbench featuring a `CachedNetworkImage` gallery and a 10,000+ entries stress benchmark, along with comprehensive unit, widget, and performance test suites.

## 1.0.0

* Initial stable release of `xue_hua_navite_cache_manager` across Android, iOS, macOS, Windows, Linux, and Web.
* Added `XueHuaNaviteCacheManager.instance` unified API with global configuration (`CacheManagerConfig`).
* Added network file downloading and caching (`downloadFile`, `getSingleFile`, `prefetch`, `prefetchAll`, `cancelDownload`) with conditional HTTP `ETag` / `Last-Modified` (`304 Not Modified`) revalidation and `Cache-Control: max-age` parsing.
* Added native MD5 and SHA-256 checksum verification (`CacheChecksumAlgorithm`).
* Added configurable disk quota eviction policies (`LRU`, `LFU`, `FIFO`, `TTL-only`) and pinned entry protection (`setPinned`).
* Added manual cache insertion and reading (`putBytes`, `putFile`, `getFileFromCache`, `readCacheBytes`, `containsKey`).
* Added selective and bulk eviction (`removeFile`, `removeByTag`, `removeExpired`, `trimToSize`, `clearAll`) and real-time analytics (`getStats`, `listEntries`, `getCapabilities`, `progressStream`, `watchProgress`).
