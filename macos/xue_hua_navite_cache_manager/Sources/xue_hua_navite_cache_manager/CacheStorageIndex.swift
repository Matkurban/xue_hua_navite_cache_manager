import Foundation

/// macOS 磁盘缓存索引、配额淘汰、防抖持久化与 `.partial` 断点文件存储管理器。
///
/// Manages the macOS disk cache index, quota eviction, debounced persistence, and
/// `.partial`/`.partial.meta` checkpoint lifecycle (including orphan cleanup).
internal final class CacheStorageIndex: @unchecked Sendable {
  private let config: CacheConfig
  private let isKeyActive: (String) -> Bool

  private let indexLock = NSLock()
  private let persistQueue = DispatchQueue(
    label: "com.kurban.xue_hua_navite_cache_manager.macos.persist",
    qos: .utility
  )
  private var pendingPersistWorkItem: DispatchWorkItem?

  private var entries: [String: CacheRecord] = [:]
  private var totalCachedBytes: Int64 = 0
  private var hitCount: Int64 = 0
  private var missCount: Int64 = 0
  private var evictionCount: Int64 = 0
  private var indexLoaded: Bool = false

  init(config: CacheConfig, isKeyActive: @escaping (String) -> Bool) {
    self.config = config
    self.isKeyActive = isKeyActive
  }

  /// 解析当前（或指定）子目录对应的缓存根 URL（`~/Library/Caches/<BundleID>/<subdir>`）。
  ///
  /// Resolves the macOS cache root URL under `~/Library/Caches/<BundleID>/<subdir>`.
  func resolveCacheRootURL(subdirectory: String? = nil) -> URL {
    let sub = subdirectory ?? config.currentSubdirectory()
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    let bundleId = Bundle.main.bundleIdentifier ?? "com.kurban.xue_hua_navite_cache_manager"
    return base
      .appendingPathComponent(bundleId, isDirectory: true)
      .appendingPathComponent(sub, isDirectory: true)
  }

