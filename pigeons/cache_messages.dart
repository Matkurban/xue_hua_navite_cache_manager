// ignore_for_file: depend_on_referenced_packages

import 'package:pigeon/pigeon.dart';

/// Pigeon 跨平台协议定义文件，生成 Dart、Android (JNI)、iOS/macOS (FFI)、
/// Windows (C++) 与 Linux (GObject) 通信代码。
///
/// Pigeon cross-platform schema defining wire models and host/Flutter APIs for
/// Dart, Android (JNI), iOS/macOS (FFI), Windows (C++), and Linux (GObject).
@ConfigurePigeon(
  PigeonOptions(
    appDirectory: 'example',
    configDirectory: '.',
    dartOut: 'lib/src/pigeon/cache_messages.g.dart',
    dartOptions: DartOptions(),
    kotlinOut:
        'android/src/main/kotlin/com/kurban/xue_hua_navite_cache_manager/CacheMessages.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.kurban.xue_hua_navite_cache_manager',
      useJni: true,
    ),
    swiftOut:
        'ios/xue_hua_navite_cache_manager/Sources/xue_hua_navite_cache_manager/CacheMessages.g.swift',
    swiftOptions: SwiftOptions(
      useFfi: true,
      ffiModuleName: 'xue_hua_navite_cache_manager',
    ),
    cppHeaderOut: 'windows/messages.g.h',
    cppSourceOut: 'windows/messages.g.cpp',
    cppOptions: CppOptions(namespace: 'xue_hua_navite_cache_manager'),
    gobjectHeaderOut: 'linux/messages.g.h',
    gobjectSourceOut: 'linux/messages.g.cc',
    gobjectOptions: GObjectOptions(module: 'XueHuaCache'),
  ),
)
/// 传输层校验和算法枚举。
///
/// Wire enum for file integrity checksum algorithms.
enum WireCacheChecksumAlgorithm {
  /// 不执行校验和验证 / No checksum verification.
  none,

  /// MD5 摘要校验 / 128-bit MD5 digest verification.
  md5,

  /// SHA-256 摘要校验 / 256-bit SHA-256 digest verification.
  sha256,
}

/// 传输层缓存淘汰策略枚举。
///
/// Wire enum for disk cache eviction policies.
enum WireCacheEvictionPolicy {
  /// 最近最少使用 / Least Recently Used.
  lru,

  /// 最少使用频率 / Least Frequently Used.
  lfu,

  /// 先进先出 / First In, First Out.
  fifo,

  /// 仅清理过期条目 / Evict expired entries only.
  ttlOnly,
}

/// 传输层缓存拉取结果来源枚举。
///
/// Wire enum describing the origin of a resolved cache fetch result.
enum WireCacheResultSource {
  /// 本地缓存直接命中 / Direct local cache hit.
  cacheHit,

  /// HTTP 304 条件重校验命中 / Revalidated via HTTP 304 Not Modified.
  revalidated,

  /// 全新网络下载 / Fresh network download.
  networkDownload,

  /// 网络失败后回退过期缓存 / Fallback to stale cache after network error.
  staleCacheFallback,
}

/// 传输层下载进度事件状态枚举。
///
/// Wire enum describing the lifecycle state of a download progress event.
enum WireCacheTransferState {
  /// 已启动 / Download started.
  started,

  /// 传输进行中 / Download in progress.
  inProgress,

  /// 缓存命中或 304 重校验完成 / Cache hit or 304 revalidated.
  cacheHit,

  /// 下载并提交完成 / Download completed and committed.
  completed,

  /// 已暂停并保留断点 / Download paused with checkpoint preserved.
  paused,

  /// 已取消 / Download canceled.
  canceled,

  /// 下载或校验失败 / Download or checksum verification failed.
  failed,
}

