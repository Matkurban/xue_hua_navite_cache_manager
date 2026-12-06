# xue_hua_navite_cache_manager

[English](./README.md) | 简体中文

一款面向生产环境的 Flutter 全平台原生网络文件缓存管理与零卡顿图片缓存插件，完整支持 **Android**、**iOS**、**macOS**、**Windows**、**Linux** 与 **Web** 六大平台。

`xue_hua_navite_cache_manager` 内置高性能 `CachedNetworkImage` 组件与 `CachedNetworkImageProvider`（支持 60/120 FPS 丝滑列表滚动、零拷贝引擎解码与 C++ 解码器按尺寸降采样），同时提供自动化的 HTTP/HTTPS 网络文件下载缓存、HTTP 条件协商重验证（`ETag` / `Last-Modified` / `304 Not Modified`）、`Cache-Control: max-age` 解析、支持 **10,000+ 级海量条目** 的可配置磁盘配额淘汰策略（`LRU`、`LFU`、`FIFO`、`TTL-only`）、原生 `MD5` 与 `SHA-256` 完整性校验、按分类标签（Tag）批量清理、重要条目置顶保护（Pinned）以及实时下载进度流监听。

## 核心特性

- **全 6 端多线程分片下载与断点续传引擎（v1.4.0）**：
  - **零额外 RTT 首片 Range 探测**：通过 `GET` + `Range: bytes=0-(threshold-1)` + `Accept-Encoding: identity` 探测；小文件 1 RTT 直下零额外开销，大文件自动拆分并唤醒多线程并发拉取（默认 `chunkDownloadThreads = 3`）。
  - **磁盘断点续传与生命周期控制**：提供 `pauseDownload(keyOrUrl)`、`resumeDownload(request)`、`cancelDownload(keyOrUrl, {bool deletePartial = true})`、`listIncompleteDownloads()`、`clearIncompleteDownloads()`，暂停或进程重启后自动从 `<key>.partial` 恢复。
  - **`If-Range` 变更检测、指数退避重试与 64 KB 流式校验**：远端文件变化时自动重启下载，单分片支持指数退避重试，全局连接池（`maxTotalDownloadConnections`）防止 FD 耗尽，全 5 端原生支持 64 KB 流式 MD5/SHA-256 校验。
  - **实时速率与分片可观测性**：`CacheProgressEvent` 实时输出 `speedBytesPerSecond`、`activeThreads`、`completedChunks`、`totalChunks`、`isChunked` 与 `isResumed`。
- **零卡顿 `CachedNetworkImage` 与 `CachedNetworkImageProvider`**：
  - **Flutter `ImageCache` 内存同步直出**：命中 Flutter 内存位图缓存时（`wasSynchronouslyLoaded == true`）自动跳过淡入动画，0ms 同步渲染，彻底杜绝列表上下滑动时的闪烁。
  - **Engine IO 线程零字节拷贝解码**：在原生端通过 `ui.ImmutableBuffer.fromFilePath` 直接在引擎 IO 线程读取磁盘缓存并硬件解码，避免将数 MB 的图片字节数组通过 FFI/JNI/平台通道拷贝回 Dart UI 线程。
  - **C++ 解码器按尺寸降采样（`memCacheWidth` / `memCacheHeight`）**：支持在 C++ 解码阶段直接将 4K 大图降采样为目标缩略图尺寸，大幅降低 GPU 显存峰值与光栅化掉帧。
- **支持 10,000+ 海量条目的高吞吐索引引擎**：
  - 默认 `maxEntries = 20000`，采用 `O(1)` 内存哈希表 + 实时累加字节计数器（`totalCachedBytes`）+ **600ms 防抖异步后台刷盘（Debounced Async Flush）** + **50ms 进度流节流**，无需引入笨重的 SQLite FFI 动态库即可在六端实现万级条目的微秒级命中与非阻塞持久化。
