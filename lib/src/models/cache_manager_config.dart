import 'cache_eviction_policy.dart';

/// `XueHuaNaviteCacheManager` 的全局配置项。
///
/// Global configuration for `XueHuaNaviteCacheManager`.
class CacheManagerConfig {
  /// 创建一个 [CacheManagerConfig] 实例。
  ///
  /// Creates a [CacheManagerConfig] instance.
  ///
  /// 参数 / Parameters:
  /// - [maxDiskCacheBytes]: 磁盘缓存最大字节配额，默认 500 MB / Maximum total disk cache bytes (default 500 MB).
  /// - [maxEntries]: 磁盘缓存最大条目数，默认 20000 / Maximum number of cached entries (default 20000).
  /// - [defaultTtlSeconds]: 默认过期时长（秒），默认 7 天 / Default TTL in seconds (default 7 days).
  /// - [evictionPolicy]: 超出配额时的淘汰策略，默认 LRU / Eviction policy when quota is exceeded (default LRU).
  /// - [cacheSubdirectory]: 缓存子目录名或 Web CacheStorage 桶名 / Cache subdirectory or Web CacheStorage bucket name.
  /// - [maxConcurrentDownloads]: 最大并发文件下载任务数，默认 4 / Maximum concurrent file downloads (default 4).
  /// - [connectTimeoutMs]: HTTP 连接超时毫秒数，默认 15000 / HTTP connect timeout in milliseconds (default 15000).
  /// - [readTimeoutMs]: HTTP 读取超时毫秒数，默认 30000 / HTTP read timeout in milliseconds (default 30000).
  /// - [defaultHeaders]: 每次网络请求附带的默认请求头 / Default HTTP headers attached to every network request.
  /// - [respectHttpCacheHeaders]: 是否遵循 HTTP 缓存头（ETag/Last-Modified/Cache-Control）/ Whether to respect HTTP cache headers.
  /// - [autoTrimOnWrite]: 写入后是否自动执行配额裁剪 / Whether to automatically trim cache after writes.
  /// - [enableChunkedDownload]: 是否默认启用多线程分片下载，默认 `true` / Whether to enable multi-threaded chunked download by default (default `true`).
  /// - [chunkDownloadThreads]: 单文件分片并发线程数，默认 `3` / Concurrent threads per chunked file download (default `3`).
  /// - [minChunkedDownloadBytes]: 启用分片下载的最小文件体积阈值，默认 `1 MB` / Minimum file size threshold to enable chunked download (default `1 MB`).
  /// - [chunkSizeBytes]: 单个分片的目标大小，默认 `2 MB` / Target size per chunk in bytes (default `2 MB`).
  /// - [enableResumableDownload]: 是否启用磁盘断点续传，默认 `true` / Whether to persist checkpoints for resumable downloads (default `true`).
  /// - [maxChunkRetries]: 单分片发生可恢复错误时的最大重试次数，默认 `3` / Maximum retries per chunk on recoverable errors (default `3`).
  /// - [chunkRetryDelayMs]: 分片重试基础延迟毫秒数（指数退避），默认 `500` / Base retry delay in milliseconds using exponential backoff (default `500`).
  /// - [incompleteDownloadTtlSeconds]: 未完成断点临时文件保留时长（秒），默认 24 小时 / Retention TTL in seconds for incomplete checkpoints (default 24 hours).
  /// - [maxTotalDownloadConnections]: 全局活跃下载/分片 HTTP 连接总数上限，默认 `12` / Global upper bound on active download/chunk HTTP connections (default `12`).
  const CacheManagerConfig({
    this.maxDiskCacheBytes = 500 * 1024 * 1024, // 500 MB default
    this.maxEntries = 20000, // Supports 10,000+ entries out of the box
    this.defaultTtlSeconds = 7 * 24 * 3600, // 7 days default
    this.evictionPolicy = CacheEvictionPolicy.lru,
    this.cacheSubdirectory = 'xue_hua_network_cache',
    this.maxConcurrentDownloads = 4,
    this.connectTimeoutMs = 15000,
    this.readTimeoutMs = 30000,
    this.defaultHeaders = const <String, String>{},
    this.respectHttpCacheHeaders = true,
    this.autoTrimOnWrite = true,
    this.enableChunkedDownload = true,
    this.chunkDownloadThreads = 3,
    this.minChunkedDownloadBytes = 1 * 1024 * 1024,
    this.chunkSizeBytes = 2 * 1024 * 1024,
    this.enableResumableDownload = true,
    this.maxChunkRetries = 3,
    this.chunkRetryDelayMs = 500,
    this.incompleteDownloadTtlSeconds = 24 * 3600,
    this.maxTotalDownloadConnections = 12,
  }) : assert(maxDiskCacheBytes > 0, 'maxDiskCacheBytes must be positive'),
       assert(maxEntries > 0, 'maxEntries must be positive'),
       assert(defaultTtlSeconds >= 0, 'defaultTtlSeconds must be non-negative'),
       assert(
         maxConcurrentDownloads > 0,
         'maxConcurrentDownloads must be positive',
       ),
       assert(
         chunkDownloadThreads > 0,
         'chunkDownloadThreads must be positive',
       ),
       assert(
         minChunkedDownloadBytes > 0,
         'minChunkedDownloadBytes must be positive',
       ),
       assert(
         chunkSizeBytes >= 64 * 1024,
         'chunkSizeBytes must be at least 64 KB',
       ),
       assert(maxChunkRetries >= 0, 'maxChunkRetries must be non-negative'),
       assert(chunkRetryDelayMs >= 0, 'chunkRetryDelayMs must be non-negative'),
       assert(
         incompleteDownloadTtlSeconds >= 0,
         'incompleteDownloadTtlSeconds must be non-negative',
       ),
       assert(
         maxTotalDownloadConnections > 0,
         'maxTotalDownloadConnections must be positive',
       );