/// 传输层全局缓存配置消息。
///
/// Wire message carrying global cache manager configuration.
class WireCacheManagerConfig {
  /// 构造 [WireCacheManagerConfig]。
  ///
  /// Constructs a [WireCacheManagerConfig].
  ///
  /// 参数 / Parameters:
  /// - [maxDiskCacheBytes]: 磁盘最大缓存字节配额 / Maximum disk cache bytes.
  /// - [maxEntries]: 最大缓存条目数 / Maximum cached entries.
  /// - [defaultTtlSeconds]: 默认过期时长（秒）/ Default TTL in seconds.
  /// - [evictionPolicy]: 淘汰策略 / Eviction policy.
  /// - [cacheSubdirectory]: 缓存子目录名 / Cache subdirectory name.
  /// - [maxConcurrentDownloads]: 最大并发文件下载数 / Max concurrent file downloads.
  /// - [connectTimeoutMs]: HTTP 连接超时（毫秒）/ HTTP connect timeout in ms.
  /// - [readTimeoutMs]: HTTP 读取超时（毫秒）/ HTTP read timeout in ms.
  /// - [defaultHeaders]: 默认 HTTP 请求头 / Default HTTP headers.
  /// - [respectHttpCacheHeaders]: 是否遵循 HTTP 缓存头 / Whether to respect HTTP cache headers.
  /// - [autoTrimOnWrite]: 写入后是否自动裁剪 / Whether to auto-trim on write.
  /// - [enableChunkedDownload]: 是否默认启用多线程分片下载 / Whether to enable chunked download by default.
  /// - [chunkDownloadThreads]: 单文件分片并发线程数 / Concurrent threads per chunked download.
  /// - [minChunkedDownloadBytes]: 启用分片下载的最小文件体积阈值 / Minimum file size threshold for chunked download.
  /// - [chunkSizeBytes]: 单个分片目标字节数 / Target chunk size in bytes.
  /// - [enableResumableDownload]: 是否启用磁盘断点续传 / Whether to enable resumable checkpoints.
  /// - [maxChunkRetries]: 单分片最大重试次数 / Max retries per chunk.
  /// - [chunkRetryDelayMs]: 分片重试基础延迟（毫秒）/ Base chunk retry delay in ms.
  /// - [incompleteDownloadTtlSeconds]: 未完成断点保留时长（秒）/ Incomplete checkpoint TTL in seconds.
  /// - [maxTotalDownloadConnections]: 全局活跃下载/分片连接总数上限 / Global max active download/chunk connections.
  WireCacheManagerConfig({
    required this.maxDiskCacheBytes,
    required this.maxEntries,
    required this.defaultTtlSeconds,
    required this.evictionPolicy,
    required this.cacheSubdirectory,
    required this.maxConcurrentDownloads,
    required this.connectTimeoutMs,
    required this.readTimeoutMs,
    required this.defaultHeaders,
    required this.respectHttpCacheHeaders,
    required this.autoTrimOnWrite,
    required this.enableChunkedDownload,
    required this.chunkDownloadThreads,
    required this.minChunkedDownloadBytes,
    required this.chunkSizeBytes,
    required this.enableResumableDownload,
    required this.maxChunkRetries,
    required this.chunkRetryDelayMs,
    required this.incompleteDownloadTtlSeconds,
    required this.maxTotalDownloadConnections,
  });

  /// 最大磁盘缓存字节数 / Maximum disk cache bytes.
  int maxDiskCacheBytes;

  /// 最大缓存条目数 / Maximum cached entries.
  int maxEntries;

  /// 默认 TTL（秒）/ Default TTL in seconds.
  int defaultTtlSeconds;

  /// 淘汰策略 / Eviction policy.
  WireCacheEvictionPolicy evictionPolicy;

  /// 缓存子目录名 / Cache subdirectory name.
  String cacheSubdirectory;

  /// 最大并发文件下载数 / Maximum concurrent file downloads.
  int maxConcurrentDownloads;

  /// 连接超时（毫秒）/ Connect timeout in ms.
  int connectTimeoutMs;

  /// 读取超时（毫秒）/ Read timeout in ms.
  int readTimeoutMs;

  /// 默认请求头 / Default HTTP headers.
  Map<String, String> defaultHeaders;

  /// 是否遵循 HTTP 缓存头 / Whether to respect HTTP cache headers.
  bool respectHttpCacheHeaders;

  /// 写入后是否自动裁剪 / Whether to auto-trim on write.
  bool autoTrimOnWrite;

  /// 是否默认启用多线程分片下载 / Whether to enable chunked download by default.
  bool enableChunkedDownload;

  /// 单文件分片并发线程数 / Concurrent threads per chunked download.
  int chunkDownloadThreads;

  /// 启用分片下载的最小文件体积阈值（字节）/ Minimum file size threshold for chunked download.
  int minChunkedDownloadBytes;

  /// 单个分片的目标大小（字节）/ Target size per chunk in bytes.
  int chunkSizeBytes;

  /// 是否启用磁盘断点续传 / Whether to enable disk-backed resumable downloads.
  bool enableResumableDownload;

  /// 单分片最大重试次数 / Max retries per chunk.
  int maxChunkRetries;

  /// 分片重试基础延迟（毫秒）/ Base chunk retry delay in ms.
  int chunkRetryDelayMs;

  /// 未完成断点临时文件保留时长（秒）/ Retention TTL in seconds for incomplete checkpoints.
  int incompleteDownloadTtlSeconds;

