import 'cache_checksum_algorithm.dart';

/// 拉取并缓存单个网络文件的请求参数。
///
/// Request options for fetching and caching a network file.
class CacheRequest {
  /// 为指定 [url] 创建一个 [CacheRequest] 实例。
  ///
  /// Creates a [CacheRequest] for the given [url].
  ///
  /// 参数 / Parameters:
  /// - [url]: 远程 HTTP/HTTPS 文件下载地址 / Remote HTTP or HTTPS URL of the file.
  /// - [customKey]: 可选自定义缓存键；缺省时由 URL 的 SHA-256 派生 / Optional custom cache key; derived from URL SHA-256 when omitted.
  /// - [tag]: 可选分组标签，用于按组清理 / Optional logical category tag for batch eviction.
  /// - [fileExtension]: 可选文件扩展名（不含前导点）/ Optional file extension override without leading dot.
  /// - [headers]: 请求级自定义 HTTP 头，覆盖全局默认头 / Request-specific HTTP headers merged over global defaults.
  /// - [ttlSeconds]: 可选单文件 TTL（秒）/ Optional per-file TTL override in seconds.
  /// - [forceRefresh]: 是否跳过新鲜缓存强制走网络校验或重下 / Whether to bypass fresh cache and force network refresh.
  /// - [fallbackToCacheOnError]: 网络失败时是否回退返回过期缓存 / Whether to return expired cached content on network failure.
  /// - [pinned]: 是否置顶保护以跳过自动淘汰 / Whether to pin this entry to skip automatic quota eviction.
  /// - [checksumAlgorithm]: 可选文件完整性校验算法 / Optional checksum verification algorithm.
  /// - [expectedChecksum]: 与 [checksumAlgorithm] 匹配的期望小写十六进制摘要 / Expected lowercase hex digest for [checksumAlgorithm].
  /// - [enableChunkedDownload]: 单请求级分片下载开关覆盖，`null` 继承全局配置 / Per-request chunked download override (`null` inherits global config).
  /// - [chunkDownloadThreads]: 单请求级分片并发线程数覆盖，非空时需 `> 0` / Per-request thread count override (must be `> 0` when non-null).
  /// - [chunkSizeBytes]: 单请求级分片大小覆盖，非空时需 `>= 64 KB` / Per-request chunk size override (must be `>= 64 KB` when non-null).
  /// - [enableResumableDownload]: 单请求级断点续传开关覆盖，`null` 继承全局配置 / Per-request resumable download override (`null` inherits global config).
  const CacheRequest({
    required this.url,
    this.customKey,
    this.tag,
    this.fileExtension,
    this.headers = const <String, String>{},
    this.ttlSeconds,
    this.forceRefresh = false,
    this.fallbackToCacheOnError = true,
    this.pinned = false,
    this.checksumAlgorithm = CacheChecksumAlgorithm.none,
    this.expectedChecksum,
    this.enableChunkedDownload,
    this.chunkDownloadThreads,
    this.chunkSizeBytes,
    this.enableResumableDownload,
  }) : assert(
         chunkDownloadThreads == null || chunkDownloadThreads > 0,
         'chunkDownloadThreads must be positive when provided',
       ),
       assert(
         chunkSizeBytes == null || chunkSizeBytes >= 64 * 1024,
         'chunkSizeBytes must be at least 64 KB when provided',
       );

  /// 待下载并缓存的远程 HTTP 或 HTTPS URL。
  ///
  /// Remote HTTP or HTTPS URL of the file to download and cache.
  final String url;

  /// 可选自定义缓存键；缺省时由 [url] 的确定性 SHA-256 哈希派生。
  ///
  /// Optional custom cache key. If omitted, a deterministic SHA-256 key is derived from [url].
  final String? customKey;

  /// 可选逻辑分组标签（例如 `'avatars'`、`'audio'`、`'course_101'`），用于通过 `removeByTag` 批量淘汰。
  ///
  /// Optional logical group or category tag (e.g. `'avatars'`, `'audio'`, `'course_101'`)
  /// used for batch eviction via `removeByTag`.
  final String? tag;