  /// 获取并确保缓存根目录存在 / Ensures the cache root directory exists.
  func getCacheRootURL() -> URL {
    let dir = resolveCacheRootURL()
    if !FileManager.default.fileExists(atPath: dir.path) {
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    return dir
  }

  func getIndexURL(subdirectory: String? = nil) -> URL {
    return resolveCacheRootURL(subdirectory: subdirectory).appendingPathComponent("cache_index_v1.json")
  }

  func getPartialURL(forKey key: String) -> URL {
    return getCacheRootURL().appendingPathComponent("\(key).partial")
  }

  func getPartialMetaURL(forKey key: String) -> URL {
    return getCacheRootURL().appendingPathComponent("\(key).partial.meta")
  }

  /// 原子写入 `<key>.partial.meta` 断点元数据 / Atomically writes `<key>.partial.meta`.
  func writePartialMetaAtomic(_ meta: PartialDownloadMeta) {
    let metaURL = getPartialMetaURL(forKey: meta.key)
    let tmpURL = getCacheRootURL().appendingPathComponent("\(meta.key).partial.meta.tmp")
    if let data = try? JSONEncoder().encode(meta) {
      try? data.write(to: tmpURL, options: .atomic)
      try? FileManager.default.removeItem(at: metaURL)
      if (try? FileManager.default.moveItem(at: tmpURL, to: metaURL)) == nil {
        try? data.write(to: metaURL, options: .atomic)
        try? FileManager.default.removeItem(at: tmpURL)
      }
    }
  }

  /// 读取并解析 `<key>.partial.meta` / Reads and decodes `<key>.partial.meta`.
  func readPartialMeta(forKey key: String) -> PartialDownloadMeta? {
    let url = getPartialMetaURL(forKey: key)
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(PartialDownloadMeta.self, from: data)
  }

  /// 删除指定缓存键关联的所有临时断点文件 / Removes all partial files associated with `key`.
  func deletePartialFiles(forKey key: String) {
    try? FileManager.default.removeItem(at: getPartialURL(forKey: key))
    try? FileManager.default.removeItem(at: getPartialMetaURL(forKey: key))
    try? FileManager.default.removeItem(
      at: getCacheRootURL().appendingPathComponent("\(key).partial.meta.tmp")
    )
  }

  /// 判断断点元数据是否无效或已过期 / Returns whether a checkpoint is missing, mismatched, or expired.
  func isPartialNullOrExpired(
    meta: PartialDownloadMeta?,
    fileSize: Int64,
    now: Int64,
    ttlMs: Int64
  ) -> Bool {
    guard let meta else { return true }
    if fileSize != meta.totalBytes { return true }
    if meta.expiresAtMs > 0 && now > meta.expiresAtMs { return true }
    if ttlMs >= 0 && (now - meta.updatedAtMs) > ttlMs { return true }
    return false
  }

  /// 清理过期断点以及无对应 `.partial.meta` 的非活跃孤立 `.partial` 与 `.partial.meta.tmp` 文件。
  ///
  /// Cleans up expired checkpoints and orphaned non-active `.partial` / `.partial.meta.tmp` files.
  @discardableResult
  func cleanupExpiredPartialFiles() -> Int {
    let rootURL = getCacheRootURL()
    guard let urls = try? FileManager.default.contentsOfDirectory(
      at: rootURL,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    ) else { return 0 }

    let snap = config.snapshot()
    let ttlMs = snap.incompleteDownloadTtlSeconds * 1000
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    var removed = 0
    var validMetaKeys = Set<String>()

    for url in urls {
      let name = url.lastPathComponent
      guard name.hasSuffix(".partial.meta") else { continue }
      let key = String(name.dropLast(".partial.meta".count))
      if isKeyActive(key) {
        validMetaKeys.insert(key)
        continue
      }
      let partialPath = getPartialURL(forKey: key).path
      let fileSize = (try? FileManager.default.attributesOfItem(atPath: partialPath)[.size] as? NSNumber)?.int64Value ?? -1
      let meta = readPartialMeta(forKey: key)
      if isPartialNullOrExpired(meta: meta, fileSize: fileSize, now: now, ttlMs: ttlMs) {
        deletePartialFiles(forKey: key)
        removed += 1
      } else {
        validMetaKeys.insert(key)
      }
    }

    // 清理无对应 .meta 的非活跃孤立 .partial 与 .partial.meta.tmp
    for url in urls {
      let name = url.lastPathComponent
      if name.hasSuffix(".partial") {
        let key = String(name.dropLast(".partial".count))
        if !isKeyActive(key) && !validMetaKeys.contains(key) {
          if (try? FileManager.default.removeItem(at: url)) != nil {
            removed += 1
          }
        }
      } else if name.hasSuffix(".partial.meta.tmp") {
        let key = String(name.dropLast(".partial.meta.tmp".count))
        if !isKeyActive(key) {
          if (try? FileManager.default.removeItem(at: url)) != nil {
            removed += 1
          }
        }
      }
    }
    return removed
  }

  /// 列出磁盘上所有有效未完成断点记录 / Lists all valid incomplete download checkpoints on disk.
  func listIncompleteDownloads() -> [WireCacheIncompleteDownload] {
    ensureIndexLoaded()
    cleanupExpiredPartialFiles()
    let rootURL = getCacheRootURL()
    guard let urls = try? FileManager.default.contentsOfDirectory(
      at: rootURL,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    ) else { return [] }

    var results: [WireCacheIncompleteDownload] = []
    for url in urls {
      let name = url.lastPathComponent
      guard name.hasSuffix(".partial.meta") else { continue }
      let key = String(name.dropLast(".partial.meta".count))
      guard let meta = readPartialMeta(forKey: key) else { continue }
      let partialPath = getPartialURL(forKey: key).path
      let size = (try? FileManager.default.attributesOfItem(atPath: partialPath)[.size] as? NSNumber)?.int64Value ?? -1
      guard size == meta.totalBytes else { continue }
      results.append(meta.toWire())
    }
    results.sort { $0.updatedAtMs > $1.updatedAtMs }
    return results
  }

  /// 清理所有非进行中的未完成断点文件（含孤立 `.partial` 与 `.partial.meta.tmp`）/ Clears all non-active partial files.
  func clearIncompleteDownloads() -> Int64 {
    ensureIndexLoaded()
    let rootURL = getCacheRootURL()
    guard let urls = try? FileManager.default.contentsOfDirectory(
      at: rootURL,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    ) else { return 0 }

    var keysToClean = Set<String>()
    for url in urls {
      let name = url.lastPathComponent
      let key: String?
      if name.hasSuffix(".partial.meta") {
        key = String(name.dropLast(".partial.meta".count))
      } else if name.hasSuffix(".partial.meta.tmp") {
        key = String(name.dropLast(".partial.meta.tmp".count))
      } else if name.hasSuffix(".partial") {
        key = String(name.dropLast(".partial".count))
      } else {
        key = nil
      }
      if let key, !isKeyActive(key) {
        keysToClean.insert(key)
      }
    }

    var removed: Int64 = 0
    for key in keysToClean {
      deletePartialFiles(forKey: key)
      removed += 1
    }
    return removed
  }

  /// 确保磁盘索引已加载到内存 / Ensures the disk index is loaded into memory.
  func ensureIndexLoaded() {
    _ = getCacheRootURL()
    indexLock.lock()
    if indexLoaded {
      indexLock.unlock()
      return
    }
    indexLoaded = true
    entries.removeAll()
    totalCachedBytes = 0
    let indexURL = getIndexURL()
    if let data = try? Data(contentsOf: indexURL),
       let container = try? JSONDecoder().decode(IndexContainer.self, from: data) {
      hitCount = container.hitCount
      missCount = container.missCount
      evictionCount = container.evictionCount
      for record in container.entries {
        if let validPath = resolveExistingFilePath(record) {
          var updated = record
          updated.filePath = validPath
          entries[updated.key] = updated
          totalCachedBytes += updated.sizeBytes
        }
      }
    }
    recoverOrphanedFilesOnDiskLocked()
    indexLock.unlock()
    cleanupExpiredPartialFiles()
  }

  /// 在缓存子目录变更后刷盘并重载索引 / Flushes the old subdirectory index and reloads from the new one.
  func reloadIndexForDirectoryChange(previousSubdirectory: String) {
    flushIndexNow(subdirectory: previousSubdirectory)
    indexLock.lock()
    indexLoaded = false
    indexLock.unlock()
    ensureIndexLoaded()
  }

  private func resolveExistingFilePath(_ record: CacheRecord) -> String? {
    if FileManager.default.fileExists(atPath: record.filePath) {
      return record.filePath
    }
    let fileName = URL(fileURLWithPath: record.filePath).lastPathComponent
    if !fileName.isEmpty {
      let candidate = getCacheRootURL().appendingPathComponent(fileName).path
      if FileManager.default.fileExists(atPath: candidate) {
        return candidate
      }
    }
    return nil
  }

  private func recoverOrphanedFilesOnDiskLocked() {
    let rootURL = getCacheRootURL()
    guard let fileURLs = try? FileManager.default.contentsOfDirectory(
      at: rootURL,
      includingPropertiesForKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else { return }

    let defaultTtl = config.snapshot().defaultTtlSeconds
    var recoveredAny = false
    for fileURL in fileURLs {
      let fileName = fileURL.lastPathComponent
      if fileName == "cache_index_v1.json" ||
        fileName.hasSuffix(".partial") ||
        fileName.hasSuffix(".part") ||
        fileName.hasSuffix(".meta") ||
        fileName.hasSuffix(".tmp") ||
        fileName.hasSuffix(".hdr") ||
        fileName.hasSuffix(".json")
      {
        continue
      }
      let key = fileURL.deletingPathExtension().lastPathComponent
      if key.isEmpty || entries[key] != nil { continue }
      let values = try? fileURL.resourceValues(
        forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey]
      )
      let size = Int64(values?.fileSize ?? 0)
      if size <= 0 { continue }
      let createdMs = Int64((values?.creationDate ?? Date()).timeIntervalSince1970 * 1000)
      let modifiedMs = Int64((values?.contentModificationDate ?? Date()).timeIntervalSince1970 * 1000)
      let record = CacheRecord(
        key: key,
        url: "cached://\(key)",
        filePath: fileURL.path,
        sizeBytes: size,
        createdAtMs: createdMs,
        lastAccessedAtMs: modifiedMs,
        expiresAtMs: modifiedMs + defaultTtl * 1000,
        hitCount: 1,
        tag: "recovered",
        mimeType: "application/octet-stream",
        eTag: nil,
        lastModified: nil,
        checksum: nil,
        checksumAlgorithm: "none",
        pinned: false
      )
      entries[key] = record
      totalCachedBytes += size
      recoveredAny = true
    }
    if recoveredAny {
      schedulePersistIndexLocked(immediate: true)
    }
  }

  private func schedulePersistIndexLocked(immediate: Bool = false) {
    pendingPersistWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.flushIndexNow()
    }
    pendingPersistWorkItem = work
    if immediate {
      persistQueue.async(execute: work)
    } else {
      persistQueue.asyncAfter(deadline: .now() + 0.08, execute: work)
    }
  }

