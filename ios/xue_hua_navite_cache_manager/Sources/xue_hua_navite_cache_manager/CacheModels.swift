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

/// 持久化在 `cache_index_v1.json` 中的索引容器。
///
/// JSON container persisted in `cache_index_v1.json`.
internal struct IndexContainer: Codable {
  var hitCount: Int64
  var missCount: Int64
  var evictionCount: Int64
  var entries: [CacheRecord]
}

/// 单个分片的线程安全断点状态模型（内部加锁消除 `onData` 与 `flushMeta` 的数据竞态）。
///
/// Thread-safe single-chunk checkpoint metadata protecting `downloaded` against concurrent reads/writes.
internal final class ChunkMeta: Codable, @unchecked Sendable {
  private enum CodingKeys: String, CodingKey {
    case index
    case start
    case end
    case downloaded
  }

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
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.index = try container.decode(Int.self, forKey: .index)
    self.start = try container.decode(Int64.self, forKey: .start)
    self.end = try container.decode(Int64.self, forKey: .end)
    self._downloaded = try container.decode(Int64.self, forKey: .downloaded)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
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

/// 持久化在 `<key>.partial.meta` 中的未完成下载断点元数据（所有可变状态受锁保护）。
///
/// Persistent partial download metadata stored in `<key>.partial.meta` with synchronized accessors.
internal final class PartialDownloadMeta: Codable, @unchecked Sendable {
  private enum CodingKeys: String, CodingKey {
    case version
    case key
    case url
    case totalBytes
    case contentType
    case eTag
    case lastModified
    case cacheControl
    case updatedAtMs
    case expiresAtMs
    case chunks
  }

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
    let container = try decoder.container(keyedBy: CodingKeys.self)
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
    var container = encoder.container(keyedBy: CodingKeys.self)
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

/// 滑动窗口 EWMA 下载速率平滑计算器。
///
/// Sliding-window EWMA real-time download speed tracker.
internal final class SpeedTracker: @unchecked Sendable {
  private let lock = NSLock()
  private var lastBytes: Int64
  private var lastSampleMs: Int64
  private var ewmaSpeed: Double = 0.0

  init(initialBytes: Int64) {
    self.lastBytes = initialBytes
    self.lastSampleMs = Int64(Date().timeIntervalSince1970 * 1000)
  }

  /// 采样当前累计字节数并返回平滑速率（字节/秒）/ Samples cumulative bytes and returns smoothed bytes/sec.
  func sample(currentBytes: Int64) -> Int64 {
    lock.lock()
    defer { lock.unlock() }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let dt = now - lastSampleMs
    if dt >= 250 {
      let delta = max(0, currentBytes - lastBytes)
      let instant = Double(delta) * 1000.0 / Double(dt)
      ewmaSpeed = ewmaSpeed <= 0 ? instant : (ewmaSpeed * 0.65 + instant * 0.35)
      lastBytes = currentBytes
      lastSampleMs = now
    }
    return max(0, Int64(ewmaSpeed))
  }
}

/// 支持按缓存键立即唤醒取消的连接许可池。
///
/// Global HTTP connection permit pool that tracks waiters per cache key so pause/cancel
/// immediately wakes and exits queued chunk requests.
internal final class ConnectionPermitPool: @unchecked Sendable {
  private struct Waiter {
    let key: String
    let callback: (Bool) -> Void
  }

  private let lock = NSLock()
  private var maxPermits: Int
  private var inUsePermits: Int = 0
  private var pendingWaiters: [Waiter] = []

  init(maxPermits: Int) {
    self.maxPermits = max(1, maxPermits)
  }

  /// 动态平滑更新连接数上限 / Dynamically updates the maximum permit limit.
  func updateLimit(_ newLimit: Int) {
    var granted: [(Bool) -> Void] = []
    lock.lock()
    maxPermits = max(1, newLimit)
    while inUsePermits < maxPermits && !pendingWaiters.isEmpty {
      inUsePermits += 1
      granted.append(pendingWaiters.removeFirst().callback)
    }
    lock.unlock()
    granted.forEach { $0(true) }
  }

  /// 申请一个连接许可；若成功回调 `true`，若在等待期间被暂停/取消则回调 `false` / Acquires a permit.
  func acquire(forKey key: String, _ callback: @escaping (Bool) -> Void) {
    lock.lock()
    if inUsePermits < maxPermits {
      inUsePermits += 1
      lock.unlock()
      callback(true)
    } else {
      pendingWaiters.append(Waiter(key: key, callback: callback))
      lock.unlock()
    }
  }

  /// 立即移除并唤醒指定缓存键的所有等待项（以取消状态 `false` 退出）/ Immediately wakes waiters for `key` with `false`.
  func cancelWaiters(forKey key: String) {
    var canceledCallbacks: [(Bool) -> Void] = []
    lock.lock()
    var remaining: [Waiter] = []
    for waiter in pendingWaiters {
      if waiter.key == key {
        canceledCallbacks.append(waiter.callback)
      } else {
        remaining.append(waiter)
      }
    }
    pendingWaiters = remaining
    lock.unlock()
    canceledCallbacks.forEach { $0(false) }
  }

  /// 归还一个已获取的连接许可并唤醒下一位等待者 / Releases one permit and wakes the next waiter.
  func release() {
    var nextCallback: ((Bool) -> Void)?
    lock.lock()
    inUsePermits = max(0, inUsePermits - 1)
    if inUsePermits < maxPermits && !pendingWaiters.isEmpty {
      inUsePermits += 1
      nextCallback = pendingWaiters.removeFirst().callback
    }
    lock.unlock()
    nextCallback?(true)
  }
}

/// 活跃下载任务控制与合并等待句柄。
///
/// Active in-flight download coordination handle.
internal final class InFlightDownload {
  var waiters: [(Result<WireCacheFetchResult, Error>) -> Void] = []
  var activeTasks: [Int: URLSessionTask] = [:]
  var paused = false
  var canceled = false
  var deletePartialOnCancel = true
  var lastActivityMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  var isStopped: Bool { paused || canceled }
}

/// 单个流式 HTTP 任务的回调路由句柄。
///
/// Per-task streaming delegate callback state.
internal final class StreamTaskState {
  let key: String
  let onResponse: (HTTPURLResponse, @escaping (URLSession.ResponseDisposition) -> Void) -> Void
  let onData: (Data) -> Void
  let onComplete: (Error?) -> Void

  init(
    key: String,
    onResponse: @escaping (HTTPURLResponse, @escaping (URLSession.ResponseDisposition) -> Void) -> Void,
    onData: @escaping (Data) -> Void,
    onComplete: @escaping (Error?) -> Void
  ) {
    self.key = key
    self.onResponse = onResponse
    self.onData = onData
    self.onComplete = onComplete
  }
}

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

internal extension WireCacheChecksumAlgorithm {
  var wireString: String {
    switch self {
    case .none: return "none"
    case .md5: return "md5"
    case .sha256: return "sha256"
    }
  }

  static func fromString(_ raw: String) -> WireCacheChecksumAlgorithm {
    switch raw.lowercased() {
    case "md5": return .md5
    case "sha256": return .sha256
    default: return .none
    }
  }
}

internal extension WireCacheEvictionPolicy {
  var wireString: String {
    switch self {
    case .lru: return "lru"
    case .lfu: return "lfu"
    case .fifo: return "fifo"
    case .ttlOnly: return "ttlOnly"
    }
  }
}
