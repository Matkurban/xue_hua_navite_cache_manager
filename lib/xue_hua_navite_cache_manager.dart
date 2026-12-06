import 'dart:async';
import 'dart:typed_data';

import 'src/cache_backend.dart';
import 'src/cache_hash_utils.dart';
import 'src/cache_models.dart';

export 'src/cache_models.dart';
export 'src/widgets/cached_network_image.dart';
export 'src/widgets/cached_network_image_provider.dart';

/// 面向 Android、iOS、macOS、Windows、Linux 与 Web 全 6 端的 Flutter 原生网络文件缓存管理器。
///
/// Cross-platform native network file cache manager for Flutter across
/// Android, iOS, macOS, Windows, Linux, and Web.
///
/// 提供自动 HTTP 文件缓存、零额外 RTT 首片探测多线程分片下载、磁盘断点续传与暂停/恢复、
/// 基于 ETag/Last-Modified 的 HTTP 304 条件重校验、LRU/LFU/FIFO/TTL 磁盘淘汰策略、
/// MD5/SHA-256 流式完整性校验、分组标签批量清理以及实时下载进度与速率广播流。
///
/// Provides automatic HTTP file caching, zero-extra-RTT multi-threaded chunked downloading,
/// disk-backed resumable checkpoints with pause/resume, conditional ETag/Last-Modified (`304 Not Modified`)
/// revalidation, configurable LRU/LFU/FIFO/TTL disk eviction, streaming MD5/SHA-256 checksum
/// verification, tag-based group invalidation, and real-time download progress/speed streams.
class XueHuaNaviteCacheManager {
  /// 构造一个委托给 [CacheBackend.instance] 的 [XueHuaNaviteCacheManager] 实例。
  ///
  /// Constructs a [XueHuaNaviteCacheManager] delegating to [CacheBackend.instance].
  XueHuaNaviteCacheManager();

  /// [XueHuaNaviteCacheManager] 的全局共享单例实例。
  ///
  /// Shared singleton instance of [XueHuaNaviteCacheManager].
  static final XueHuaNaviteCacheManager instance = XueHuaNaviteCacheManager();

  final Map<String, Future<CacheFetchResult>> _inFlightDownloads =
      <String, Future<CacheFetchResult>>{};

  final Map<String, Future<void>> _stoppingDownloads = <String, Future<void>>{};

  CacheBackend get _backend => CacheBackend.instance;