  /// 触发自动淘汰前的最大磁盘缓存总字节数，默认 500 MB（`524,288,000` 字节）。
  ///
  /// Maximum total bytes stored on disk before automatic eviction is triggered.
  /// Defaults to 500 MB (`524,288,000` bytes).
  final int maxDiskCacheBytes;

  /// 触发淘汰前的最大缓存文件条目数，默认 `20000`（开箱支持 10,000+ 条目）。
  ///
  /// Maximum number of cached file entries before eviction is triggered.
  /// Defaults to `20000` to seamlessly support 10,000+ cached entries.
  final int maxEntries;

  /// 当请求未指定自定义 TTL 且响应头未提供 `Cache-Control: max-age` 时的默认过期秒数，默认 7 天（`604,800` 秒）。
  ///
  /// Default Time-To-Live (TTL) in seconds when a request does not specify a custom `ttl`
  /// and HTTP headers do not provide `Cache-Control: max-age`.
  /// Defaults to 7 days (`604,800` seconds).
  final int defaultTtlSeconds;

  /// 缓存超出 [maxDiskCacheBytes] 或 [maxEntries] 时使用的淘汰算法。
  ///
  /// Eviction algorithm used when the cache exceeds [maxDiskCacheBytes] or [maxEntries].
  final CacheEvictionPolicy evictionPolicy;

  /// 宿主系统缓存目录下的子目录名（Web 端为 CacheStorage 桶名称）。
  ///
  /// Subdirectory inside the OS platform cache directory (or CacheStorage bucket name on Web).
  final String cacheSubdirectory;

  /// 允许同时进行的最大文件级网络下载数量。
  ///
  /// Maximum simultaneous file-level network downloads allowed.
  final int maxConcurrentDownloads;

  /// HTTP 连接超时时间（毫秒）。
  ///
  /// HTTP connection timeout in milliseconds.
  final int connectTimeoutMs;

  /// HTTP 套接字读取超时时间（毫秒）。
  ///
  /// HTTP socket read timeout in milliseconds.
  final int readTimeoutMs;

  /// 附加到每次网络下载请求的默认 HTTP 请求头。
  ///
  /// Default HTTP headers attached to every network download request.
  final Map<String, String> defaultHeaders;

  /// 是否解析响应中的 `ETag`、`Last-Modified` 与 `Cache-Control: max-age` 头并执行 HTTP 304 条件重校验。
  ///
  /// Whether to parse `ETag`, `Last-Modified`, and `Cache-Control: max-age` headers
  /// from HTTP responses and perform conditional `304 Not Modified` revalidation.
  final bool respectHttpCacheHeaders;

  /// 写入新缓存文件后是否自动按 [evictionPolicy] 执行配额淘汰。
  ///
  /// Whether to automatically run eviction ([evictionPolicy]) after storing a new file.
  final bool autoTrimOnWrite;

  /// 是否默认启用多线程分片下载（默认开启）。
  ///
  /// Whether multi-threaded chunked downloading is enabled by default.
  final bool enableChunkedDownload;

  /// 单文件分片下载的并发线程/连接数（默认 `3`，要求 `> 0`）。
  ///
  /// Number of concurrent threads/connections per chunked file download (default `3`, must be `> 0`).
  final int chunkDownloadThreads;