  /// 全局同时活跃下载/分片 HTTP 连接总数上限 / Global limit on active download/chunk HTTP connections.
  int maxTotalDownloadConnections;
}

/// 传输层单次下载请求消息。
///
/// Wire message representing a single file download request.
class WireCacheRequest {
  /// 构造 [WireCacheRequest]。
  ///
  /// Constructs a [WireCacheRequest].
  ///
  /// 参数 / Parameters:
  /// - [url]: 远程下载 URL / Remote download URL.
  /// - [customKey]: 可选自定义缓存键 / Optional custom cache key.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [headers]: 请求级 HTTP 头 / Request-specific HTTP headers.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [forceRefresh]: 是否强制刷新 / Whether to force refresh.
  /// - [fallbackToCacheOnError]: 失败时是否回退过期缓存 / Whether to fallback to stale cache on error.
  /// - [pinned]: 是否置顶 / Whether to pin the entry.
  /// - [checksumAlgorithm]: 校验和算法 / Checksum algorithm.
  /// - [expectedChecksum]: 期望校验摘要 / Expected checksum digest.
  /// - [enableChunkedDownload]: 单请求级分片下载开关覆盖 / Optional per-request chunked download override.
  /// - [chunkDownloadThreads]: 单请求级分片线程数覆盖 / Optional per-request chunk thread count override.
  /// - [chunkSizeBytes]: 单请求级分片大小覆盖 / Optional per-request chunk size override.
  /// - [enableResumableDownload]: 单请求级断点续传开关覆盖 / Optional per-request resumable download override.
  WireCacheRequest({
    required this.url,
    this.customKey,
    this.tag,
    this.fileExtension,
    required this.headers,
    this.ttlSeconds,
    required this.forceRefresh,
    required this.fallbackToCacheOnError,
    required this.pinned,
    required this.checksumAlgorithm,
    this.expectedChecksum,
    this.enableChunkedDownload,
    this.chunkDownloadThreads,
    this.chunkSizeBytes,
    this.enableResumableDownload,
  });

  /// 远程下载 URL / Remote download URL.
  String url;

  /// 可选自定义缓存键 / Optional custom cache key.
  String? customKey;

  /// 可选分组标签 / Optional category tag.
  String? tag;

  /// 可选文件扩展名 / Optional file extension.
  String? fileExtension;

  /// 请求级 HTTP 头 / Request-specific HTTP headers.
  Map<String, String> headers;

  /// 可选 TTL（秒）/ Optional TTL in seconds.
  int? ttlSeconds;

  /// 是否强制刷新 / Whether to force refresh.
  bool forceRefresh;

  /// 失败时是否回退过期缓存 / Whether to fall back to stale cache on error.
  bool fallbackToCacheOnError;

  /// 是否置顶 / Whether to pin the entry.
  bool pinned;

  /// 校验和算法 / Checksum algorithm.
  WireCacheChecksumAlgorithm checksumAlgorithm;

  /// 期望校验摘要 / Expected checksum digest.
  String? expectedChecksum;

  /// 可选单请求级分片下载开关 / Optional per-request chunked download override.
  bool? enableChunkedDownload;

  /// 可选单请求级分片并发线程数 / Optional per-request chunk download thread count.
  int? chunkDownloadThreads;

  /// 可选单请求级分片大小（字节）/ Optional per-request target chunk size in bytes.
  int? chunkSizeBytes;

  /// 可选单请求级断点续传开关 / Optional per-request resumable download override.
  bool? enableResumableDownload;
}

/// 传输层缓存条目元数据消息。
///
/// Wire message representing metadata of a cached entry.
class WireCacheEntry {
  /// 构造 [WireCacheEntry]。
  ///
  /// Constructs a [WireCacheEntry].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [url]: 原始 URL / Source URL.
  /// - [filePath]: 本地文件路径 / Local file path.
  /// - [sizeBytes]: 文件大小（字节）/ File size in bytes.
  /// - [createdAtMs]: 创建时间戳（毫秒）/ Created timestamp in ms.
  /// - [lastAccessedAtMs]: 最近访问时间戳（毫秒）/ Last accessed timestamp in ms.
  /// - [expiresAtMs]: 过期时间戳（毫秒）/ Expiration timestamp in ms.
  /// - [hitCount]: 命中次数 / Cache hit count.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [eTag]: 可选 ETag / Optional HTTP ETag.
  /// - [lastModified]: 可选 Last-Modified / Optional HTTP Last-Modified.
  /// - [checksum]: 可选校验摘要 / Optional checksum digest.
  /// - [checksumAlgorithm]: 校验和算法 / Checksum algorithm.
  /// - [pinned]: 是否置顶 / Whether pinned.
  WireCacheEntry({
    required this.key,
    required this.url,
    required this.filePath,
    required this.sizeBytes,
    required this.createdAtMs,
    required this.lastAccessedAtMs,
    required this.expiresAtMs,
    required this.hitCount,
    this.tag,
    this.mimeType,
    this.eTag,
    this.lastModified,
    this.checksum,
    required this.checksumAlgorithm,
    required this.pinned,
  });

