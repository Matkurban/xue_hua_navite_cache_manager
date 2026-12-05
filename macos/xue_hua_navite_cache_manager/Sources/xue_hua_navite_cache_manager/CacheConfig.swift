import Foundation

/// macOS 缓存管理器线程安全配置容器。
///
/// Thread-safe configuration container for the macOS native cache manager.
///
/// 统一托管磁盘配额、TTL、淘汰策略、HTTP 超时与默认请求头，以及 v1.4.0 多线程分片下载与断点续传参数，
/// 所有读写均通过内部 `NSLock` 保护以兼容同步与异步访问。
///
/// Manages disk quotas, TTLs, eviction policy, HTTP timeouts, default headers, and v1.4.0
/// chunked/resumable download settings behind an internal `NSLock` for thread-safe access.
internal final class CacheConfig: @unchecked Sendable {
  /// 不可变配置快照，便于无锁传递至下载与索引逻辑 / Immutable configuration snapshot.
  internal struct Snapshot {
    let maxDiskCacheBytes: Int64
    let maxEntries: Int
    let defaultTtlSeconds: Int64
    let evictionPolicy: String
    let cacheSubdirectory: String
    let maxConcurrentDownloads: Int
    let connectTimeoutMs: Int
    let readTimeoutMs: Int
    let defaultHeaders: [String: String]
    let respectHttpCacheHeaders: Bool
    let autoTrimOnWrite: Bool
    let enableChunkedDownload: Bool
    let chunkDownloadThreads: Int
    let minChunkedDownloadBytes: Int64
    let chunkSizeBytes: Int64
    let enableResumableDownload: Bool
    let maxChunkRetries: Int
    let chunkRetryDelayMs: Int64
    let incompleteDownloadTtlSeconds: Int64
    let maxTotalDownloadConnections: Int
  }

  /// 配置变更摘要 / Structural change summary produced by `applyWireConfig(_:)`.
  internal struct ApplyResult {
    let previousSubdirectory: String
    let currentSubdirectory: String
    let subdirectoryChanged: Bool
    let maxConcurrentDownloads: Int
    let maxTotalDownloadConnections: Int
    let autoTrimOnWrite: Bool
  }

  private let lock = NSLock()
  private var maxDiskCacheBytes: Int64 = 500 * 1024 * 1024
  private var maxEntries: Int = 20000
  private var defaultTtlSeconds: Int64 = 7 * 24 * 3600
  private var evictionPolicy: String = "lru"
  private var cacheSubdirectory: String = "xue_hua_network_cache"
  private var maxConcurrentDownloads: Int = 4
  private var connectTimeoutMs: Int = 15000
  private var readTimeoutMs: Int = 30000
  private var defaultHeaders: [String: String] = [:]
  private var respectHttpCacheHeaders: Bool = true
  private var autoTrimOnWrite: Bool = true

  private var enableChunkedDownload: Bool = true
  private var chunkDownloadThreads: Int = 3
  private var minChunkedDownloadBytes: Int64 = 1 * 1024 * 1024
  private var chunkSizeBytes: Int64 = 2 * 1024 * 1024
  private var enableResumableDownload: Bool = true
  private var maxChunkRetries: Int = 3
  private var chunkRetryDelayMs: Int64 = 500
  private var incompleteDownloadTtlSeconds: Int64 = 24 * 3600
  private var maxTotalDownloadConnections: Int = 12

  /// 读取当前完整配置的不可变快照 / Captures an immutable snapshot of the current configuration.
  func snapshot() -> Snapshot {
    lock.lock()
    defer { lock.unlock() }
    return Snapshot(
      maxDiskCacheBytes: maxDiskCacheBytes,
      maxEntries: maxEntries,
      defaultTtlSeconds: defaultTtlSeconds,
      evictionPolicy: evictionPolicy,
      cacheSubdirectory: cacheSubdirectory,
      maxConcurrentDownloads: maxConcurrentDownloads,
      connectTimeoutMs: connectTimeoutMs,
      readTimeoutMs: readTimeoutMs,
      defaultHeaders: defaultHeaders,
      respectHttpCacheHeaders: respectHttpCacheHeaders,
      autoTrimOnWrite: autoTrimOnWrite,
      enableChunkedDownload: enableChunkedDownload,
      chunkDownloadThreads: chunkDownloadThreads,
      minChunkedDownloadBytes: minChunkedDownloadBytes,
      chunkSizeBytes: chunkSizeBytes,
      enableResumableDownload: enableResumableDownload,
      maxChunkRetries: maxChunkRetries,
      chunkRetryDelayMs: chunkRetryDelayMs,
      incompleteDownloadTtlSeconds: incompleteDownloadTtlSeconds,
      maxTotalDownloadConnections: maxTotalDownloadConnections
    )
  }

  /// 快速读取当前缓存子目录名称 / Returns the current cache subdirectory name.
  func currentSubdirectory() -> String {
    lock.lock()
    defer { lock.unlock() }
    return cacheSubdirectory
  }

  /// 应用 Pigeon 传输层配置对象并返回变更摘要 / Applies a Pigeon wire config and returns structural diffs.
  func applyWireConfig(_ wire: WireCacheManagerConfig) -> ApplyResult {
    lock.lock()
    defer { lock.unlock() }
    let prevSubdir = cacheSubdirectory
    let trimmedSubdir = wire.cacheSubdirectory.trimmingCharacters(in: .whitespaces)
    let nextSubdir = trimmedSubdir.isEmpty ? prevSubdir : trimmedSubdir

    maxDiskCacheBytes = wire.maxDiskCacheBytes
    maxEntries = max(1, Int(wire.maxEntries))
    defaultTtlSeconds = wire.defaultTtlSeconds
    evictionPolicy = wire.evictionPolicy.wireString
    cacheSubdirectory = nextSubdir
    maxConcurrentDownloads = max(1, Int(wire.maxConcurrentDownloads))
    connectTimeoutMs = max(1, Int(wire.connectTimeoutMs))
    readTimeoutMs = max(1, Int(wire.readTimeoutMs))
    defaultHeaders = wire.defaultHeaders
    respectHttpCacheHeaders = wire.respectHttpCacheHeaders
    autoTrimOnWrite = wire.autoTrimOnWrite

    enableChunkedDownload = wire.enableChunkedDownload
    chunkDownloadThreads = max(1, Int(wire.chunkDownloadThreads))
    minChunkedDownloadBytes = max(1, wire.minChunkedDownloadBytes)
    chunkSizeBytes = max(64 * 1024, wire.chunkSizeBytes)
    enableResumableDownload = wire.enableResumableDownload
    maxChunkRetries = max(0, Int(wire.maxChunkRetries))
    chunkRetryDelayMs = max(0, wire.chunkRetryDelayMs)
    incompleteDownloadTtlSeconds = max(0, wire.incompleteDownloadTtlSeconds)
    maxTotalDownloadConnections = max(1, Int(wire.maxTotalDownloadConnections))

    return ApplyResult(
      previousSubdirectory: prevSubdir,
      currentSubdirectory: nextSubdir,
      subdirectoryChanged: prevSubdir != nextSubdir,
      maxConcurrentDownloads: maxConcurrentDownloads,
      maxTotalDownloadConnections: maxTotalDownloadConnections,
      autoTrimOnWrite: autoTrimOnWrite
    )
  }
}