  /// 将正在暂停或取消中的活跃下载移入 [_stoppingDownloads]，避免紧随其后的重下/续传误合并到旧 Future。
  ///
  /// Moves any matching in-flight download into [_stoppingDownloads] so an immediate
  /// follow-up download or resume awaits cleanup instead of coalescing onto a stopping Future.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  void _markInFlightStopping(String keyOrUrl) {
    final List<String> candidates = <String>[
      keyOrUrl,
      CacheHashUtils.sha256String(keyOrUrl),
    ];
    for (final String candidate in candidates) {
      final Future<CacheFetchResult>? active = _inFlightDownloads.remove(
        candidate,
      );
      if (active != null) {
        late final Future<void> settling;
        settling = active.then<void>((_) {}, onError: (_) {}).whenComplete(() {
          if (identical(_stoppingDownloads[candidate], settling)) {
            _stoppingDownloads.remove(candidate);
          }
        });
        _stoppingDownloads[candidate] = settling;
      }
    }
  }

  /// 计算并发 [downloadFile] 请求合并所使用的规范缓存键。
  ///
  /// Computes the canonical cache key shared by concurrent [downloadFile] calls.
  ///
  /// 与原生端键解析规则一致：优先使用非空的 `customKey`，否则取 URL 的 SHA-256 摘要。
  ///
  /// Matches the native resolver: a non-empty `customKey`, otherwise the
  /// SHA-256 of the URL. Callers that share this key observe one transfer.
  ///
  /// 参数 / Parameters:
  /// - [request]: 下载请求对象 / Download request to resolve the coalescing key for.
  ///
  /// 返回 / Returns:
  /// 解析后的规范缓存键 / The resolved canonical cache key.
  String _coalesceKey(CacheRequest request) {
    final String? custom = request.customKey?.trim();
    if (custom != null && custom.isNotEmpty) {
      return custom;
    }
    return CacheHashUtils.sha256String(request.url);
  }

  /// 实时下载进度、速率与缓存生命周期事件的广播流。
  ///
  /// Broadcast stream of real-time download progress, speed, and cache lifecycle events.
  ///
  /// 返回 / Returns:
  /// [CacheProgressEvent] 广播流 / Broadcast stream of [CacheProgressEvent].
  Stream<CacheProgressEvent> get progressStream => _backend.progressStream;

  /// 返回按指定 [keyOrUrl] 过滤后的实时进度事件流。
  ///
  /// Returns a filtered stream of [CacheProgressEvent] matching a specific [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL to filter by.
  ///
  /// 返回 / Returns:
  /// 仅包含匹配 [keyOrUrl] 事件的 [CacheProgressEvent] 流 / Filtered stream of matching [CacheProgressEvent]s.
  Stream<CacheProgressEvent> watchProgress(String keyOrUrl) {
    return progressStream.where(
      (event) => event.key == keyOrUrl || event.url == keyOrUrl,
    );
  }

  /// 配置全局缓存配额、淘汰策略、HTTP 超时、默认请求头以及分片下载与断点续传参数。
  ///
  /// Configures global cache quotas, eviction policy, HTTP timeouts, default headers,
  /// and multi-threaded chunked/resumable download parameters.
  ///
  /// 建议在应用启动阶段发起下载请求之前调用一次。
  ///
  /// Call this once during application startup before issuing download requests.
  ///
  /// 参数 / Parameters:
  /// - [config]: 全局配置对象 / Global configuration object.
  ///
  /// 返回 / Returns:
  /// 配置完成后结束的 `Future<void>` / A `Future<void>` completing once configured.
  Future<void> configure(CacheManagerConfig config) {
    return _backend.configure(config);
  }

  /// 按 [request] 拉取网络文件并返回 [CacheFetchResult]，包含 [CacheEntry]、来源 [CacheResultSource]、
  /// HTTP 状态码、总耗时以及分片/断点续传统计信息。
  ///
  /// Fetches a network file using [request] and returns a [CacheFetchResult] containing
  /// the resolved [CacheEntry], [CacheResultSource] (`cacheHit`, `revalidated`,
  /// `networkDownload`, or `staleCacheFallback`), HTTP status code, elapsed duration,
  /// and chunked/resumable transfer metrics.
  ///
  /// 解析到同一缓存键的并发调用会合并为单次底层传输，避免重复下载。
  ///
  /// Concurrent calls that resolve to the same cache key share one in-flight
  /// download. The first request's options drive that transfer; every waiter
  /// receives the same result. Native implementations apply the same coalescing,
  /// so overlapping `prefetchAll` and `CachedNetworkImage` loads do not fetch twice.
  ///
  /// 参数 / Parameters:
  /// - [request]: 下载与缓存请求配置 / Download and caching request configuration.
  ///
  /// 返回 / Returns:
  /// 包含最终条目与传输元数据的 [CacheFetchResult] / A [CacheFetchResult] with the entry and telemetry.
  Future<CacheFetchResult> downloadFile(CacheRequest request) {
    final String key = _coalesceKey(request);
    final Future<CacheFetchResult>? existing = _inFlightDownloads[key];
    if (existing != null) {
      return existing;
    }
    final Future<void>? stopping = _stoppingDownloads[key];
    late final Future<CacheFetchResult> future;
    final Future<CacheFetchResult> rawFuture = stopping != null
        ? stopping.then((_) => _backend.downloadFile(request))
        : _backend.downloadFile(request);
    future = rawFuture.whenComplete(() {
      if (identical(_inFlightDownloads[key], future)) {
        _inFlightDownloads.remove(key);
      }
    });
    _inFlightDownloads[key] = future;
    return future;
  }

  /// 便捷方法：按 [url] 拉取或命中缓存文件并直接返回 [CacheEntry]。
  ///
  /// Convenience method that fetches or retrieves a cached network file from [url]
  /// and returns its [CacheEntry].
  ///
  /// 等价于调用 [downloadFile] 并返回 `result.entry`。
  ///
  /// Equivalent to calling [downloadFile] and extracting `result.entry`.
  ///
  /// 参数 / Parameters:
  /// - [url]: 远程 HTTP/HTTPS 文件地址 / Remote HTTP or HTTPS file URL.
  /// - [customKey]: 可选自定义缓存键 / Optional custom cache key.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension override.
  /// - [headers]: 请求级 HTTP 头 / Request-specific HTTP headers.
  /// - [ttlSeconds]: 可选单文件 TTL（秒）/ Optional per-file TTL in seconds.
  /// - [forceRefresh]: 是否强制跳过新鲜缓存并重校验或重下 / Whether to force refresh.
  /// - [fallbackToCacheOnError]: 网络失败时是否回退返回过期缓存 / Whether to fall back to stale cache on error.
  /// - [pinned]: 是否置顶防止被自动淘汰 / Whether to pin this entry.
  /// - [checksumAlgorithm]: 可选文件校验和算法 / Optional checksum algorithm.
  /// - [expectedChecksum]: 期望的小写十六进制校验摘要 / Expected lowercase hex checksum digest.
  /// - [enableChunkedDownload]: 可选单请求级分片下载开关 / Optional per-request chunked download override.
  /// - [chunkDownloadThreads]: 可选单请求级分片并发线程数 / Optional per-request chunk thread count override.
  /// - [chunkSizeBytes]: 可选单请求级分片目标大小（字节）/ Optional per-request target chunk size in bytes.
  /// - [enableResumableDownload]: 可选单请求级断点续传开关 / Optional per-request resumable download override.
  ///
  /// 返回 / Returns:
  /// 解析完成后的 [CacheEntry] / The resolved [CacheEntry].
  Future<CacheEntry> getSingleFile(
    String url, {
    String? customKey,
    String? tag,
    String? fileExtension,
    Map<String, String> headers = const <String, String>{},
    int? ttlSeconds,
    bool forceRefresh = false,
    bool fallbackToCacheOnError = true,
    bool pinned = false,
    CacheChecksumAlgorithm checksumAlgorithm = CacheChecksumAlgorithm.none,
    String? expectedChecksum,
    bool? enableChunkedDownload,
    int? chunkDownloadThreads,
    int? chunkSizeBytes,
    bool? enableResumableDownload,
  }) async {
    final result = await downloadFile(
      CacheRequest(
        url: url,
        customKey: customKey,
        tag: tag,
        fileExtension: fileExtension,
        headers: headers,
        ttlSeconds: ttlSeconds,
        forceRefresh: forceRefresh,
        fallbackToCacheOnError: fallbackToCacheOnError,
        pinned: pinned,
        checksumAlgorithm: checksumAlgorithm,
        expectedChecksum: expectedChecksum,
        enableChunkedDownload: enableChunkedDownload,
        chunkDownloadThreads: chunkDownloadThreads,
        chunkSizeBytes: chunkSizeBytes,
        enableResumableDownload: enableResumableDownload,
      ),
    );
    return result.entry;
  }

  /// 在后台预取单个 [request] 并返回其 [CacheEntry]。
  ///
  /// Prefetches a single [request] in the background and returns its [CacheEntry].
  ///
  /// 参数 / Parameters:
  /// - [request]: 待预取的下载请求 / Download request to prefetch.
  ///
  /// 返回 / Returns:
  /// 预取完成后的 [CacheEntry] / The prefetched [CacheEntry].
  Future<CacheEntry> prefetch(CacheRequest request) async {
    final result = await downloadFile(request);
    return result.entry;
  }

  /// 在后台并发预取多个 [requests]。
  ///
  /// Prefetches multiple [requests] concurrently in the background.
  ///
  /// 参数 / Parameters:
  /// - [requests]: 待预取的请求列表 / List of requests to prefetch.
  ///
  /// 返回 / Returns:
  /// 成功预取的 [CacheEntry] 列表 / List of prefetched [CacheEntry] records.
  Future<List<CacheEntry>> prefetchAll(List<CacheRequest> requests) {
    if (requests.isEmpty) {
      return Future<List<CacheEntry>>.value(const <CacheEntry>[]);
    }
    return _backend.prefetchAll(requests);
  }

  /// 暂停指定缓存键或 URL 对应的进行中下载任务，并保留已完成的磁盘分片断点。
  ///
  /// Pauses an active in-flight download identified by [keyOrUrl] while
  /// preserving completed chunk checkpoints on disk for later resumption.
  ///
  /// 暂停会立即中断分片网络拉取、落盘断点元数据、发出 [CacheTransferState.paused] 事件，
  /// 并使等待中的 [downloadFile] 以 `PlatformException(code: 'PAUSED')` 结束（不触发过期缓存回退）。
  ///
  /// Pausing interrupts active chunk fetches, persists checkpoint metadata, emits
  /// [CacheTransferState.paused], and completes pending [downloadFile] futures with
  /// `PlatformException(code: 'PAUSED')` without triggering stale cache fallback.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / The cache key or original download URL.
  ///
  /// 返回 / Returns:
  /// 若找到活跃任务并成功触发暂停则返回 `true`，否则返回 `false` /
  /// `true` if an active download was found and paused; otherwise `false`.
  Future<bool> pauseDownload(String keyOrUrl) {
    _markInFlightStopping(keyOrUrl);
    return _backend.pauseDownload(keyOrUrl);
  }

  /// 恢复先前暂停或中断的下载任务；若磁盘断点不存在或已失效则平滑发起新下载。
  ///
  /// Resumes a previously paused or interrupted download; starts a fresh download
  /// seamlessly if no valid checkpoint exists on disk.
  ///
  /// 参数 / Parameters:
  /// - [request]: 下载请求参数（需与暂停任务的键或 URL 一致）/ Download request matching the paused task's key or URL.
  ///
  /// 返回 / Returns:
  /// 恢复下载完成后返回的 [CacheFetchResult] / The resulting [CacheFetchResult] once completed.
  Future<CacheFetchResult> resumeDownload(CacheRequest request) {
    return downloadFile(request);
  }

  /// 取消指定 [keyOrUrl] 对应的进行中网络下载任务。
  ///
  /// Cancels an active in-flight network download by its [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / The cache key or original download URL.
  /// - [deletePartial]: 为 `true`（默认）时彻底删除 `.partial` 与 `.partial.meta` 临时文件；为 `false` 时保留磁盘断点 /
  ///   When `true` (default), deletes `.partial` and `.partial.meta` checkpoint files; when `false`, preserves them.
  ///
  /// 返回 / Returns:
  /// 若找到活跃下载并成功取消则返回 `true`，否则返回 `false` /
  /// `true` if an active download was found and canceled; otherwise `false`.
  Future<bool> cancelDownload(String keyOrUrl, {bool deletePartial = true}) {
    _markInFlightStopping(keyOrUrl);
    return _backend.cancelDownload(keyOrUrl, deletePartial: deletePartial);
  }

  /// 列出当前所有有效（未过期）的未完成断点下载记录，按 `updatedAtMs` 倒序排列。
  ///
  /// Lists all valid (non-expired) incomplete download checkpoints ordered by `updatedAtMs` descending.
  ///
  /// 返回 / Returns:
  /// 未完成断点下载列表 / List of [CacheIncompleteDownload] records.
  Future<List<CacheIncompleteDownload>> listIncompleteDownloads() {
    return _backend.listIncompleteDownloads();
  }

  /// 清理所有非进行中的未完成断点临时文件与元数据。
  ///
  /// Clears all non-active incomplete download temporary files and checkpoint metadata.
  ///
  /// 返回 / Returns:
  /// 实际清理的断点条目数 / Number of incomplete download entries removed.
  Future<int> clearIncompleteDownloads() {
    return _backend.clearIncompleteDownloads();
  }

  /// 仅在本地缓存中按 [keyOrUrl] 查询条目，不发起网络请求。
  ///
  /// Looks up a cached entry by [keyOrUrl] without making a network request.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [ignoreExpired]: 为 `true`（默认）时，若条目已过期则返回 `null` / When `true` (default), returns `null` for expired entries.
  ///
  /// 返回 / Returns:
  /// 命中的 [CacheEntry]，不存在或已过期时返回 `null` / The cached [CacheEntry], or `null` if not found/expired.
  Future<CacheEntry?> getFileFromCache(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) {
    return _backend.getFileFromCache(keyOrUrl, ignoreExpired: ignoreExpired);
  }

  /// 按 [keyOrUrl] 读取本地缓存条目的原始二进制 [Uint8List] 内容。
  ///
  /// Reads the raw binary [Uint8List] of a cached entry by [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [ignoreExpired]: 为 `true`（默认）时忽略已过期条目 / When `true` (default), ignores expired entries.
  ///
  /// 返回 / Returns:
  /// 缓存文件的二进制字节内容，不存在时返回 `null` / Raw file bytes, or `null` if unavailable.
  Future<Uint8List?> readCacheBytes(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) {
    return _backend.readCacheBytes(keyOrUrl, ignoreExpired: ignoreExpired);
  }

  /// 检查 [keyOrUrl] 是否存在有效的本地缓存条目。
  ///
  /// Checks whether a valid cached entry currently exists for [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [ignoreExpired]: 为 `true`（默认）时过期条目返回 `false` / When `true` (default), returns `false` for expired entries.
  ///
  /// 返回 / Returns:
  /// 存在有效缓存时返回 `true`，否则返回 `false` / `true` if a valid cached entry exists; otherwise `false`.
  Future<bool> containsKey(String keyOrUrl, {bool ignoreExpired = true}) {
    return _backend.containsKey(keyOrUrl, ignoreExpired: ignoreExpired);
  }

  /// 将内存中的二进制字节 [bytes] 直接写入缓存并关联到 [key]。
  ///
  /// Stores in-memory [bytes] directly into the cache under [key].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [bytes]: 要写入的字节数组 / Byte payload to store.
  /// - [url]: 可选关联源 URL / Optional source URL.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [pinned]: 是否置顶防止自动淘汰 / Whether to pin this entry.
  ///
  /// 返回 / Returns:
  /// 写入后的 [CacheEntry] / The stored [CacheEntry].
  Future<CacheEntry> putBytes({
    required String key,
    required Uint8List bytes,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned = false,
  }) {
    return _backend.putBytes(
      key: key,
      bytes: bytes,
      url: url,
      fileExtension: fileExtension,
      mimeType: mimeType,
      tag: tag,
      ttlSeconds: ttlSeconds,
      pinned: pinned,
    );
  }

  /// 将本地文件 [sourceFilePath] 复制到受管缓存并关联到 [key]。
  ///
  /// Copies an existing local file at [sourceFilePath] into the managed cache under [key].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [sourceFilePath]: 本地源文件路径 / Absolute path to the source file.
  /// - [url]: 可选关联源 URL / Optional source URL.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [pinned]: 是否置顶防止自动淘汰 / Whether to pin this entry.
  ///
  /// 返回 / Returns:
  /// 导入后的 [CacheEntry] / The stored [CacheEntry].
  Future<CacheEntry> putFile({
    required String key,
    required String sourceFilePath,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned = false,
  }) {
    return _backend.putFile(
      key: key,
      sourceFilePath: sourceFilePath,
      url: url,
      fileExtension: fileExtension,
      mimeType: mimeType,
      tag: tag,
      ttlSeconds: ttlSeconds,
      pinned: pinned,
    );
  }

  /// 设置或清除已有缓存条目 [keyOrUrl] 的置顶保护标记。
  ///
  /// Sets or clears the `pinned` flag on an existing cache entry identified by [keyOrUrl].
  ///
  /// 置顶条目在自动配额淘汰（`LRU`、`LFU`、`FIFO`）时会被跳过。
  ///
  /// Pinned entries are skipped during automatic quota eviction (`LRU`, `LFU`, `FIFO`).
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [pinned]: 目标置顶状态 / Target pinned flag.
  ///
  /// 返回 / Returns:
  /// 条目存在且更新成功返回 `true`，否则返回 `false` / `true` if updated; otherwise `false`.
  Future<bool> setPinned(String keyOrUrl, {required bool pinned}) {
    return _backend.setPinned(keyOrUrl, pinned: pinned);
  }

  /// 按 [keyOrUrl] 删除单个缓存文件及其元数据索引。
  ///
  /// Removes a single cached file and its metadata entry by [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  ///
  /// 返回 / Returns:
  /// 若删除了条目则返回 `true`，否则返回 `false` / `true` if removed; otherwise `false`.
  Future<bool> removeFile(String keyOrUrl) {
    return _backend.removeFile(keyOrUrl);
  }

  /// 删除指定分组标签 [tag] 下的所有缓存条目并返回删除数量。
  ///
  /// Removes all cached entries assigned to [tag] and returns the number of removed files.
  ///
  /// 参数 / Parameters:
  /// - [tag]: 分组标签名 / Category tag name.
  ///
  /// 返回 / Returns:
  /// 实际删除的文件数量 / Number of removed files.
  Future<int> removeByTag(String tag) {
    return _backend.removeByTag(tag);
  }

  /// 清理所有已过期的缓存条目及过期未完成断点，并返回清理的缓存文件数。
  ///
  /// Purges all expired entries and expired incomplete checkpoints from the cache and returns the count of removed files.
  ///
  /// 返回 / Returns:
  /// 被清理的缓存文件数量 / Count of removed cache files.
  Future<int> removeExpired() {
    return _backend.removeExpired();
  }

  /// 按当前淘汰策略裁剪缓存，直到总大小小于等于 [maxBytes]。
  ///
  /// Trims the cache using the configured eviction policy until total size is at or below [maxBytes].
  ///
  /// 参数 / Parameters:
  /// - [maxBytes]: 目标最大缓存字节数 / Target maximum cache size in bytes.
  ///
  /// 返回 / Returns:
  /// 被淘汰的条目数量 / Number of evicted entries.
  Future<int> trimToSize(int maxBytes) {
    return _backend.trimToSize(maxBytes);
  }

  /// 清空缓存中的所有条目；将 [includePinned] 设为 `false` 可保留置顶条目。
  ///
  /// Clears all entries in the cache. Set [includePinned] to `false` to preserve pinned entries.
  ///
  /// 参数 / Parameters:
  /// - [includePinned]: 是否同时清理置顶条目，默认 `true` / Whether to also clear pinned entries (default `true`).
  ///
  /// 返回 / Returns:
  /// 实际删除的条目数量 / Number of cleared entries.
  Future<int> clearAll({bool includePinned = true}) {
    return _backend.clearAll(includePinned: includePinned);
  }

  /// 列出缓存索引中当前跟踪的所有条目。
  ///
  /// Lists all entries currently tracked in the cache index.
  ///
  /// 参数 / Parameters:
  /// - [tag]: 可选分组标签过滤条件 / Optional tag filter.
  /// - [includeExpired]: 是否包含已过期条目，默认 `true` / Whether to include expired entries (default `true`).
  ///
  /// 返回 / Returns:
  /// 满足过滤条件的 [CacheEntry] 列表 / Matching list of [CacheEntry] records.
  Future<List<CacheEntry>> listEntries({
    String? tag,
    bool includeExpired = true,
  }) {
    return _backend.listEntries(tag: tag, includeExpired: includeExpired);
  }

  /// 获取实时缓存指标（总字节数、命中/未命中次数、淘汰次数与分标签统计）。
  ///
  /// Retrieves live cache metrics including total bytes, hit/miss ratios, and per-tag breakdown.
  ///
  /// 返回 / Returns:
  /// 实时 [CacheStats] 统计快照 / Live [CacheStats] snapshot.
  Future<CacheStats> getStats() {
    return _backend.getStats();
  }

  /// 查询当前平台的缓存能力与底层存储引擎详情。
  ///
  /// Queries platform-specific caching capabilities and underlying storage details.
  ///
  /// 返回 / Returns:
  /// 平台能力描述对象 [CachePlatformCapabilities] / Host [CachePlatformCapabilities].
  Future<CachePlatformCapabilities> getCapabilities() {
    return _backend.getCapabilities();
  }
}