  /// 缓存键 / Cache key.
  String key;

  /// 原始 URL / Source URL.
  String url;

  /// 本地文件路径 / Local file path.
  String filePath;

  /// 文件字节数 / File size in bytes.
  int sizeBytes;

  /// 创建时间戳（毫秒）/ Creation timestamp in ms.
  int createdAtMs;

  /// 最近访问时间戳（毫秒）/ Last access timestamp in ms.
  int lastAccessedAtMs;

  /// 过期时间戳（毫秒）/ Expiration timestamp in ms.
  int expiresAtMs;

  /// 命中次数 / Hit count.
  int hitCount;

  /// 可选分组标签 / Optional tag.
  String? tag;

  /// 可选 MIME 类型 / Optional MIME type.
  String? mimeType;

  /// 可选 ETag / Optional HTTP ETag.
  String? eTag;

  /// 可选 Last-Modified / Optional HTTP Last-Modified.
  String? lastModified;

  /// 可选校验摘要 / Optional checksum digest.
  String? checksum;

  /// 校验和算法 / Checksum algorithm.
  WireCacheChecksumAlgorithm checksumAlgorithm;

  /// 是否置顶 / Whether pinned.
  bool pinned;
}

/// 传输层下载结果消息。
///
/// Wire message representing the outcome of a download/cache fetch operation.
class WireCacheFetchResult {
  /// 构造 [WireCacheFetchResult]。
  ///
  /// Constructs a [WireCacheFetchResult].
  ///
  /// 参数 / Parameters:
  /// - [entry]: 缓存条目（因 Pigeon C++ 生成约束声明为可空）/ Cached entry (nullable for Pigeon C++ codegen compatibility).
  /// - [source]: 结果来源 / Result source.
  /// - [httpStatusCode]: 可选 HTTP 状态码 / Optional HTTP status code.
  /// - [elapsedMs]: 总耗时（毫秒）/ Elapsed time in ms.
  /// - [usedChunkedDownload]: 是否实际使用多线程分片下载 / Whether chunked download was used.
  /// - [resumedFromPartial]: 是否从磁盘断点续传恢复 / Whether resumed from partial checkpoint.
  /// - [chunkCount]: 实际分片总数 / Total chunks downloaded.
  /// - [threadsUsed]: 实际使用的最大并发线程数 / Maximum concurrent threads used.
  WireCacheFetchResult({
    this.entry,
    required this.source,
    this.httpStatusCode,
    required this.elapsedMs,
    required this.usedChunkedDownload,
    required this.resumedFromPartial,
    required this.chunkCount,
    required this.threadsUsed,
  });

  // Nullable on the wire schema only so Pigeon 30.0.2+ C++ codegen emits
  // `if (obj.entry_) { os << *obj.entry_; }` instead of invalid `os << obj.entry_;`
  // on a non-nullable `std::unique_ptr<WireCacheEntry>`.
  /// 缓存条目元数据 / Cached entry metadata.
  WireCacheEntry? entry;

  /// 结果来源 / Result source.
  WireCacheResultSource source;

  /// 可选 HTTP 状态码 / Optional HTTP status code.
  int? httpStatusCode;

  /// 总耗时（毫秒）/ Elapsed duration in ms.
  int elapsedMs;

  /// 是否实际使用了多线程分片下载 / Whether multi-threaded chunked download was used.
  bool usedChunkedDownload;

  /// 是否从磁盘断点续传恢复 / Whether resumed from a disk checkpoint.
  bool resumedFromPartial;

  /// 实际下载分片总数 / Total number of chunks downloaded.
  int chunkCount;

  /// 实际使用的最大并发线程数 / Maximum concurrent threads used.
  int threadsUsed;
}

