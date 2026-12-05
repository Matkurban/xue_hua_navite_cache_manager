import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;

import 'cache_backend.dart';
import 'cache_models.dart';
import 'pigeon/cache_messages.g.dart';

/// 基于 Pigeon 的 [CacheBackend] 原生端实现。
///
/// Pigeon-backed implementation of [CacheBackend].
///
/// 在 Android 与 Apple（iOS/macOS）平台使用生成的 JNI/FFI 原生互操作通道，
/// 在 Windows 与 Linux 平台使用生成的 Pigeon BinaryMessenger 通道。
///
/// Uses generated FFI (iOS/macOS) and JNI (Android) native interop when running
/// on Apple or Android platforms, and generated Pigeon BinaryMessenger channels
/// on Windows and Linux.
class PigeonCacheBackend implements CacheBackend {
  /// 创建一个 [PigeonCacheBackend] 实例。
  ///
  /// Creates a [PigeonCacheBackend].
  ///
  /// 参数 / Parameters:
  /// - [hostApi]: 仅供单元测试注入的自定义 [CacheHostApi]，避免初始化原生互操作 / Optional [CacheHostApi] override for unit tests.
  /// - [registerFlutterApi]: 是否自动注册 [CacheProgressFlutterApi] 进度回调，默认 `true` / Whether to register [CacheProgressFlutterApi] automatically (default `true`).
  PigeonCacheBackend({
    @visibleForTesting CacheHostApi? hostApi,
    @visibleForTesting bool registerFlutterApi = true,
  }) : _overrideHostApi = hostApi,
       _shouldRegisterFlutterApi = registerFlutterApi;

  final CacheHostApi? _overrideHostApi;
  final bool _shouldRegisterFlutterApi;

  bool _progressApiRegistered = false;

  late final CacheHostApi _api = _overrideHostApi ?? _createHostApi();

  late final StreamController<CacheProgressEvent> _progressController =
      StreamController<CacheProgressEvent>.broadcast(
        onListen: _ensureProgressApiRegistered,
      );

  static bool get _usesNativeInterop =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  static bool _isMissingNativeInteropHost(Object error) {
    final String typeName = error.runtimeType.toString();
    return error is UnsupportedError ||
        typeName.contains('FailedToLoadClass') ||
        typeName.contains('FailedToLoadProtocol');
  }

  static CacheHostApi _createHostApi() {
    if (_usesNativeInterop) {
      try {
        return CacheHostApi.createWithNativeInteropApi();
      } catch (error) {
        if (_isMissingNativeInteropHost(error)) {
          return CacheHostApi();
        }
        rethrow;
      }
    }
    return CacheHostApi();
  }

  void _ensureProgressApiRegistered() {
    if (!_shouldRegisterFlutterApi || _progressApiRegistered) {
      return;
    }
    final CacheHostApi _ = _api;
    try {
      CacheProgressFlutterApi.setUp(
        _ProgressFlutterApiHandler(_progressController),
      );
      _progressApiRegistered = true;
    } catch (error) {
      if (_isMissingNativeInteropHost(error)) {
        _progressApiRegistered = true;
        return;
      }
      rethrow;
    }
  }

  /// 实时下载进度与生命周期事件广播流。
  ///
  /// Broadcast stream of real-time download progress and lifecycle events.
  @override
  Stream<CacheProgressEvent> get progressStream {
    _ensureProgressApiRegistered();
    return _progressController.stream;
  }

  /// 将全局缓存配置通过 Pigeon 下发至宿主原生引擎。
  ///
  /// Sends global cache configuration to the native host via Pigeon.
  ///
  /// 参数 / Parameters:
  /// - [config]: 全局缓存配置对象 / Global cache manager configuration.
  @override
  Future<void> configure(CacheManagerConfig config) {
    _ensureProgressApiRegistered();
    return _api.configure(_toWireConfig(config));
  }

  /// 发起网络文件下载或缓存拉取并返回映射后的 [CacheFetchResult]。
  ///
  /// Executes a download or cache lookup on the native host and returns a mapped [CacheFetchResult].
  ///
  /// 参数 / Parameters:
  /// - [request]: 下载请求参数 / Download request parameters.
  ///
  /// 返回 / Returns:
  /// 缓存拉取结果 [CacheFetchResult] / Resolved [CacheFetchResult].
  @override
  Future<CacheFetchResult> downloadFile(CacheRequest request) async {
    _ensureProgressApiRegistered();
    final WireCacheFetchResult result = await _api.downloadFile(
      _toWireRequest(request),
    );
    return _fromWireFetchResult(result);
  }