- **六端原生级底层实现**：
  - **Android**：基于 `HttpURLConnection` + `FileChannel` 定位写入 + 流式 `MessageDigest`（`MD5` / `SHA-256`）+ `Context.getCacheDir()`。
  - **iOS**：基于 `URLSession` + POSIX `pwrite` + 流式 Apple `CryptoKit` + `NSCachesDirectory`（自动 `NSURLIsExcludedFromBackupKey = true`）。
  - **macOS**：基于 `URLSession` + POSIX `pwrite` + 流式 Apple `CryptoKit` + `~/Library/Caches/<BundleID>/`。
  - **Windows**：基于流式 `WinHTTP` + 分线程 `SetFilePointerEx`/`WriteFile` + 流式 `BCrypt`（`MD5` / `SHA-256`）。
  - **Linux**：基于 `g_spawn_async_with_pipes` 异步 `curl` 管道 + POSIX `pwrite` + `SIGTERM` 毫秒级暂停/取消 + 流式 GLib `GChecksum`。
  - **Web**：基于浏览器原生 `CacheStorage` API (`window.caches`) + `fetch()` (`AbortController`) + 分片缓存与断点恢复 + 防抖 `localStorage` 元数据索引。
- **智能 HTTP 304 协商缓存**：自动保存响应头中的 `ETag` 与 `Last-Modified`，在过期或强制刷新时自动携带 `If-None-Match` 与 `If-Modified-Since`，若服务端返回 `304 Not Modified` 则直接续期本地文件，大幅节省带宽。
- **离线容错回退（Stale Cache Fallback）**：开启 `fallbackToCacheOnError: true`（默认开启）时，若设备断网或远端服务器异常，会自动回退返回本地已缓存的历史文件（`PAUSED` 与 `CANCELED` 绝不误触发回退）。
- **内置 AI 编码助手 Skill**：遵循 [Dart Package Skills](https://dart.dev/tools/pub/package-skills) 规范，在 `skills/xue-hua-navite-cache-manager/SKILL.md` 内置标准使用技能，支持通过 `dart run skills@ get` 一键安装。

## 环境与平台要求

| 平台 / 环境 | 最低版本要求 | 底层核心技术栈 |
| :--- | :--- | :--- |
| **Dart SDK** | `^3.13.0` | `ffi`, `jni`, `objective_c`, `web: ^1.1.2` |
| **Flutter** | `>=3.47.0` | Pigeon Native Interop (FFI / JNI) + 桌面端 Platform Channels, `flutter_web_plugins` |
| **Android** | API 24+ (Android 7.0+) | `HttpURLConnection`, `FileChannel`, `MessageDigest`, `Context.cacheDir` |
| **iOS** | iOS 15.0+ | `URLSession`, POSIX `pwrite`, `CryptoKit`, `FileManager (.cachesDirectory)` |
| **macOS** | macOS 12.0+ | `URLSession`, POSIX `pwrite`, `CryptoKit`, `FileManager (.cachesDirectory)` |
| **Windows** | Windows 10+ | `WinHTTP`, `WriteFile`, `BCrypt`, `SHGetKnownFolderPath` |
| **Linux** | GLib 2.56+ / GTK 3 | `GLib`, `g_spawn_async_with_pipes`, `pwrite`, `GChecksum`, `curl` |
| **Web** | 现代主流浏览器 | `window.caches` (`CacheStorage`), `fetch`, `URL.createObjectURL` |

## 集成与各端配置

在项目的 `pubspec.yaml` 中添加依赖：

```yaml
dependencies:
  xue_hua_navite_cache_manager: ^1.4.1
```

### Android 配置

插件的 `AndroidManifest.xml` 已自动声明 `<uses-permission android:name="android.permission.INTERNET" />`，正常访问 HTTPS 网络资源无需额外配置。

### iOS 配置

访问 HTTPS 资源无需额外配置。缓存文件默认保存在应用沙盒的 `Library/Caches` 下，并已自动标记 `isExcludedFromBackup = true`。

### macOS 配置

由于 macOS App Sandbox 限制，请务必在 `macos/Runner/DebugProfile.entitlements` 和 `macos/Runner/Release.entitlements` 中开启客户端网络权限：

```xml
<key>com.apple.security.network.client</key>
<true/>
```

### Windows 与 Linux 配置

- **Windows**：插件 `CMakeLists.txt` 已自动链接系统 `winhttp`、`bcrypt` 与 `shell32` 库，无需额外依赖。
- **Linux**：请确保运行环境已安装 `curl` 与 `ca-certificates`。

### Web 配置

Web 端使用浏览器的 `fetch()` 与 `CacheStorage` 接口，跨域资源需要目标服务器配置合法的 CORS 响应头（`Access-Control-Allow-Origin`）。

## 快速上手

### 1. 缓存并显示网络图片（`CachedNetworkImage` 与 `CachedNetworkImageProvider`）

```dart
import 'package:flutter/material.dart';
import 'package:xue_hua_navite_cache_manager/xue_hua_navite_cache_manager.dart';

// 1a. 使用 CachedNetworkImage 组件（支持降采样解码、实时进度条与错误占位）
CachedNetworkImage(
  imageUrl: 'https://httpbin.org/image/jpeg',
  tag: 'wildlife',
  width: 200,
  height: 200,
  borderRadius: BorderRadius.circular(12),
  memCacheWidth: 400, // 在 C++ 解码层直接按 400px 宽度降采样，防止大图卡顿
  fit: BoxFit.cover,
  progressIndicatorBuilder: (context, url, progress) {
    final double? ratio = progress?.expectedTotalBytes != null &&
            progress!.expectedTotalBytes! > 0
        ? progress.cumulativeBytesLoaded / progress.expectedTotalBytes!
        : null;
    return Center(child: CircularProgressIndicator(value: ratio));
  },
  errorBuilder: (context, url, error, stackTrace) =>
      const Center(child: Icon(Icons.broken_image_outlined)),
);

// 1b. 将 CachedNetworkImageProvider 配合 CircleAvatar 或 DecorationImage 使用
const CircleAvatar(
  radius: 40,
  backgroundImage: CachedNetworkImageProvider(
    'https://www.gstatic.com/webp/gallery/1.jpg',
    tag: 'avatars',
    maxWidth: 160,
  ),
);
```

### 2. 初始化全局缓存配置（原生支持 10,000+ 条目）

建议在应用启动时调用 `configure` 配置最大磁盘配额、最大条目数、默认过期时间及淘汰策略：

```dart
import 'package:xue_hua_navite_cache_manager/xue_hua_navite_cache_manager.dart';

final cache = XueHuaNaviteCacheManager.instance;

Future<void> initCache() async {
  await cache.configure(
    const CacheManagerConfig(
      maxDiskCacheBytes: 500 * 1024 * 1024, // 500 MB 磁盘上限
      maxEntries: 20000, // 默认支持 20,000 条目，内置 O(1) 配额检测与防抖异步刷盘
      defaultTtlSeconds: 7 * 24 * 3600, // 默认缓存 7 天
      evictionPolicy: CacheEvictionPolicy.lru, // LRU 淘汰策略
      cacheSubdirectory: 'app_media_cache',
      maxConcurrentDownloads: 4,
      connectTimeoutMs: 15000,
      readTimeoutMs: 30000,
      defaultHeaders: <String, String>{
        'User-Agent': 'MyFlutterApp/1.1.0',
      },
      respectHttpCacheHeaders: true,
      autoTrimOnWrite: true,
    ),
  );
}
```

### 3. 下载并缓存任意网络文件

使用 `downloadFile` 可获取包含命中来源（`cacheHit`、`revalidated`、`networkDownload`、`staleCacheFallback`）与 HTTP 状态码的完整结果：

```dart
final result = await cache.downloadFile(
  const CacheRequest(
    url: 'https://httpbin.org/image/jpeg',
    tag: 'wildlife',
    fallbackToCacheOnError: true,
    checksumAlgorithm: CacheChecksumAlgorithm.sha256,
  ),
);

print('数据来源: ${result.source.wireValue}');
print('本地路径 / URI: ${result.filePath}');
print('文件大小: ${result.entry.sizeBytes} 字节, SHA-256: ${result.entry.checksum}');
```

如果只需要获取缓存条目 `CacheEntry`，也可以直接调用便捷方法 `getSingleFile`：

```dart
final entry = await cache.getSingleFile(
  'https://www.gstatic.com/webp/gallery/1.jpg',
  tag: 'wildlife',
);
```

### 4. 监听实时下载进度

```dart
final subscription = cache
    .watchProgress('https://filesamples.com/samples/video/mp4/sample_640x360.mp4')
    .listen((event) {
  final percent = ((event.progress ?? 0) * 100).toStringAsFixed(1);
  print('[${event.state.wireValue}] $percent% (${event.bytesReceived}/${event.totalBytes})');
});

// 页面销毁时取消订阅：
// await subscription.cancel();
```

### 5. 批量预取与纯离线查询

```dart
// 批量预加载网络资源
final entries = await cache.prefetchAll(const <CacheRequest>[
  CacheRequest(
    url: 'https://httpbin.org/image/jpeg',
    tag: 'onboarding',
    pinned: true,
  ),
  CacheRequest(
    url: 'https://www.gstatic.com/webp/gallery/1.jpg',
    tag: 'onboarding',
  ),
]);

// 仅查询本地缓存（不发起网络请求）
final cachedEntry = await cache.getFileFromCache(
  'https://httpbin.org/image/jpeg',
);
final bytes = await cache.readCacheBytes(
  'https://httpbin.org/image/jpeg',
);
```

### 6. 手动写入缓存（`putBytes` / `putFile`）与按需清理

```dart
import 'dart:typed_data';

// 直接将内存字节写入受管缓存并置顶保护
await cache.putBytes(
  key: 'user_theme_config',
  bytes: Uint8List.fromList('{"darkMode":true}'.codeUnits),
  fileExtension: 'json',
  mimeType: 'application/json',
  tag: 'settings',
  pinned: true,
);

// 按标签、过期状态或目标体积清理缓存
await cache.removeByTag('onboarding');
await cache.removeExpired();
await cache.trimToSize(50 * 1024 * 1024); // 裁剪至 50 MB 以内
await cache.clearAll(includePinned: false); // 清空非置顶缓存，保留置顶文件
```

### 7. 获取缓存统计与平台能力信息

```dart
final stats = await cache.getStats();
print('缓存总数: ${stats.totalEntries}, 命中率: ${(stats.hitRate * 100).toStringAsFixed(1)}%');

final capabilities = await cache.getCapabilities();
print('当前平台: ${capabilities.platformName}, 存储引擎: ${capabilities.storageMechanism}');
```

## 注意事项与避坑指南

1. **高清大图防卡顿指南（`memCacheWidth` / `memCacheHeight`）**：
   - 在 `ListView` 或 `GridView` 中展示网络图片时，请务必根据显示框像素大小传入 `memCacheWidth` 或 `memCacheHeight`，让 Flutter 引擎 C++ 解码器在解码阶段直接降采样，避免 4K 原图撑爆显存导致滚动掉帧。
2. **Web 端与原生端路径差异**：
   - 在 Android、iOS、macOS、Windows 和 Linux 上（`capabilities.supportsFileSystemPaths == true`），`entry.filePath` 是真实的操作系统的本地绝对路径，可直接传给 `File(entry.filePath)`。
   - 在 Web 端（`capabilities.supportsFileSystemPaths == false`），由于浏览器沙盒限制，`entry.filePath` 是 `Blob` URL 或 `CacheStorage` 虚拟 URI。如果需要跨六端统一显示图片或读取字节数据，请优先使用 `CachedNetworkImage` 或 `cache.readCacheBytes(keyOrUrl)`。
3. **置顶条目保护（Pinned）**：
   - 设置了 `pinned: true`（或调用 `setPinned(key, pinned: true)`）的条目不会在 `LRU`/`LFU`/`FIFO` 自动配额裁剪或 `removeExpired()` 时被删除。若需在清理缓存时保留置顶文件，请调用 `clearAll(includePinned: false)`。
4. **AI 编码技能（Package Skills）**：
   - 依赖本插件的项目可执行 `dart run skills@ get` 自动安装随包发布的 AI 辅助编程指南。

## 作者与仓库信息

- **作者**：Matkurban
- **邮箱**：[3496354336@qq.com](mailto:3496354336@qq.com)
- **仓库地址**：[https://github.com/Matkurban/xue_hua_navite_cache_manager](https://github.com/Matkurban/xue_hua_navite_cache_manager)