/// 传输层实时进度事件消息。
///
/// Wire message representing a real-time download progress event.
class WireCacheProgressEvent {
  /// 构造 [WireCacheProgressEvent]。
  ///
  /// Constructs a [WireCacheProgressEvent].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [url]: 下载 URL / Download URL.
  /// - [state]: 当前传输状态 / Current transfer state.
  /// - [bytesReceived]: 已接收字节数 / Cumulative bytes received.
  /// - [totalBytes]: 预期总字节数，未知为 `-1` / Expected total bytes, or `-1` if unknown.
  /// - [filePath]: 可选缓存文件路径 / Optional resolved file path.
  /// - [errorMessage]: 可选错误消息 / Optional error message.
  /// - [speedBytesPerSecond]: 实时速率（字节/秒）/ Real-time speed in bytes/sec.
  /// - [activeThreads]: 当前活跃分片线程数 / Active chunk download threads.
  /// - [completedChunks]: 已完成分片数 / Completed chunks count.
  /// - [totalChunks]: 总分片数 / Total chunks count.
  /// - [isChunked]: 是否处于分片模式 / Whether in chunked transfer mode.
  /// - [isResumed]: 是否从断点恢复 / Whether resumed from checkpoint.
  WireCacheProgressEvent({
    required this.key,
    required this.url,
    required this.state,
    required this.bytesReceived,
    required this.totalBytes,
    this.filePath,
    this.errorMessage,
    required this.speedBytesPerSecond,
    required this.activeThreads,
    required this.completedChunks,
    required this.totalChunks,
    required this.isChunked,
    required this.isResumed,
  });

  /// 缓存键 / Cache key.
  String key;

  /// 源 URL / Source URL.
  String url;

  /// 传输状态 / Transfer state.
  WireCacheTransferState state;

  /// 已接收字节数 / Cumulative bytes received.
  int bytesReceived;

  /// 总字节数 / Expected total bytes.
  int totalBytes;

  /// 可选文件路径 / Optional file path.
  String? filePath;

  /// 可选错误消息 / Optional error message.
  String? errorMessage;

  /// 实时下载速率（字节/秒）/ Real-time speed in bytes per second.
  int speedBytesPerSecond;

  /// 当前活跃线程数 / Active chunk threads.
  int activeThreads;

  /// 已完成分片数 / Completed chunks.
  int completedChunks;

  /// 总分片数 / Total chunks.
  int totalChunks;

  /// 是否处于分片模式 / Whether chunked mode is active.
  bool isChunked;

  /// 是否从历史断点恢复 / Whether resumed from checkpoint.
  bool isResumed;
}

/// 传输层未完成断点下载记录消息。
///
/// Wire message representing an incomplete download checkpoint on disk.
class WireCacheIncompleteDownload {
  /// 构造 [WireCacheIncompleteDownload]。
  ///
  /// Constructs a [WireCacheIncompleteDownload].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [url]: 原始下载 URL / Source URL.
  /// - [totalBytes]: 文件总字节数 / Expected total file bytes.
  /// - [downloadedBytes]: 已落盘字节数 / Persisted bytes downloaded so far.
  /// - [totalChunks]: 总分片数 / Total chunk count.
  /// - [completedChunks]: 已完成分片数 / Completed chunk count.
  /// - [eTag]: 可选 ETag / Optional HTTP ETag.
  /// - [lastModified]: 可选 Last-Modified / Optional HTTP Last-Modified.
  /// - [updatedAtMs]: 最后更新时间戳（毫秒）/ Last updated timestamp in ms.
  /// - [expiresAtMs]: 过期时间戳（毫秒）/ Expiration timestamp in ms.
  WireCacheIncompleteDownload({
    required this.key,
    required this.url,
    required this.totalBytes,
    required this.downloadedBytes,
    required this.totalChunks,
    required this.completedChunks,
    this.eTag,
    this.lastModified,
    required this.updatedAtMs,
    required this.expiresAtMs,
  });

  /// 缓存键 / Cache key.
  String key;

  /// 原始 URL / Source URL.
  String url;

  /// 文件总字节数 / Total file size in bytes.
  int totalBytes;

  /// 已落盘字节数 / Persisted bytes so far.
  int downloadedBytes;

  /// 总分片数 / Total chunk count.
  int totalChunks;

  /// 已完成分片数 / Completed chunk count.
  int completedChunks;

  /// 可选 ETag / Optional HTTP ETag.
  String? eTag;

  /// 可选 Last-Modified / Optional HTTP Last-Modified.
  String? lastModified;

  /// 最后更新时间戳（毫秒）/ Last updated timestamp in ms.
  int updatedAtMs;

  /// 过期时间戳（毫秒）/ Expiration timestamp in ms.
  int expiresAtMs;
}