  /// 批量预取多个网络文件并返回成功缓存的条目列表。
  ///
  /// Batch prefetches multiple requests on the native host.
  ///
  /// 参数 / Parameters:
  /// - [requests]: 预取请求列表 / List of requests to prefetch.
  ///
  /// 返回 / Returns:
  /// 成功缓存的 [CacheEntry] 列表 / List of cached [CacheEntry] objects.
  @override
  Future<List<CacheEntry>> prefetchAll(List<CacheRequest> requests) async {
    _ensureProgressApiRegistered();
    final List<WireCacheEntry> entries = await _api.prefetchAll(
      requests.map(_toWireRequest).toList(growable: false),
    );
    return entries.map(_fromWireEntry).toList(growable: false);
  }

  /// 暂停进行中的下载任务并保留磁盘断点。
  ///
  /// Pauses an active download while preserving its disk checkpoint.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  ///
  /// 返回 / Returns:
  /// 若找到进行中任务并触发暂停返回 `true` / `true` if an in-flight task was paused.
  @override
  Future<bool> pauseDownload(String keyOrUrl) {
    _ensureProgressApiRegistered();
    return _api.pauseDownload(keyOrUrl);
  }

  /// 取消进行中的下载任务，并按 [deletePartial] 决定是否删除临时断点文件。
  ///
  /// Cancels an active download and optionally removes partial checkpoint files.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [deletePartial]: 是否删除 `.partial` 与 `.partial.meta` / Whether to delete partial files.
  ///
  /// 返回 / Returns:
  /// 若找到进行中任务并取消返回 `true` / `true` if an active task was canceled.
  @override
  Future<bool> cancelDownload(String keyOrUrl, {bool deletePartial = true}) {
    _ensureProgressApiRegistered();
    return _api.cancelDownload(keyOrUrl, deletePartial);
  }

  /// 列出宿主磁盘上所有未过期的未完成断点下载记录。
  ///
  /// Lists all non-expired incomplete download checkpoints on the native host.
  ///
  /// 返回 / Returns:
  /// 按更新时间倒序排列的 [CacheIncompleteDownload] 列表 / List of [CacheIncompleteDownload] items.
  @override
  Future<List<CacheIncompleteDownload>> listIncompleteDownloads() async {
    final List<WireCacheIncompleteDownload> items = await _api
        .listIncompleteDownloads();
    return items.map(_fromWireIncompleteDownload).toList(growable: false);
  }

  /// 清理宿主磁盘上所有非进行中的未完成断点临时文件。
  ///
  /// Clears all non-active incomplete download checkpoints on disk.
  ///
  /// 返回 / Returns:
  /// 已清理的断点条目数量 / Number of removed checkpoints.
  @override
  Future<int> clearIncompleteDownloads() {
    return _api.clearIncompleteDownloads();
  }

