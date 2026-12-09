import Foundation

/// 配置变更摘要 / Structural change summary produced by `CacheConfig.applyWireConfig(_:)`.
internal struct CacheConfigApplyResult {
  let previousSubdirectory: String
  let currentSubdirectory: String
  let subdirectoryChanged: Bool
  let maxConcurrentDownloads: Int
  let maxTotalDownloadConnections: Int
  let autoTrimOnWrite: Bool
}
