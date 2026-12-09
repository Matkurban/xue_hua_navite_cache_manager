import Foundation

/// 已提交磁盘缓存条目的内存与 JSON 持久化模型。
///
/// In-memory and JSON-serializable model representing a committed disk cache entry.
internal struct CacheRecord: Codable {
  let key: String
  let url: String
  var filePath: String
  let sizeBytes: Int64
  let createdAtMs: Int64
  var lastAccessedAtMs: Int64
  var expiresAtMs: Int64
  var hitCount: Int64
  var tag: String?
  var mimeType: String?
  var eTag: String?
  var lastModified: String?
  var checksum: String?
  var checksumAlgorithm: String
  var pinned: Bool

  /// 判断当前缓存条目是否已过期 / Returns whether this cache record has expired at `nowMs`.
  func isExpired(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
    return expiresAtMs > 0 && nowMs > expiresAtMs
  }

  /// 转换为 Pigeon 传输层 `WireCacheEntry` / Converts this record to `WireCacheEntry`.
  func toWire() -> WireCacheEntry {
    return WireCacheEntry(
      key: key,
      url: url,
      filePath: filePath,
      sizeBytes: sizeBytes,
      createdAtMs: createdAtMs,
      lastAccessedAtMs: lastAccessedAtMs,
      expiresAtMs: expiresAtMs,
      hitCount: hitCount,
      tag: tag,
      mimeType: mimeType,
      eTag: eTag,
      lastModified: lastModified,
      checksum: checksum,
      checksumAlgorithm: WireCacheChecksumAlgorithm.fromString(checksumAlgorithm),
      pinned: pinned
    )
  }
}