  /// 立即将内存索引原子持久化到磁盘 / Immediately flushes the in-memory index atomically to disk.
  func flushIndexNow(subdirectory: String? = nil) {
    indexLock.lock()
    let container = IndexContainer(
      hitCount: hitCount,
      missCount: missCount,
      evictionCount: evictionCount,
      entries: Array(entries.values)
    )
    indexLock.unlock()

    let rootURL = resolveCacheRootURL(subdirectory: subdirectory)
    if !FileManager.default.fileExists(atPath: rootURL.path) {
      try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }
    let indexURL = getIndexURL(subdirectory: subdirectory)
    if let data = try? JSONEncoder().encode(container) {
      try? data.write(to: indexURL, options: .atomic)
    }
  }

  /// 解析规范缓存键 / Resolves a custom key, existing key, or URL into a canonical cache key.
  func resolveKey(_ keyOrUrl: String, customKey: String? = nil) -> String {
    if let custom = customKey?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
      return custom
    }
    indexLock.lock()
    let exists = entries[keyOrUrl] != nil
    indexLock.unlock()
    if exists { return keyOrUrl }
    return CacheCryptoAndHttpUtils.computeHash(data: Data(keyOrUrl.utf8), algorithm: "sha256")
  }

  /// 检查新鲜缓存命中或返回已有记录 / Checks for a fresh hit or returns any existing on-disk record.
  func lookupForDownload(
    key: String,
    forceRefresh: Bool,
    tag: String?,
    pinned: Bool,
    startMs: Int64
  ) -> (hit: WireCacheFetchResult?, existing: CacheRecord?) {
    indexLock.lock()
    defer { indexLock.unlock() }
    if var found = entries[key], FileManager.default.fileExists(atPath: found.filePath) {
      if !forceRefresh && !found.isExpired(nowMs: startMs) {
        found.lastAccessedAtMs = startMs
        found.hitCount += 1
        if let tag { found.tag = tag }
        if pinned { found.pinned = true }
        entries[key] = found
        hitCount += 1
        schedulePersistIndexLocked()
        let result = WireCacheFetchResult(
          entry: found.toWire(),
          source: .cacheHit,
          httpStatusCode: nil,
          elapsedMs: Int64(Date().timeIntervalSince1970 * 1000) - startMs,
          usedChunkedDownload: false,
          resumedFromPartial: false,
          chunkCount: 1,
          threadsUsed: 1
        )
        return (result, found)
      }
      return (nil, found)
    }
    return (nil, nil)
  }

  /// 记录一次缓存未命中 / Increments the cache miss counter.
  func recordMiss() {
    indexLock.lock()
    missCount += 1
    indexLock.unlock()
  }

  /// 更新 304 Not Modified 重校验后的记录 / Updates cache metadata after a 304 response.
  func updateAfter304(
    key: String,
    existing: CacheRecord,
    now: Int64,
    ttlSec: Int64,
    newETag: String?,
    newLastModified: String?,
    tag: String?,
    pinned: Bool
  ) -> WireCacheEntry {
    var updated = existing
    indexLock.lock()
    updated.lastAccessedAtMs = now
    updated.expiresAtMs = now + ttlSec * 1000
    updated.hitCount += 1
    if let newETag { updated.eTag = newETag }
    if let newLastModified { updated.lastModified = newLastModified }
    if let tag { updated.tag = tag }
    if pinned { updated.pinned = true }
    entries[key] = updated
    schedulePersistIndexLocked(immediate: true)
    let wire = updated.toWire()
    indexLock.unlock()
    return wire
  }

  /// 写入或替换缓存记录并按需执行配额淘汰 / Inserts or updates a cache record and enforces quotas if enabled.
  func putRecord(_ record: CacheRecord, immediatePersist: Bool) -> WireCacheEntry {
    let snap = config.snapshot()
    indexLock.lock()
    if let old = entries[record.key] {
      totalCachedBytes = max(0, totalCachedBytes - old.sizeBytes)
      if old.filePath != record.filePath {
        try? FileManager.default.removeItem(atPath: old.filePath)
      }
    }
    entries[record.key] = record
    totalCachedBytes += record.sizeBytes
    if snap.autoTrimOnWrite {
      _ = enforceQuotaLocked(
        targetMaxBytes: snap.maxDiskCacheBytes,
        protectedKey: record.key,
        checkOnlyFastPath: true,
        snap: snap
      )
    }
    schedulePersistIndexLocked(immediate: immediatePersist)
    let wire = record.toWire()
    indexLock.unlock()
    return wire
  }

  func getFileEntry(key: String, ignoreExpired: Bool) -> WireCacheEntry? {
    indexLock.lock()
    defer { indexLock.unlock() }
    guard var record = entries[key] else {
      missCount += 1
      return nil
    }
    guard FileManager.default.fileExists(atPath: record.filePath) else {
      entries.removeValue(forKey: key)
      totalCachedBytes = max(0, totalCachedBytes - record.sizeBytes)
      missCount += 1
      schedulePersistIndexLocked()
      return nil
    }
    if ignoreExpired && record.isExpired() {
      missCount += 1
      return nil
    }
    record.lastAccessedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    record.hitCount += 1
    entries[key] = record
    hitCount += 1
    schedulePersistIndexLocked()
    return record.toWire()
  }

  func getReadablePath(key: String, ignoreExpired: Bool) -> String? {
    indexLock.lock()
    defer { indexLock.unlock() }
    if var record = entries[key], (!ignoreExpired || !record.isExpired()),
       FileManager.default.fileExists(atPath: record.filePath) {
      record.lastAccessedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
      record.hitCount += 1
      entries[key] = record
      hitCount += 1
      schedulePersistIndexLocked()
      return record.filePath
    }
    missCount += 1
    return nil
  }

  func containsKey(key: String, ignoreExpired: Bool) -> Bool {
    indexLock.lock()
    defer { indexLock.unlock() }
    guard let record = entries[key], FileManager.default.fileExists(atPath: record.filePath) else {
      return false
    }
    if ignoreExpired && record.isExpired() { return false }
    return true
  }

  func setPinned(key: String, pinned: Bool) -> Bool {
    indexLock.lock()
    defer { indexLock.unlock() }
    guard var record = entries[key] else { return false }
    record.pinned = pinned
    entries[key] = record
    schedulePersistIndexLocked()
    return true
  }

  func removeFile(key: String) -> Bool {
    indexLock.lock()
    defer { indexLock.unlock() }
    guard let removed = entries.removeValue(forKey: key) else { return false }
    totalCachedBytes = max(0, totalCachedBytes - removed.sizeBytes)
    try? FileManager.default.removeItem(atPath: removed.filePath)
    schedulePersistIndexLocked()
    return true
  }

  func removeByTag(tag: String) -> Int64 {
    indexLock.lock()
    defer { indexLock.unlock() }
    let matchingKeys = entries.values.filter { $0.tag == tag }.map { $0.key }
    for k in matchingKeys {
      if let removed = entries.removeValue(forKey: k) {
        totalCachedBytes = max(0, totalCachedBytes - removed.sizeBytes)
        try? FileManager.default.removeItem(atPath: removed.filePath)
      }
    }
    if !matchingKeys.isEmpty {
      schedulePersistIndexLocked()
    }
    return Int64(matchingKeys.count)
  }

  func removeExpired() -> Int64 {
    cleanupExpiredPartialFiles()
    indexLock.lock()
    defer { indexLock.unlock() }
    let count = removeExpiredLocked()
    if count > 0 {
      schedulePersistIndexLocked()
    }
    return Int64(count)
  }

  func trimToSize(maxBytes: Int64) -> Int64 {
    let snap = config.snapshot()
    indexLock.lock()
    defer { indexLock.unlock() }
    let evicted = enforceQuotaLocked(
      targetMaxBytes: maxBytes,
      protectedKey: nil,
      checkOnlyFastPath: false,
      snap: snap
    )
    if evicted > 0 {
      schedulePersistIndexLocked()
    }
    return Int64(evicted)
  }

  func enforceConfiguredQuota() {
    let snap = config.snapshot()
    indexLock.lock()
    _ = enforceQuotaLocked(
      targetMaxBytes: snap.maxDiskCacheBytes,
      protectedKey: nil,
      checkOnlyFastPath: false,
      snap: snap
    )
    schedulePersistIndexLocked()
    indexLock.unlock()
  }

  func clearAll(includePinned: Bool) -> Int64 {
    indexLock.lock()
    defer { indexLock.unlock() }
    let keys = entries.values.filter { includePinned || !$0.pinned }.map { $0.key }
    for k in keys {
      if let removed = entries.removeValue(forKey: k) {
        totalCachedBytes = max(0, totalCachedBytes - removed.sizeBytes)
        try? FileManager.default.removeItem(atPath: removed.filePath)
      }
    }
    schedulePersistIndexLocked(immediate: true)
    return Int64(keys.count)
  }

  func listEntries(tag: String?, includeExpired: Bool) -> [WireCacheEntry] {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    indexLock.lock()
    defer { indexLock.unlock() }
    return entries.values
      .filter { record in
        (tag == nil || record.tag == tag) && (includeExpired || !record.isExpired(nowMs: now))
      }
      .sorted { $0.lastAccessedAtMs > $1.lastAccessedAtMs }
      .map { $0.toWire() }
  }

  func getStats() -> WireCacheStats {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let snap = config.snapshot()
    indexLock.lock()
    var totalBytes: Int64 = 0
    var expiredCount: Int64 = 0
    var pinnedCount: Int64 = 0
    var bytesByTag: [String: Int64] = [:]

    for record in entries.values {
      totalBytes += record.sizeBytes
      if record.isExpired(nowMs: now) { expiredCount += 1 }
      if record.pinned { pinnedCount += 1 }
      let tagKey = (record.tag?.isEmpty == false) ? record.tag! : "untagged"
      bytesByTag[tagKey] = (bytesByTag[tagKey] ?? 0) + record.sizeBytes
    }
    totalCachedBytes = totalBytes

    let stats = WireCacheStats(
      totalEntries: Int64(entries.count),
      totalBytes: totalBytes,
      expiredEntries: expiredCount,
      pinnedEntries: pinnedCount,
      maxDiskCacheBytes: snap.maxDiskCacheBytes,
      cacheDirectoryPath: resolveCacheRootURL().path,
      hitCount: hitCount,
      missCount: missCount,
      evictionCount: evictionCount,
      bytesByTag: bytesByTag
    )
    indexLock.unlock()
    return stats
  }

  private func removeExpiredLocked() -> Int {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let expiredKeys = entries.values.filter { !$0.pinned && $0.isExpired(nowMs: now) }.map { $0.key }
    for k in expiredKeys {
      if let removed = entries.removeValue(forKey: k) {
        totalCachedBytes = max(0, totalCachedBytes - removed.sizeBytes)
        try? FileManager.default.removeItem(atPath: removed.filePath)
      }
    }
    evictionCount += Int64(expiredKeys.count)
    return expiredKeys.count
  }

  private func enforceQuotaLocked(
    targetMaxBytes: Int64,
    protectedKey: String?,
    checkOnlyFastPath: Bool,
    snap: CacheConfig.Snapshot
  ) -> Int {
    if checkOnlyFastPath && totalCachedBytes <= targetMaxBytes && entries.count <= snap.maxEntries {
      return 0
    }
    var evicted = removeExpiredLocked()
    if snap.evictionPolicy == "ttlOnly" { return evicted }
    if totalCachedBytes <= targetMaxBytes && entries.count <= snap.maxEntries { return evicted }

    let candidates = entries.values
      .filter { !$0.pinned && $0.key != protectedKey }
      .sorted { a, b in
        switch snap.evictionPolicy {
        case "lfu":
          if a.hitCount != b.hitCount { return a.hitCount < b.hitCount }
          return a.lastAccessedAtMs < b.lastAccessedAtMs
        case "fifo":
          return a.createdAtMs < b.createdAtMs
        default:
          return a.lastAccessedAtMs < b.lastAccessedAtMs
        }
      }

    for candidate in candidates {
      if totalCachedBytes <= targetMaxBytes && entries.count <= snap.maxEntries { break }
      if let removed = entries.removeValue(forKey: candidate.key) {
        try? FileManager.default.removeItem(atPath: removed.filePath)
        totalCachedBytes = max(0, totalCachedBytes - removed.sizeBytes)
        evicted += 1
        evictionCount += 1
      }
    }
    return evicted
  }
}
