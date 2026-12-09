import Foundation

/// 不可变配置快照，便于无锁传递至下载与索引逻辑。
///
/// Immutable configuration snapshot for lock-free reads across storage and download components.
internal struct CacheConfigSnapshot {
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
