import Foundation

/// 单个分片的线程安全断点状态模型（内部加锁消除 `onData` 与 `flushMeta` 的数据竞态）。
///
/// Thread-safe single-chunk checkpoint metadata protecting `downloaded` against concurrent reads/writes.
internal final class ChunkMeta: Codable, @unchecked Sendable {
  private let lock = NSLock()
  let index: Int
  let start: Int64
  let end: Int64
  private var _downloaded: Int64

  init(index: Int, start: Int64, end: Int64, downloaded: Int64 = 0) {
    self.index = index
    self.start = start
    self.end = end
    self._downloaded = downloaded
  }

  required init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: ChunkMetaCodingKey.self)
    self.index = try container.decode(Int.self, forKey: .index)
    self.start = try container.decode(Int64.self, forKey: .start)
    self.end = try container.decode(Int64.self, forKey: .end)
    self._downloaded = try container.decode(Int64.self, forKey: .downloaded)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: ChunkMetaCodingKey.self)
    try container.encode(index, forKey: .index)
    try container.encode(start, forKey: .start)
    try container.encode(end, forKey: .end)
    try container.encode(getDownloaded(), forKey: .downloaded)
  }

  /// 当前分片字节总长度 / Total byte length of this chunk.
  var length: Int64 { max(0, end - start + 1) }

  /// 线程安全读取已下载字节数 / Thread-safely reads the downloaded byte count.
  func getDownloaded() -> Int64 {
    lock.lock()
    defer { lock.unlock() }
    return _downloaded
  }

  /// 线程安全递增已下载字节数并返回递增后的值 / Thread-safely increments `downloaded` and returns the new value.
  @discardableResult
  func addDownloaded(_ delta: Int64) -> Int64 {
    lock.lock()
    defer { lock.unlock() }
    _downloaded += delta
    return _downloaded
  }

  /// 线程安全设置已下载字节数 / Thread-safely sets `downloaded`.
  func setDownloaded(_ value: Int64) {
    lock.lock()
    defer { lock.unlock() }
    _downloaded = value
  }

  /// 判断分片是否已完整下载 / Returns whether this chunk is complete.
  var isComplete: Bool { getDownloaded() >= length }
}