  /// 可选文件扩展名覆盖（不含前导点，例如 `'png'`、`'mp4'`、`'pdf'`）；缺省时从 URL 路径或 `Content-Type` 推断。
  ///
  /// Optional file extension override (without leading dot, e.g. `'png'`, `'mp4'`, `'pdf'`).
  /// If omitted, inferred from the URL path or HTTP `Content-Type` header.
  final String? fileExtension;

  /// 请求级 HTTP 头，会合并覆盖 `CacheManagerConfig.defaultHeaders`。
  ///
  /// Request-specific HTTP headers merged on top of `CacheManagerConfig.defaultHeaders`.
  final Map<String, String> headers;

  /// 可选单文件 TTL（秒）。
  ///
  /// Optional TTL override in seconds for this specific file.
  final int? ttlSeconds;

  /// 为 `true` 时跳过本地未过期缓存命中，强制发起网络请求（若有 ETag/Last-Modified 则执行条件重校验）。
  ///
  /// When `true`, bypasses fresh cache lookup and forces a network download (or conditional
  /// revalidation if an ETag/Last-Modified token exists).
  final bool forceRefresh;

  /// 为 `true`（默认）时，若网络下载失败且本地存在过期缓存，则回退返回该缓存，实现离线优先弹性体验。
  ///
  /// When `true` (default), returns an expired cached file if the network download fails,
  /// enabling resilient offline-first behavior.
  final bool fallbackToCacheOnError;

  /// 为 `true` 时将条目置顶，自动 LRU/LFU/FIFO 淘汰会跳过该条目，除非显式调用 `removeFile` 或 `clearAll(includePinned: true)`。
  ///
  /// When `true`, marks the entry as pinned so automatic LRU/LFU/FIFO eviction skips it
  /// unless explicitly removed via `removeFile` or `clearAll(includePinned: true)`.
  final bool pinned;

  /// 可选校验和算法，用于在提交缓存前验证已下载文件的完整性。
  ///
  /// Optional checksum algorithm to verify the downloaded file before committing to cache.
  final CacheChecksumAlgorithm checksumAlgorithm;

  /// 与 [checksumAlgorithm] 对应的期望小写十六进制摘要。
  ///
  /// Expected lowercase hex digest matching [checksumAlgorithm].
  final String? expectedChecksum;

  /// 单请求级多线程分片下载开关覆盖；为 `null` 时继承 `CacheManagerConfig.enableChunkedDownload`。
  ///
  /// Per-request multi-threaded chunked download override; `null` inherits `CacheManagerConfig.enableChunkedDownload`.
  final bool? enableChunkedDownload;

  /// 单请求级分片并发线程数覆盖（非空时必须 `> 0`）；为 `null` 时继承全局配置。
  ///
  /// Per-request chunk download concurrency override (must be `> 0` when non-null); `null` inherits global config.
  final int? chunkDownloadThreads;

  /// 单请求级目标分片大小覆盖（非空时必须 `>= 64 KB`）；为 `null` 时继承全局配置。
  ///
  /// Per-request target chunk size override in bytes (must be `>= 64 KB` when non-null); `null` inherits global config.
  final int? chunkSizeBytes;

  /// 单请求级磁盘断点续传开关覆盖；为 `null` 时继承 `CacheManagerConfig.enableResumableDownload`。
  ///
  /// Per-request disk-backed resumable download override; `null` inherits `CacheManagerConfig.enableResumableDownload`.
  final bool? enableResumableDownload;