  /// 启用分片下载的最小文件体积阈值（默认 `1 MB`，小于等于该阈值的文件通过首片探测单请求直下完成，零额外 RTT）。
  ///
  /// Minimum file size threshold in bytes to activate chunked downloading (default `1 MB`).
  /// Files at or below this threshold finish in a single zero-extra-RTT first-chunk request.
  final int minChunkedDownloadBytes;

  /// 单个分片的目标大小（默认 `2 MB`，最小 `64 KB`）。
  ///
  /// Target size of each chunk in bytes (default `2 MB`, minimum `64 KB`).
  final int chunkSizeBytes;

  /// 是否启用磁盘断点续传（暂停、网络中断或进程重启后保留未完成分片与断点元数据）。
  ///
  /// Whether disk-backed resumable checkpoints are preserved across pauses, network drops, or process restarts.
  final bool enableResumableDownload;

  /// 单个分片遇到可恢复网络/5xx/超时错误时的最大重试次数（默认 `3`）。
  ///
  /// Maximum retry attempts per chunk on recoverable network, timeout, or 5xx errors (default `3`).
  final int maxChunkRetries;

  /// 分片重试基础延迟毫秒数，采用指数退避 `base * 2^attempt`（默认 `500 ms`）。
  ///
  /// Base delay in milliseconds for exponential-backoff chunk retries (`base * 2^attempt`, default `500 ms`).
  final int chunkRetryDelayMs;

  /// 未完成断点临时文件的保留时长（秒，默认 `24` 小时），超时后自动清理。
  ///
  /// Retention duration in seconds for incomplete checkpoint files (default `24` hours) before automatic cleanup.
  final int incompleteDownloadTtlSeconds;

  /// 全局同时活跃的下载/分片 HTTP 连接总数上限（默认 `12`），防止多文件并发与多线程分片耗尽连接或 FD。
  ///
  /// Global upper limit on concurrently active download/chunk HTTP connections (default `12`)
  /// to prevent connection and file-descriptor exhaustion.
  final int maxTotalDownloadConnections;