/// 传输层缓存统计信息消息。
///
/// Wire message carrying aggregated cache statistics.
class WireCacheStats {
  /// 构造 [WireCacheStats]。
  ///
  /// Constructs a [WireCacheStats].
  ///
  /// 参数 / Parameters:
  /// - [totalEntries]: 总条目数 / Total entries.
  /// - [totalBytes]: 总占用字节数 / Total occupied bytes.
  /// - [expiredEntries]: 已过期条目数 / Expired entry count.
  /// - [pinnedEntries]: 置顶条目数 / Pinned entry count.
  /// - [maxDiskCacheBytes]: 最大配额字节数 / Maximum disk cache quota bytes.
  /// - [cacheDirectoryPath]: 缓存目录路径 / Cache directory path.
  /// - [hitCount]: 累计命中次数 / Cumulative hit count.
  /// - [missCount]: 累计未命中次数 / Cumulative miss count.
  /// - [evictionCount]: 累计淘汰次数 / Cumulative eviction count.
  /// - [bytesByTag]: 按标签统计的字节数 / Bytes breakdown by tag.
  WireCacheStats({
    required this.totalEntries,
    required this.totalBytes,
    required this.expiredEntries,
    required this.pinnedEntries,
    required this.maxDiskCacheBytes,
    required this.cacheDirectoryPath,
    required this.hitCount,
    required this.missCount,
    required this.evictionCount,
    required this.bytesByTag,
  });

  /// 总条目数 / Total entries.
  int totalEntries;

  /// 总字节数 / Total bytes.
  int totalBytes;

  /// 过期条目数 / Expired entries.
  int expiredEntries;

  /// 置顶条目数 / Pinned entries.
  int pinnedEntries;

  /// 最大磁盘配额字节数 / Max disk cache quota bytes.
  int maxDiskCacheBytes;

  /// 缓存目录路径 / Cache directory path.
  String cacheDirectoryPath;

  /// 累计命中次数 / Cumulative hits.
  int hitCount;

  /// 累计未命中次数 / Cumulative misses.
  int missCount;

  /// 累计淘汰次数 / Cumulative evictions.
  int evictionCount;

  /// 分标签字节分布 / Bytes grouped by tag.
  Map<String, int> bytesByTag;
}

/// 传输层宿主平台能力消息。
///
/// Wire message describing host platform caching capabilities.
class WireCachePlatformCapabilities {
  /// 构造 [WireCachePlatformCapabilities]。
  ///
  /// Constructs a [WireCachePlatformCapabilities].
  ///
  /// 参数 / Parameters:
  /// - [platformName]: 宿主平台名称 / Host platform name.
  /// - [supportsFileSystemPaths]: 是否支持真实文件系统路径 / Whether filesystem paths are supported.
  /// - [supportsConditionalHttpRevalidation]: 是否支持 HTTP 304 条件重校验 / Whether conditional revalidation is supported.
  /// - [supportsNativeCryptoHash]: 是否支持原生加密哈希 / Whether native crypto hashing is supported.
  /// - [supportsLowDiskSpaceNotifications]: 是否支持低空间自动清理 / Whether OS low-disk-space cleanup is supported.
  /// - [storageMechanism]: 底层存储引擎说明 / Storage mechanism description.
  /// - [defaultCacheRootPath]: 默认缓存根目录 / Default cache root path.
  /// - [supportsChunkedDownload]: 是否支持多线程分片下载 / Whether multi-threaded chunked download is supported.
  /// - [supportsResumableDownload]: 是否支持断点续传 / Whether resumable download is supported.
  WireCachePlatformCapabilities({
    required this.platformName,
    required this.supportsFileSystemPaths,
    required this.supportsConditionalHttpRevalidation,
    required this.supportsNativeCryptoHash,
    required this.supportsLowDiskSpaceNotifications,
    required this.storageMechanism,
    required this.defaultCacheRootPath,
    required this.supportsChunkedDownload,
    required this.supportsResumableDownload,
  });

  /// 平台名称 / Platform name.
  String platformName;

  /// 是否支持文件系统路径 / Whether filesystem paths are supported.
  bool supportsFileSystemPaths;

  /// 是否支持 HTTP 304 条件重校验 / Whether conditional HTTP revalidation is supported.
  bool supportsConditionalHttpRevalidation;

  /// 是否支持原生加密哈希 / Whether native crypto hashing is supported.
  bool supportsNativeCryptoHash;

  /// 是否支持低空间自动清理 / Whether low-disk-space eviction notifications are supported.
  bool supportsLowDiskSpaceNotifications;

  /// 底层存储机制描述 / Storage mechanism description.
  String storageMechanism;

  /// 默认缓存根路径 / Default cache root path.
  String defaultCacheRootPath;

  /// 是否支持多线程分片下载 / Whether multi-threaded chunked download is supported.
  bool supportsChunkedDownload;

