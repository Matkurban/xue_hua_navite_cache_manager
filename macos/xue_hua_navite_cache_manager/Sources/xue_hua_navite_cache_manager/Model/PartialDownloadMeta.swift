import Foundation

/// 持久化在 `<key>.partial.meta` 中的未完成下载断点元数据（所有可变状态受锁保护）。
///
/// Persistent partial download metadata stored in `<key>.partial.meta` with synchronized accessors.
internal final class PartialDownloadMeta: Codable, @unchecked Sendable {
  private let lock = NSLock()
  var version: Int = 1
  let key: String
  let url: String
  let totalBytes: Int64
  let contentType: String?
  let eTag: String?
  let lastModified: String?
  let cacheControl: String?
  private var _updatedAtMs: Int64
  private var _expiresAtMs: Int64
  let chunks: [ChunkMeta]

  init(
    key: String,
    url: String,
    totalBytes: Int64,
    contentType: String?,
    eTag: String?,
    lastModified: String?,
    cacheControl: String?,
    updatedAtMs: Int64,
    expiresAtMs: Int64,
    chunks: [ChunkMeta]
  ) {
    self.key = key
    self.url = url
    self.totalBytes = totalBytes
    self.contentType = contentType
    self.eTag = eTag
    self.lastModified = lastModified
    self.cacheControl = cacheControl
    self._updatedAtMs = updatedAtMs
    self._expiresAtMs = expiresAtMs
    self.chunks = chunks
  }

  required init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: PartialDownloadMetaCodingKey.self)
    self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
    self.key = try container.decode(String.self, forKey: .key)
    self.url = try container.decode(String.self, forKey: .url)
    self.totalBytes = try container.decode(Int64.self, forKey: .totalBytes)
    self.contentType = try container.decodeIfPresent(String.self, forKey: .contentType)
    self.eTag = try container.decodeIfPresent(String.self, forKey: .eTag)
    self.lastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
    self.cacheControl = try container.decodeIfPresent(String.self, forKey: .cacheControl)
    self._updatedAtMs = try container.decode(Int64.self, forKey: .updatedAtMs)
    self._expiresAtMs = try container.decode(Int64.self, forKey: .expiresAtMs)
    self.chunks = try container.decode([ChunkMeta].self, forKey: .chunks)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: PartialDownloadMetaCodingKey.self)
    lock.lock()
    let upd = _updatedAtMs
    let exp = _expiresAtMs
    lock.unlock()
    try container.encode(version, forKey: .version)
    try container.encode(key, forKey: .key)
    try container.encode(url, forKey: .url)
    try container.encode(totalBytes, forKey: .totalBytes)
    try container.encodeIfPresent(contentType, forKey: .contentType)
    try container.encodeIfPresent(eTag, forKey: .eTag)
    try container.encodeIfPresent(lastModified, forKey: .lastModified)
    try container.encodeIfPresent(cacheControl, forKey: .cacheControl)
    try container.encode(upd, forKey: .updatedAtMs)
    try container.encode(exp, forKey: .expiresAtMs)
    try container.encode(chunks, forKey: .chunks)
  }

  var updatedAtMs: Int64 {
    lock.lock()
    defer { lock.unlock() }
    return _updatedAtMs
  }

  var expiresAtMs: Int64 {
    lock.lock()
    defer { lock.unlock() }
    return _expiresAtMs
  }

  /// 线程安全更新刷新与过期时间戳 / Thread-safely updates timestamps.
  func updateTimestamps(updatedAtMs: Int64, expiresAtMs: Int64) {
    lock.lock()
    _updatedAtMs = updatedAtMs
    _expiresAtMs = expiresAtMs
    lock.unlock()
  }

  /// 汇总所有分片已下载字节数 / Sums downloaded bytes across all chunks.
  var downloadedBytes: Int64 {
    chunks.reduce(0) { $0 + min($1.getDownloaded(), $1.length) }
  }

  /// 统计已完成分片数 / Counts completed chunks.
  var completedChunks: Int {
    chunks.filter { $0.isComplete }.count
  }

  /// 转换为 Pigeon `WireCacheIncompleteDownload` / Converts to Pigeon `WireCacheIncompleteDownload`.
  func toWire() -> WireCacheIncompleteDownload {
    lock.lock()
    let upd = _updatedAtMs
    let exp = _expiresAtMs
    lock.unlock()
    return WireCacheIncompleteDownload(
      key: key,
      url: url,
      totalBytes: totalBytes,
      downloadedBytes: downloadedBytes,
      totalChunks: Int64(chunks.count),
      completedChunks: Int64(completedChunks),
      eTag: eTag,
      lastModified: lastModified,
      updatedAtMs: upd,
      expiresAtMs: exp
    )
  }
}