  /// 离线查询缓存条目元数据而不触发网络请求。
  ///
  /// Looks up cached metadata offline without triggering network requests.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [ignoreExpired]: 是否忽略过期条目 / Whether to ignore expired entries.
  ///
  /// 返回 / Returns:
  /// 命中时返回 [CacheEntry]，否则返回 `null` / Matching [CacheEntry] or `null`.
  @override
  Future<CacheEntry?> getFileFromCache(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async {
    final WireCacheEntry? entry = await _api.getFileFromCache(
      keyOrUrl,
      ignoreExpired,
    );
    return entry == null ? null : _fromWireEntry(entry);
  }

  /// 读取已缓存文件的原始字节数组。
  ///
  /// Reads the raw bytes of a cached file from the native host.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [ignoreExpired]: 是否忽略过期条目 / Whether to ignore expired entries.
  ///
  /// 返回 / Returns:
  /// 命中时返回字节数组，否则返回 `null` / Cached [Uint8List] or `null`.
  @override
  Future<Uint8List?> readCacheBytes(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) {
    return _api.readCacheBytes(keyOrUrl, ignoreExpired);
  }

  /// 检查指定键或 URL 是否存在于本地缓存中。
  ///
  /// Checks whether [keyOrUrl] exists in the native cache store.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [ignoreExpired]: 是否忽略过期条目 / Whether to ignore expired entries.
  ///
  /// 返回 / Returns:
  /// 存在且有效时返回 `true` / `true` if present and valid.
  @override
  Future<bool> containsKey(String keyOrUrl, {bool ignoreExpired = true}) {
    return _api.containsKey(keyOrUrl, ignoreExpired);
  }

  /// 将内存字节数组写入原生磁盘缓存。
  ///
  /// Persists in-memory bytes into the native disk cache.
  ///
  /// 参数 / Parameters:
  /// - [key]: 唯一缓存键 / Unique cache key.
  /// - [bytes]: 原始字节数据 / Raw bytes to persist.
  /// - [url]: 可选关联 URL / Optional source URL.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [pinned]: 是否置顶保护 / Whether to pin the entry.
  ///
  /// 返回 / Returns:
  /// 写入后的 [CacheEntry] / Stored [CacheEntry].
  @override
  Future<CacheEntry> putBytes({
    required String key,
    required Uint8List bytes,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned = false,
  }) async {
    final WireCacheEntry entry = await _api.putBytes(
      key,
      bytes,
      url,
      fileExtension,
      mimeType,
      tag,
      ttlSeconds,
      pinned,
    );
    return _fromWireEntry(entry);
  }

  /// 将本地已有文件复制并注册到原生磁盘缓存。
  ///
  /// Copies an existing local file into the native managed disk cache.
  ///
  /// 参数 / Parameters:
  /// - [key]: 唯一缓存键 / Unique cache key.
  /// - [sourceFilePath]: 源文件绝对路径 / Absolute source file path.
  /// - [url]: 可选关联 URL / Optional source URL.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [pinned]: 是否置顶保护 / Whether to pin the entry.
  ///
  /// 返回 / Returns:
  /// 写入后的 [CacheEntry] / Stored [CacheEntry].
  @override
  Future<CacheEntry> putFile({
    required String key,
    required String sourceFilePath,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned = false,
  }) async {
    final WireCacheEntry entry = await _api.putFile(
      key,
      sourceFilePath,
      url,
      fileExtension,
      mimeType,
      tag,
      ttlSeconds,
      pinned,
    );
    return _fromWireEntry(entry);
  }

  /// 设置或取消指定缓存条目的置顶保护状态。
  ///
  /// Sets or clears the pinned status for [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [pinned]: 目标置顶状态 / Target pinned state.
  ///
  /// 返回 / Returns:
  /// 条目存在且更新成功返回 `true` / `true` if updated.
  @override
  Future<bool> setPinned(String keyOrUrl, {required bool pinned}) {
    return _api.setPinned(keyOrUrl, pinned);
  }

  /// 删除单个缓存条目及其本地磁盘文件。
  ///
  /// Deletes a single cache entry and its underlying disk file.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  ///
  /// 返回 / Returns:
  /// 成功移除返回 `true` / `true` if removed.
  @override
  Future<bool> removeFile(String keyOrUrl) {
    return _api.removeFile(keyOrUrl);
  }

  /// 按分组标签批量删除缓存条目。
  ///
  /// Deletes all cache entries matching [tag].
  ///
  /// 参数 / Parameters:
  /// - [tag]: 分组标签 / Category tag.
  ///
  /// 返回 / Returns:
  /// 已删除条目数量 / Number of removed entries.
  @override
  Future<int> removeByTag(String tag) {
    return _api.removeByTag(tag);
  }

  /// 清理所有已过期的非置顶缓存条目。
  ///
  /// Removes all expired unpinned cache entries.
  ///
  /// 返回 / Returns:
  /// 已清理的过期条目数量 / Number of removed expired entries.
  @override
  Future<int> removeExpired() {
    return _api.removeExpired();
  }

  /// 按当前淘汰策略将缓存总大小裁剪至 [maxBytes] 以内。
  ///
  /// Trims the cache store down to at most [maxBytes] bytes.
  ///
  /// 参数 / Parameters:
  /// - [maxBytes]: 目标最大字节数 / Target maximum byte budget.
  ///
  /// 返回 / Returns:
  /// 被淘汰条目数量 / Number of evicted entries.
  @override
  Future<int> trimToSize(int maxBytes) {
    return _api.trimToSize(maxBytes);
  }

  /// 清空缓存条目，可通过 [includePinned] 控制是否同时删除置顶条目。
  ///
  /// Clears cached entries, optionally preserving pinned entries.
  ///
  /// 参数 / Parameters:
  /// - [includePinned]: 是否清除置顶条目 / Whether to include pinned entries.
  ///
  /// 返回 / Returns:
  /// 已删除条目数量 / Number of removed entries.
  @override
  Future<int> clearAll({bool includePinned = true}) {
    return _api.clearAll(includePinned);
  }

  /// 列出符合筛选条件的缓存条目列表。
  ///
  /// Lists cached entries filtered by [tag] and [includeExpired].
  ///
  /// 参数 / Parameters:
  /// - [tag]: 可选分组标签过滤 / Optional category tag filter.
  /// - [includeExpired]: 是否包含已过期条目 / Whether to include expired entries.
  ///
  /// 返回 / Returns:
  /// 缓存条目列表 / List of matching [CacheEntry] objects.
  @override
  Future<List<CacheEntry>> listEntries({
    String? tag,
    bool includeExpired = true,
  }) async {
    final List<WireCacheEntry> entries = await _api.listEntries(
      tag,
      includeExpired,
    );
    return entries.map(_fromWireEntry).toList(growable: false);
  }

  /// 获取原生缓存存储的聚合统计信息。
  ///
  /// Returns aggregated cache statistics from the native host.
  ///
  /// 返回 / Returns:
  /// 缓存统计对象 [CacheStats] / Aggregated [CacheStats].
  @override
  Future<CacheStats> getStats() async {
    return _fromWireStats(await _api.getStats());
  }

  /// 获取当前宿主平台的缓存能力描述。
  ///
  /// Returns capability metadata from the native host platform.
  ///
  /// 返回 / Returns:
  /// 平台能力对象 [CachePlatformCapabilities] / Platform capabilities descriptor.
  @override
  Future<CachePlatformCapabilities> getCapabilities() async {
    return _fromWireCapabilities(await _api.getCapabilities());
  }

  static WireCacheManagerConfig _toWireConfig(CacheManagerConfig config) {
    return WireCacheManagerConfig(
      maxDiskCacheBytes: config.maxDiskCacheBytes,
      maxEntries: config.maxEntries,
      defaultTtlSeconds: config.defaultTtlSeconds,
      evictionPolicy: _toWireEvictionPolicy(config.evictionPolicy),
      cacheSubdirectory: config.cacheSubdirectory,
      maxConcurrentDownloads: config.maxConcurrentDownloads,
      connectTimeoutMs: config.connectTimeoutMs,
      readTimeoutMs: config.readTimeoutMs,
      defaultHeaders: Map<String, String>.from(config.defaultHeaders),
      respectHttpCacheHeaders: config.respectHttpCacheHeaders,
      autoTrimOnWrite: config.autoTrimOnWrite,
      enableChunkedDownload: config.enableChunkedDownload,
      chunkDownloadThreads: config.chunkDownloadThreads,
      minChunkedDownloadBytes: config.minChunkedDownloadBytes,
      chunkSizeBytes: config.chunkSizeBytes,
      enableResumableDownload: config.enableResumableDownload,
      maxChunkRetries: config.maxChunkRetries,
      chunkRetryDelayMs: config.chunkRetryDelayMs,
      incompleteDownloadTtlSeconds: config.incompleteDownloadTtlSeconds,
      maxTotalDownloadConnections: config.maxTotalDownloadConnections,
    );
  }

  static WireCacheRequest _toWireRequest(CacheRequest request) {
    return WireCacheRequest(
      url: request.url,
      customKey: request.customKey,
      tag: request.tag,
      fileExtension: request.fileExtension,
      headers: Map<String, String>.from(request.headers),
      ttlSeconds: request.ttlSeconds,
      forceRefresh: request.forceRefresh,
      fallbackToCacheOnError: request.fallbackToCacheOnError,
      pinned: request.pinned,
      checksumAlgorithm: _toWireChecksumAlgorithm(request.checksumAlgorithm),
      expectedChecksum: request.expectedChecksum,
      enableChunkedDownload: request.enableChunkedDownload,
      chunkDownloadThreads: request.chunkDownloadThreads,
      chunkSizeBytes: request.chunkSizeBytes,
      enableResumableDownload: request.enableResumableDownload,
    );
  }

  static WireCacheEvictionPolicy _toWireEvictionPolicy(
    CacheEvictionPolicy policy,
  ) {
    return switch (policy) {
      CacheEvictionPolicy.lru => WireCacheEvictionPolicy.lru,
      CacheEvictionPolicy.lfu => WireCacheEvictionPolicy.lfu,
      CacheEvictionPolicy.fifo => WireCacheEvictionPolicy.fifo,
      CacheEvictionPolicy.ttlOnly => WireCacheEvictionPolicy.ttlOnly,
    };
  }

  static WireCacheChecksumAlgorithm _toWireChecksumAlgorithm(
    CacheChecksumAlgorithm algorithm,
  ) {
    return switch (algorithm) {
      CacheChecksumAlgorithm.none => WireCacheChecksumAlgorithm.none,
      CacheChecksumAlgorithm.md5 => WireCacheChecksumAlgorithm.md5,
      CacheChecksumAlgorithm.sha256 => WireCacheChecksumAlgorithm.sha256,
    };
  }

  static CacheChecksumAlgorithm _fromWireChecksumAlgorithm(
    WireCacheChecksumAlgorithm algorithm,
  ) {
    return switch (algorithm) {
      WireCacheChecksumAlgorithm.none => CacheChecksumAlgorithm.none,
      WireCacheChecksumAlgorithm.md5 => CacheChecksumAlgorithm.md5,
      WireCacheChecksumAlgorithm.sha256 => CacheChecksumAlgorithm.sha256,
    };
  }

  static CacheResultSource _fromWireResultSource(WireCacheResultSource source) {
    return switch (source) {
      WireCacheResultSource.cacheHit => CacheResultSource.cacheHit,
      WireCacheResultSource.revalidated => CacheResultSource.revalidated,
      WireCacheResultSource.networkDownload =>
        CacheResultSource.networkDownload,
      WireCacheResultSource.staleCacheFallback =>
        CacheResultSource.staleCacheFallback,
    };
  }

  static CacheTransferState _fromWireTransferState(
    WireCacheTransferState state,
  ) {
    return switch (state) {
      WireCacheTransferState.started => CacheTransferState.started,
      WireCacheTransferState.inProgress => CacheTransferState.inProgress,
      WireCacheTransferState.cacheHit => CacheTransferState.cacheHit,
      WireCacheTransferState.completed => CacheTransferState.completed,
      WireCacheTransferState.paused => CacheTransferState.paused,
      WireCacheTransferState.canceled => CacheTransferState.canceled,
      WireCacheTransferState.failed => CacheTransferState.failed,
    };
  }

  static CacheEntry _fromWireEntry(WireCacheEntry entry) {
    return CacheEntry(
      key: entry.key,
      url: entry.url,
      filePath: entry.filePath,
      sizeBytes: entry.sizeBytes,
      createdAtMs: entry.createdAtMs,
      lastAccessedAtMs: entry.lastAccessedAtMs,
      expiresAtMs: entry.expiresAtMs,
      hitCount: entry.hitCount,
      tag: entry.tag,
      mimeType: entry.mimeType,
      eTag: entry.eTag,
      lastModified: entry.lastModified,
      checksum: entry.checksum,
      checksumAlgorithm: _fromWireChecksumAlgorithm(entry.checksumAlgorithm),
      pinned: entry.pinned,
    );
  }

  static CacheFetchResult _fromWireFetchResult(WireCacheFetchResult result) {
    final WireCacheEntry? entry = result.entry;
    if (entry == null) {
      throw StateError('WireCacheFetchResult.entry was unexpectedly null');
    }
    return CacheFetchResult(
      entry: _fromWireEntry(entry),
      source: _fromWireResultSource(result.source),
      httpStatusCode: result.httpStatusCode,
      elapsedMs: result.elapsedMs,
      usedChunkedDownload: result.usedChunkedDownload,
      resumedFromPartial: result.resumedFromPartial,
      chunkCount: result.chunkCount,
      threadsUsed: result.threadsUsed,
    );
  }

  static CacheIncompleteDownload _fromWireIncompleteDownload(
    WireCacheIncompleteDownload item,
  ) {
    return CacheIncompleteDownload(
      key: item.key,
      url: item.url,
      totalBytes: item.totalBytes,
      downloadedBytes: item.downloadedBytes,
      totalChunks: item.totalChunks,
      completedChunks: item.completedChunks,
      eTag: item.eTag,
      lastModified: item.lastModified,
      updatedAtMs: item.updatedAtMs,
      expiresAtMs: item.expiresAtMs,
    );
  }

  static CacheStats _fromWireStats(WireCacheStats stats) {
    return CacheStats(
      totalEntries: stats.totalEntries,
      totalBytes: stats.totalBytes,
      expiredEntries: stats.expiredEntries,
      pinnedEntries: stats.pinnedEntries,
      maxDiskCacheBytes: stats.maxDiskCacheBytes,
      cacheDirectoryPath: stats.cacheDirectoryPath,
      hitCount: stats.hitCount,
      missCount: stats.missCount,
      evictionCount: stats.evictionCount,
      bytesByTag: Map<String, int>.from(stats.bytesByTag),
    );
  }

  static CachePlatformCapabilities _fromWireCapabilities(
    WireCachePlatformCapabilities capabilities,
  ) {
    return CachePlatformCapabilities(
      platformName: capabilities.platformName,
      supportsFileSystemPaths: capabilities.supportsFileSystemPaths,
      supportsConditionalHttpRevalidation:
          capabilities.supportsConditionalHttpRevalidation,
      supportsNativeCryptoHash: capabilities.supportsNativeCryptoHash,
      supportsLowDiskSpaceNotifications:
          capabilities.supportsLowDiskSpaceNotifications,
      storageMechanism: capabilities.storageMechanism,
      defaultCacheRootPath: capabilities.defaultCacheRootPath,
      supportsChunkedDownload: capabilities.supportsChunkedDownload,
      supportsResumableDownload: capabilities.supportsResumableDownload,
    );
  }

  /// 将 Pigeon 传输层进度事件 [WireCacheProgressEvent] 转换为公开的 [CacheProgressEvent]。
  ///
  /// Converts a Pigeon wire progress payload to a public [CacheProgressEvent].
  ///
  /// 参数 / Parameters:
  /// - [event]: 传输层进度消息对象 / Wire progress event payload.
  ///
  /// 返回 / Returns:
  /// 公开的 [CacheProgressEvent] 实例 / Public [CacheProgressEvent] instance.
  static CacheProgressEvent fromWireProgressEvent(
    WireCacheProgressEvent event,
  ) {
    return CacheProgressEvent(
      key: event.key,
      url: event.url,
      state: _fromWireTransferState(event.state),
      bytesReceived: event.bytesReceived,
      totalBytes: event.totalBytes,
      filePath: event.filePath,
      errorMessage: event.errorMessage,
      speedBytesPerSecond: event.speedBytesPerSecond,
      activeThreads: event.activeThreads,
      completedChunks: event.completedChunks,
      totalChunks: event.totalChunks,
      isChunked: event.isChunked,
      isResumed: event.isResumed,
    );
  }
}

/// 接收原生端通过 [CacheProgressFlutterApi] 推送的进度事件并转发至 Dart 广播流的内部处理器。
///
/// Internal handler implementing [CacheProgressFlutterApi] to forward native
/// progress events into Dart's broadcast [StreamController].
final class _ProgressFlutterApiHandler implements CacheProgressFlutterApi {
  /// 构造内部进度事件处理器。
  ///
  /// Constructs the internal progress event handler.
  ///
  /// 参数 / Parameters:
  /// - [_controller]: 目标广播流控制器 / Target broadcast stream controller.
  _ProgressFlutterApiHandler(this._controller);

  final StreamController<CacheProgressEvent> _controller;

  /// 接收并转换原生进度事件后投递至广播流。
  ///
  /// Converts an incoming wire progress event and adds it to the broadcast stream.
  ///
  /// 参数 / Parameters:
  /// - [event]: 原生端推送的进度消息 / Incoming wire progress event.
  @override
  Future<void> onProgress(WireCacheProgressEvent event) async {
    if (!_controller.isClosed) {
      _controller.add(PigeonCacheBackend.fromWireProgressEvent(event));
    }
  }
}