  /// 是否支持断点续传 / Whether resumable download is supported.
  bool supportsResumableDownload;
}

/// 原生宿主端提供的 Pigeon HostApi 接口。
///
/// Pigeon HostApi exposed by native platform plugins.
@HostApi()
abstract class CacheHostApi {
  /// 应用全局缓存配置。
  ///
  /// Applies global cache manager configuration.
  ///
  /// 参数 / Parameters:
  /// - [config]: 全局配置消息 / Wire configuration payload.
  @async
  void configure(WireCacheManagerConfig config);

  /// 拉取或命中缓存文件。
  ///
  /// Downloads or resolves a cached file.
  ///
  /// 参数 / Parameters:
  /// - [request]: 下载请求消息 / Wire request payload.
  ///
  /// 返回 / Returns:
  /// 下载或缓存命中结果 / Resolved [WireCacheFetchResult].
  @async
  WireCacheFetchResult downloadFile(WireCacheRequest request);

  /// 并发预取多个请求。
  ///
  /// Prefetches multiple requests concurrently.
  ///
  /// 参数 / Parameters:
  /// - [requests]: 请求列表 / List of wire requests.
  ///
  /// 返回 / Returns:
  /// 预取成功的缓存条目列表 / List of resolved [WireCacheEntry] items.
  @async
  List<WireCacheEntry> prefetchAll(List<WireCacheRequest> requests);

  /// 同步触发取消指定下载任务（可选异步清理临时断点文件）。
  ///
  /// Synchronously signals cancellation for an active download and optionally cleans up partial files.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或 URL / Cache key or original URL.
  /// - [deletePartial]: 是否删除临时断点文件 / Whether to delete partial checkpoint files.
  ///
  /// 返回 / Returns:
  /// 若找到活跃任务则返回 `true` / `true` if an active download was found.
  bool cancelDownload(String keyOrUrl, bool deletePartial);

  /// 同步触发暂停指定下载任务，断点持久化在后台下载线程收尾完成。
  ///
  /// Synchronously signals pause for an active download; checkpoint flush completes on the worker thread.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或 URL / Cache key or original URL.
  ///
  /// 返回 / Returns:
  /// 若找到活跃任务则返回 `true` / `true` if an active download was found.
  bool pauseDownload(String keyOrUrl);

  /// 列出所有有效（未过期）的未完成断点下载记录。
  ///
  /// Lists all valid (non-expired) incomplete download checkpoints.
  ///
  /// 返回 / Returns:
  /// 按 `updatedAtMs` 倒序排列的断点列表 / List of [WireCacheIncompleteDownload] checkpoints.
  @async
  List<WireCacheIncompleteDownload> listIncompleteDownloads();

  /// 清理所有非进行中的未完成断点临时文件与元数据。
  ///
  /// Clears all non-active incomplete download files and metadata.
  ///
  /// 返回 / Returns:
  /// 被清理的断点条目数 / Number of removed checkpoints.
  @async
  int clearIncompleteDownloads();

  /// 从本地缓存查询条目（不发起网络请求）。
  ///
  /// Looks up a cached entry locally without network access.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或 URL / Cache key or URL.
  /// - [ignoreExpired]: 是否忽略已过期条目 / Whether to ignore expired entries.
  ///
  /// 返回 / Returns:
  /// 匹配的缓存条目或 `null` / Matching [WireCacheEntry] or `null`.
  @async
  WireCacheEntry? getFileFromCache(String keyOrUrl, bool ignoreExpired);

  /// 读取已缓存文件的原始字节。
  ///
  /// Reads raw bytes of a cached file.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或 URL / Cache key or URL.
  /// - [ignoreExpired]: 是否忽略已过期条目 / Whether to ignore expired entries.
  ///
  /// 返回 / Returns:
  /// 字节数组或 `null` / Raw bytes or `null`.
  @async
  Uint8List? readCacheBytes(String keyOrUrl, bool ignoreExpired);

  /// 判断指定键是否存在有效缓存。
  ///
  /// Checks if a valid cached entry exists for [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或 URL / Cache key or URL.
  /// - [ignoreExpired]: 是否忽略已过期条目 / Whether to ignore expired entries.
  ///
  /// 返回 / Returns:
  /// 存在返回 `true`，否则返回 `false` / `true` if present; otherwise `false`.
  @async
  bool containsKey(String keyOrUrl, bool ignoreExpired);

