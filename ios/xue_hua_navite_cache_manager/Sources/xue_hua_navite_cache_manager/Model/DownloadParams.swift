import Foundation

/// 单次下载请求的标准化参数包。
///
/// Normalized parameters for a single download request.
internal struct DownloadParams: @unchecked Sendable {
  let startMs: Int64
  let urlString: String
  let requestURL: URL
  let key: String
  let tag: String?
  let fileExtension: String?
  let headers: [String: String]
  let ttlOverride: Int64?
  let forceRefresh: Bool
  let fallbackToCacheOnError: Bool
  let pinned: Bool
  let checksumAlgorithm: WireCacheChecksumAlgorithm
  let expectedChecksum: String?
  let existingRecord: CacheRecord?
  let enableChunked: Bool
  let enableResumable: Bool
  let threads: Int
  let chunkSize: Int64
}