  /// 将当前请求序列化为平台通道传输映射。
  ///
  /// Serializes this request to a map for platform channel transport.
  ///
  /// 返回 / Returns:
  /// 包含所有请求字段的键值映射 / A map containing all request fields.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'url': url,
      'customKey': customKey,
      'tag': tag,
      'fileExtension': fileExtension,
      'headers': headers,
      'ttlSeconds': ttlSeconds,
      'forceRefresh': forceRefresh,
      'fallbackToCacheOnError': fallbackToCacheOnError,
      'pinned': pinned,
      'checksumAlgorithm': checksumAlgorithm.wireValue,
      'expectedChecksum': expectedChecksum,
      'enableChunkedDownload': enableChunkedDownload,
      'chunkDownloadThreads': chunkDownloadThreads,
      'chunkSizeBytes': chunkSizeBytes,
      'enableResumableDownload': enableResumableDownload,
    };
  }

  /// 基于当前请求创建副本，并替换指定字段。
  ///
  /// Creates a copy of this request with selected fields replaced.
  ///
  /// 参数 / Parameters:
  /// - [url]: 可选的新下载 URL / Optional new URL.
  /// - [customKey]: 可选的新自定义缓存键 / Optional new custom cache key.
  /// - [tag]: 可选的新分组标签 / Optional new category tag.
  /// - [fileExtension]: 可选的新文件扩展名 / Optional new file extension.
  /// - [headers]: 可选的新 HTTP 请求头 / Optional new HTTP headers.
  /// - [ttlSeconds]: 可选的新 TTL（秒）/ Optional new TTL in seconds.
  /// - [forceRefresh]: 可选的新强制刷新标志 / Optional new forceRefresh flag.
  /// - [fallbackToCacheOnError]: 可选的新失败回退标志 / Optional new fallbackToCacheOnError flag.
  /// - [pinned]: 可选的新置顶保护标志 / Optional new pinned flag.
  /// - [checksumAlgorithm]: 可选的新校验算法 / Optional new checksum algorithm.
  /// - [expectedChecksum]: 可选的新期望校验值 / Optional new expected checksum.
  /// - [enableChunkedDownload]: 可选的新分片下载开关 / Optional new chunked download override.
  /// - [chunkDownloadThreads]: 可选的新分片并发线程数 / Optional new chunk thread count override.
  /// - [chunkSizeBytes]: 可选的新单分片字节大小 / Optional new chunk size override.
  /// - [enableResumableDownload]: 可选的新断点续传开关 / Optional new resumable download override.
  ///
  /// 返回 / Returns:
  /// 应用替换字段后的新 [CacheRequest] 实例 / A new [CacheRequest] instance with updated fields.
  CacheRequest copyWith({
    String? url,
    String? customKey,
    String? tag,
    String? fileExtension,
    Map<String, String>? headers,
    int? ttlSeconds,
    bool? forceRefresh,
    bool? fallbackToCacheOnError,
    bool? pinned,
    CacheChecksumAlgorithm? checksumAlgorithm,
    String? expectedChecksum,
    bool? enableChunkedDownload,
    int? chunkDownloadThreads,
    int? chunkSizeBytes,
    bool? enableResumableDownload,
  }) {
    return CacheRequest(
      url: url ?? this.url,
      customKey: customKey ?? this.customKey,
      tag: tag ?? this.tag,
      fileExtension: fileExtension ?? this.fileExtension,
      headers: headers ?? this.headers,
      ttlSeconds: ttlSeconds ?? this.ttlSeconds,
      forceRefresh: forceRefresh ?? this.forceRefresh,
      fallbackToCacheOnError:
          fallbackToCacheOnError ?? this.fallbackToCacheOnError,
      pinned: pinned ?? this.pinned,
      checksumAlgorithm: checksumAlgorithm ?? this.checksumAlgorithm,
      expectedChecksum: expectedChecksum ?? this.expectedChecksum,
      enableChunkedDownload:
          enableChunkedDownload ?? this.enableChunkedDownload,
      chunkDownloadThreads: chunkDownloadThreads ?? this.chunkDownloadThreads,
      chunkSizeBytes: chunkSizeBytes ?? this.chunkSizeBytes,
      enableResumableDownload:
          enableResumableDownload ?? this.enableResumableDownload,
    );
  }
}