  /// 将内存字节写入缓存。
  ///
  /// Stores in-memory bytes into the cache.
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [bytes]: 字节内容 / Byte payload.
  /// - [url]: 可选源 URL / Optional source URL.
  /// - [fileExtension]: 可选扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选标签 / Optional category tag.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [pinned]: 是否置顶 / Whether pinned.
  ///
  /// 返回 / Returns:
  /// 写入后的缓存条目 / Newly stored [WireCacheEntry].
  @async
  WireCacheEntry putBytes(
    String key,
    Uint8List bytes,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned,
  );

  /// 将本地文件复制到缓存。
  ///
  /// Copies a local file into the cache.
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [sourceFilePath]: 本地源文件路径 / Source file path.
  /// - [url]: 可选源 URL / Optional source URL.
  /// - [fileExtension]: 可选扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选标签 / Optional category tag.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [pinned]: 是否置顶 / Whether pinned.
  ///
  /// 返回 / Returns:
  /// 导入后的缓存条目 / Stored [WireCacheEntry].
  @async
  WireCacheEntry putFile(
    String key,
    String sourceFilePath,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned,
  );

  /// 设置或清除条目置顶标志。
  ///
  /// Sets or clears the pinned flag on a cached entry.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或 URL / Cache key or URL.
  /// - [pinned]: 目标置顶状态 / Desired pinned state.
  ///
  /// 返回 / Returns:
  /// 更新成功返回 `true` / `true` if updated.
  @async
  bool setPinned(String keyOrUrl, bool pinned);

  /// 删除单个缓存文件及其元数据。
  ///
  /// Removes a single cached file and its metadata.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或 URL / Cache key or URL.
  ///
  /// 返回 / Returns:
  /// 删除成功返回 `true` / `true` if removed.
  @async
  bool removeFile(String keyOrUrl);

  /// 删除指定标签下的所有缓存条目。
  ///
  /// Removes all cached entries with the given [tag].
  ///
  /// 参数 / Parameters:
  /// - [tag]: 分组标签 / Category tag.
  ///
  /// 返回 / Returns:
  /// 删除的条目数量 / Number of removed entries.
  @async
  int removeByTag(String tag);

  /// 清理所有已过期缓存条目与过期未完成断点。
  ///
  /// Purges all expired cache entries and expired incomplete checkpoints.
  ///
  /// 返回 / Returns:
  /// 清理的缓存条目数量 / Number of removed cache entries.
  @async
  int removeExpired();

  /// 裁剪缓存至不超过 [maxBytes]。
  ///
  /// Trims the cache to at most [maxBytes].
  ///
  /// 参数 / Parameters:
  /// - [maxBytes]: 目标最大字节数 / Target maximum byte count.
  ///
  /// 返回 / Returns:
  /// 被淘汰的条目数 / Number of evicted entries.
  @async
  int trimToSize(int maxBytes);

  /// 清空缓存条目。
  ///
  /// Clears cached entries.
  ///
  /// 参数 / Parameters:
  /// - [includePinned]: 是否同时清理置顶条目 / Whether to include pinned entries.
  ///
  /// 返回 / Returns:
  /// 被清理的条目数 / Number of cleared entries.
  @async
  int clearAll(bool includePinned);

  /// 列出缓存索引中的条目。
  ///
  /// Lists tracked cache entries.
  ///
  /// 参数 / Parameters:
  /// - [tag]: 可选标签过滤 / Optional tag filter.
  /// - [includeExpired]: 是否包含过期条目 / Whether to include expired entries.
  ///
  /// 返回 / Returns:
  /// 匹配的条目列表 / List of matching [WireCacheEntry] records.
  @async
  List<WireCacheEntry> listEntries(String? tag, bool includeExpired);

  /// 获取缓存统计信息。
  ///
  /// Retrieves live cache statistics.
  ///
  /// 返回 / Returns:
  /// 统计信息消息 / [WireCacheStats] snapshot.
  @async
  WireCacheStats getStats();

  /// 获取宿主平台缓存能力。
  ///
  /// Retrieves host platform capabilities.
  ///
  /// 返回 / Returns:
  /// 平台能力消息 / [WireCachePlatformCapabilities] snapshot.
  WireCachePlatformCapabilities getCapabilities();
}

/// 原生端向 Dart 端推送实时进度的 Pigeon FlutterApi 接口。
///
/// Pigeon FlutterApi invoked by native hosts to emit real-time progress events to Dart.
@FlutterApi()
abstract class CacheProgressFlutterApi {
  /// 推送一条实时下载进度或生命周期事件。
  ///
  /// Emits a real-time download progress or lifecycle event.
  ///
  /// 参数 / Parameters:
  /// - [event]: 进度事件消息 / Wire progress event payload.
  @async
  void onProgress(WireCacheProgressEvent event);
}