  /// 将当前配置序列化为可用于平台通道传输的键值映射。
  ///
  /// Serializes this configuration to a map for platform channel transport.
  ///
  /// 返回 / Returns:
  /// 包含所有配置字段的不可变结构化映射 / A map containing all configuration fields.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'maxDiskCacheBytes': maxDiskCacheBytes,
      'maxEntries': maxEntries,
      'defaultTtlSeconds': defaultTtlSeconds,
      'evictionPolicy': evictionPolicy.wireValue,
      'cacheSubdirectory': cacheSubdirectory,
      'maxConcurrentDownloads': maxConcurrentDownloads,
      'connectTimeoutMs': connectTimeoutMs,
      'readTimeoutMs': readTimeoutMs,
      'defaultHeaders': defaultHeaders,
      'respectHttpCacheHeaders': respectHttpCacheHeaders,
      'autoTrimOnWrite': autoTrimOnWrite,
      'enableChunkedDownload': enableChunkedDownload,
      'chunkDownloadThreads': chunkDownloadThreads,
      'minChunkedDownloadBytes': minChunkedDownloadBytes,
      'chunkSizeBytes': chunkSizeBytes,
      'enableResumableDownload': enableResumableDownload,
      'maxChunkRetries': maxChunkRetries,
      'chunkRetryDelayMs': chunkRetryDelayMs,
      'incompleteDownloadTtlSeconds': incompleteDownloadTtlSeconds,
      'maxTotalDownloadConnections': maxTotalDownloadConnections,
    };
  }

  /// 基于当前配置创建副本，并替换指定的字段值。
  ///
  /// Creates a copy of this configuration with selected fields replaced.
  ///
  /// 参数 / Parameters:
  /// - [maxDiskCacheBytes]: 可选的新磁盘最大字节配额 / Optional new max disk cache bytes.
  /// - [maxEntries]: 可选的新最大缓存条目数 / Optional new max entry count.
  /// - [defaultTtlSeconds]: 可选的新默认 TTL（秒）/ Optional new default TTL in seconds.
  /// - [evictionPolicy]: 可选的新淘汰策略 / Optional new eviction policy.
  /// - [cacheSubdirectory]: 可选的新缓存子目录名 / Optional new cache subdirectory name.
  /// - [maxConcurrentDownloads]: 可选的新最大并发下载数 / Optional new max concurrent downloads.
  /// - [connectTimeoutMs]: 可选的新连接超时（毫秒）/ Optional new connect timeout in ms.
  /// - [readTimeoutMs]: 可选的新读取超时（毫秒）/ Optional new read timeout in ms.
  /// - [defaultHeaders]: 可选的新默认请求头 / Optional new default HTTP headers.
  /// - [respectHttpCacheHeaders]: 可选的是否遵循 HTTP 缓存头 / Optional HTTP cache header flag.
  /// - [autoTrimOnWrite]: 可选的是否写入时自动裁剪 / Optional auto-trim-on-write flag.
  /// - [enableChunkedDownload]: 可选的是否启用多线程分片下载 / Optional chunked download flag.
  /// - [chunkDownloadThreads]: 可选的单文件分片并发线程数 / Optional chunk download thread count.
  /// - [minChunkedDownloadBytes]: 可选的最小分片阈值字节数 / Optional minimum chunked download size threshold.
  /// - [chunkSizeBytes]: 可选的单分片目标字节数 / Optional target chunk size in bytes.
  /// - [enableResumableDownload]: 可选的是否启用断点续传 / Optional resumable download flag.
  /// - [maxChunkRetries]: 可选的单分片最大重试次数 / Optional max retries per chunk.
  /// - [chunkRetryDelayMs]: 可选的分片重试基础延迟毫秒数 / Optional base chunk retry delay in ms.
  /// - [incompleteDownloadTtlSeconds]: 可选的未完成断点保留时长（秒）/ Optional incomplete download TTL in seconds.
  /// - [maxTotalDownloadConnections]: 可选的全局最大下载连接数 / Optional global max download connections.
  ///
  /// 返回 / Returns:
  /// 应用替换字段后的新 [CacheManagerConfig] 实例 / A new [CacheManagerConfig] instance with updated fields.
  CacheManagerConfig copyWith({
    int? maxDiskCacheBytes,
    int? maxEntries,
    int? defaultTtlSeconds,
    CacheEvictionPolicy? evictionPolicy,
    String? cacheSubdirectory,
    int? maxConcurrentDownloads,
    int? connectTimeoutMs,
    int? readTimeoutMs,
    Map<String, String>? defaultHeaders,
    bool? respectHttpCacheHeaders,
    bool? autoTrimOnWrite,
    bool? enableChunkedDownload,
    int? chunkDownloadThreads,
    int? minChunkedDownloadBytes,
    int? chunkSizeBytes,
    bool? enableResumableDownload,
    int? maxChunkRetries,
    int? chunkRetryDelayMs,
    int? incompleteDownloadTtlSeconds,
    int? maxTotalDownloadConnections,
  }) {
    return CacheManagerConfig(
      maxDiskCacheBytes: maxDiskCacheBytes ?? this.maxDiskCacheBytes,
      maxEntries: maxEntries ?? this.maxEntries,
      defaultTtlSeconds: defaultTtlSeconds ?? this.defaultTtlSeconds,
      evictionPolicy: evictionPolicy ?? this.evictionPolicy,
      cacheSubdirectory: cacheSubdirectory ?? this.cacheSubdirectory,
      maxConcurrentDownloads:
          maxConcurrentDownloads ?? this.maxConcurrentDownloads,
      connectTimeoutMs: connectTimeoutMs ?? this.connectTimeoutMs,
      readTimeoutMs: readTimeoutMs ?? this.readTimeoutMs,
      defaultHeaders: defaultHeaders ?? this.defaultHeaders,
      respectHttpCacheHeaders:
          respectHttpCacheHeaders ?? this.respectHttpCacheHeaders,
      autoTrimOnWrite: autoTrimOnWrite ?? this.autoTrimOnWrite,
      enableChunkedDownload:
          enableChunkedDownload ?? this.enableChunkedDownload,
      chunkDownloadThreads: chunkDownloadThreads ?? this.chunkDownloadThreads,
      minChunkedDownloadBytes:
          minChunkedDownloadBytes ?? this.minChunkedDownloadBytes,
      chunkSizeBytes: chunkSizeBytes ?? this.chunkSizeBytes,
      enableResumableDownload:
          enableResumableDownload ?? this.enableResumableDownload,
      maxChunkRetries: maxChunkRetries ?? this.maxChunkRetries,
      chunkRetryDelayMs: chunkRetryDelayMs ?? this.chunkRetryDelayMs,
      incompleteDownloadTtlSeconds:
          incompleteDownloadTtlSeconds ?? this.incompleteDownloadTtlSeconds,
      maxTotalDownloadConnections:
          maxTotalDownloadConnections ?? this.maxTotalDownloadConnections,
    );
  }
}
