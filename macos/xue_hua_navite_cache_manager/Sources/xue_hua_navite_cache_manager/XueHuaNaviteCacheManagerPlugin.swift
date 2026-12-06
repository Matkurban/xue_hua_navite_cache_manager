import Cocoa
import Darwin
import FlutterMacOS
import Foundation

/// `xue_hua_navite_cache_manager` 的 macOS 原生 Pigeon FFI 入口插件。
///
/// Native macOS Pigeon FFI entry-point plugin for `xue_hua_navite_cache_manager`.
///
/// 负责 Flutter 插件注册、应用终止清理、进度事件消费与 Pigeon `CacheHostApi` 路由，将核心配置、
/// 磁盘索引/断点存储与多线程分片下载引擎分别委托给 `CacheConfig`、`CacheStorageIndex` 与 `ChunkedDownloadEngine`。
///
/// Manages plugin registration, termination cleanup, progress event dispatch, and Pigeon `CacheHostApi`
/// routing while delegating configuration, disk indexing/partial storage, and chunked downloading to
/// `CacheConfig`, `CacheStorageIndex`, and `ChunkedDownloadEngine`.
public class XueHuaNaviteCacheManagerPlugin:
  NSObject,
  FlutterPlugin,
  FlutterAppLifecycleDelegate,
  CacheHostApi,
  @unchecked Sendable
{
  private let registrarLock = NSLock()
  private weak var registrar: FlutterPluginRegistrar?
  private let queue = DispatchQueue(
    label: "com.kurban.xue_hua_navite_cache_manager.macos.queue",
    qos: .userInitiated,
    attributes: .concurrent
  )

  private let config = CacheConfig()
  private var storage: CacheStorageIndex!
  private var downloadEngine: ChunkedDownloadEngine!

  private var progressContinuation: AsyncStream<WireCacheProgressEvent>.Continuation?
  private var progressTask: Task<Void, Never>?

  private init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
    super.init()
    self.storage = CacheStorageIndex(
      config: config,
      isKeyActive: { [weak self] key in
        self?.downloadEngine?.isKeyActive(key) ?? false
      }
    )
    self.downloadEngine = ChunkedDownloadEngine(
      config: config,
      storage: storage,
      queuePrefix: "com.kurban.xue_hua_navite_cache_manager.macos",
      emitProgress: { [weak self] key, url, state, bytesReceived, totalBytes, filePath, errorMessage,
        speedBytesPerSecond, activeThreads, completedChunks, totalChunks, isChunked, isResumed in
        self?.emitProgress(
          key: key,
          url: url,
          state: state,
          bytesReceived: bytesReceived,
          totalBytes: totalBytes,
          filePath: filePath,
          errorMessage: errorMessage,
          speedBytesPerSecond: speedBytesPerSecond,
          activeThreads: activeThreads,
          completedChunks: completedChunks,
          totalChunks: totalChunks,
          isChunked: isChunked,
          isResumed: isResumed
        )
      }
    )
    startProgressConsumer()
  }

  deinit {
    downloadEngine?.shutdown()
    progressTask?.cancel()
    progressContinuation?.finish()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = XueHuaNaviteCacheManagerPlugin(registrar: registrar)
    registrar.publish(instance)
    registrar.addApplicationDelegate(instance)
    CacheHostApiSetup.register(api: instance, registrar: registrar)
  }

  /// 应用即将退出时刷盘索引并优雅关闭下载引擎与 `URLSession`。
  ///
  /// Flushes pending index writes and shuts down the download engine on macOS app termination.
  public func handleWillTerminate(_ notification: Notification) {
    registrarLock.lock()
    self.registrar = nil
    registrarLock.unlock()
    storage.flushIndexNow()
    downloadEngine.shutdown()
    progressTask?.cancel()
    progressContinuation?.finish()
  }

  private func currentRegistrar() -> FlutterPluginRegistrar? {
    registrarLock.lock()
    defer { registrarLock.unlock() }
    return registrar
  }

  private func startProgressConsumer() {
    var capturedContinuation: AsyncStream<WireCacheProgressEvent>.Continuation?
    let stream = AsyncStream<WireCacheProgressEvent>(bufferingPolicy: .unbounded) { continuation in
      capturedContinuation = continuation
    }
    self.progressContinuation = capturedContinuation
    self.progressTask = Task.detached(priority: .utility) { [weak self] in
      for await event in stream {
        if Task.isCancelled { break }
        guard let self, let registrar = self.currentRegistrar(),
              let flutterApi = CacheProgressFlutterApiRegistrar.getInstance(registrar: registrar)
        else {
          continue
        }
        try? await flutterApi.onProgress(event: event)
      }
    }
  }

  private func emitProgress(
    key: String,
    url: String,
    state: WireCacheTransferState,
    bytesReceived: Int64,
    totalBytes: Int64,
    filePath: String? = nil,
    errorMessage: String? = nil,
    speedBytesPerSecond: Int64 = 0,
    activeThreads: Int64 = 0,
    completedChunks: Int64 = 0,
    totalChunks: Int64 = 0,
    isChunked: Bool = false,
    isResumed: Bool = false
  ) {
    let event = WireCacheProgressEvent(
      key: key,
      url: url,
      state: state,
      bytesReceived: bytesReceived,
      totalBytes: totalBytes,
      filePath: filePath,
      errorMessage: errorMessage,
      speedBytesPerSecond: speedBytesPerSecond,
      activeThreads: activeThreads,
      completedChunks: completedChunks,
      totalChunks: totalChunks,
      isChunked: isChunked,
      isResumed: isResumed
    )
    progressContinuation?.yield(event)
  }

  // MARK: - CacheHostApi

  /// 应用全局缓存与分片/断点续传配置 / Applies global cache, chunked download, and resumable settings.
  func configure(config: WireCacheManagerConfig) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async {
        self.storage.ensureIndexLoaded()
        let result = self.config.applyWireConfig(config)
        self.downloadEngine.updateConcurrencyLimits(
          maxFiles: result.maxConcurrentDownloads,
          maxConnections: result.maxTotalDownloadConnections
        )
        if result.subdirectoryChanged {
          self.storage.reloadIndexForDirectoryChange(
            previousSubdirectory: result.previousSubdirectory,
            nextSubdirectory: result.currentSubdirectory
          )
        }
        if result.autoTrimOnWrite {
          self.storage.enforceConfiguredQuota()
        }
        continuation.resume()
      }
    }
  }

  func downloadFile(request: WireCacheRequest) async throws -> WireCacheFetchResult {
    return try await downloadEngine.downloadFile(request: request)
  }

  func prefetchAll(requests: [WireCacheRequest]) async throws -> [WireCacheEntry] {
    if requests.isEmpty { return [] }
    return await withTaskGroup(of: (Int, WireCacheEntry?).self) { group in
      for (index, request) in requests.enumerated() {
        group.addTask {
          do {
            let result = try await self.downloadEngine.downloadFile(request: request)
            return (index, result.entry)
          } catch {
            return (index, nil)
          }
        }
      }
      var slots: [WireCacheEntry?] = Array(repeating: nil, count: requests.count)
      for await (index, entry) in group {
        slots[index] = entry
      }
      return slots.compactMap { $0 }
    }
  }

  /// 同步无锁取消活跃下载任务 / Synchronously cancels an active download without blocking.
  func cancelDownload(keyOrUrl: String, deletePartial: Bool) throws -> Bool {
    return downloadEngine.cancelDownload(
      keyOrUrl: keyOrUrl,
      deletePartial: deletePartial
    )
  }

  /// 同步无锁暂停活跃下载任务 / Synchronously pauses an active download without blocking.
  func pauseDownload(keyOrUrl: String) throws -> Bool {
    return downloadEngine.pauseDownload(keyOrUrl: keyOrUrl)
  }

  /// 列出磁盘上所有有效未完成断点记录 / Lists all valid incomplete download checkpoints on disk.
  func listIncompleteDownloads() async throws -> [WireCacheIncompleteDownload] {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        continuation.resume(returning: self.storage.listIncompleteDownloads())
      }
    }
  }

  /// 清理所有非进行中的未完成断点文件 / Clears all non-active incomplete download temporary files.
  func clearIncompleteDownloads() async throws -> Int64 {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        continuation.resume(returning: self.storage.clearIncompleteDownloads())
      }
    }
  }

  func getFileFromCache(keyOrUrl: String, ignoreExpired: Bool) async throws -> WireCacheEntry? {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        let key = self.storage.resolveKey(keyOrUrl)
        guard let wireEntry = self.storage.getFileEntry(key: key, ignoreExpired: ignoreExpired) else {
          continuation.resume(returning: nil)
          return
        }
        self.emitProgress(
          key: key,
          url: wireEntry.url,
          state: .cacheHit,
          bytesReceived: wireEntry.sizeBytes,
          totalBytes: wireEntry.sizeBytes,
          filePath: wireEntry.filePath,
          completedChunks: 1,
          totalChunks: 1
        )
        continuation.resume(returning: wireEntry)
      }
    }
  }

  func readCacheBytes(keyOrUrl: String, ignoreExpired: Bool) async throws -> [UInt8]? {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        let key = self.storage.resolveKey(keyOrUrl)
        guard let path = self.storage.getReadablePath(key: key, ignoreExpired: ignoreExpired),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path))
        else {
          continuation.resume(returning: nil)
          return
        }
        continuation.resume(returning: Array(data))
      }
    }
  }

  func containsKey(keyOrUrl: String, ignoreExpired: Bool) async throws -> Bool {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        let key = self.storage.resolveKey(keyOrUrl)
        continuation.resume(returning: self.storage.containsKey(key: key, ignoreExpired: ignoreExpired))
      }
    }
  }

  func putBytes(
    key: String,
    bytes: [UInt8],
    url: String?,
    fileExtension: String?,
    mimeType: String?,
    tag: String?,
    ttlSeconds: Int64?,
    pinned: Bool
  ) async throws -> WireCacheEntry {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
          continuation.resume(
            throwing: PigeonError(code: "INVALID_ARGS", message: "key and bytes are required", details: nil)
          )
          return
        }
        let data = Data(bytes)
        let resolvedUrl = url ?? "local://\(trimmedKey)"
        let resolvedMime = mimeType ?? "application/octet-stream"
        let effectiveTtl = ttlSeconds ?? self.config.snapshot().defaultTtlSeconds
        let ext = CacheCryptoAndHttpUtils.inferExtension(
          url: resolvedUrl,
          mimeType: resolvedMime,
          explicitExtension: fileExtension
        )
        let stem = CacheCryptoAndHttpUtils.safeFileStem(trimmedKey)
        let destURL = self.storage.getCacheRootURL().appendingPathComponent("\(stem).\(ext)")
        do {
          try data.write(to: destURL, options: .atomic)
          let checksum = CacheCryptoAndHttpUtils.computeHash(data: data, algorithm: "sha256")
          let now = Int64(Date().timeIntervalSince1970 * 1000)
          let record = CacheRecord(
            key: trimmedKey,
            url: resolvedUrl,
            filePath: destURL.path,
            sizeBytes: Int64(data.count),
            createdAtMs: now,
            lastAccessedAtMs: now,
            expiresAtMs: now + effectiveTtl * 1000,
            hitCount: 1,
            tag: tag,
            mimeType: resolvedMime,
            eTag: nil,
            lastModified: nil,
            checksum: checksum,
            checksumAlgorithm: "sha256",
            pinned: pinned
          )
          continuation.resume(returning: self.storage.putRecord(record, immediatePersist: false))
        } catch {
          continuation.resume(
            throwing: PigeonError(code: "PUT_BYTES_FAILED", message: error.localizedDescription, details: nil)
          )
        }
      }
    }
  }

  func putFile(
    key: String,
    sourceFilePath: String,
    url: String?,
    fileExtension: String?,
    mimeType: String?,
    tag: String?,
    ttlSeconds: Int64?,
    pinned: Bool
  ) async throws -> WireCacheEntry {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourcePath = sourceFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        guard !trimmedKey.isEmpty,
              FileManager.default.fileExists(atPath: sourcePath, isDirectory: &isDir),
              !isDir.boolValue
        else {
          continuation.resume(
            throwing: PigeonError(code: "INVALID_SOURCE", message: "Source file does not exist", details: nil)
          )
          return
        }
        let resolvedUrl = url ?? "file://\(sourcePath)"
        let resolvedExt = fileExtension ?? URL(fileURLWithPath: sourcePath).pathExtension
        let resolvedMime = mimeType ?? "application/octet-stream"
        let effectiveTtl = ttlSeconds ?? self.config.snapshot().defaultTtlSeconds
        let ext = CacheCryptoAndHttpUtils.inferExtension(
          url: resolvedUrl,
          mimeType: resolvedMime,
          explicitExtension: resolvedExt
        )
        let stem = CacheCryptoAndHttpUtils.safeFileStem(trimmedKey)
        let rootURL = self.storage.getCacheRootURL()
        let sourceURL = URL(fileURLWithPath: sourcePath)
        let destURL = rootURL.appendingPathComponent("\(stem).\(ext)")
        let sameFile = sourceURL.standardizedFileURL == destURL.standardizedFileURL
        var tmpURL: URL?
        do {
          let checksum: String
          if sameFile {
            checksum = CacheCryptoAndHttpUtils.computeFileHashStreaming(
              fileURL: destURL,
              algorithm: "sha256"
            )
          } else {
            let candidateTmp = rootURL.appendingPathComponent("\(stem).\(UUID().uuidString).tmp")
            tmpURL = candidateTmp
            try FileManager.default.copyItem(at: sourceURL, to: candidateTmp)
            checksum = CacheCryptoAndHttpUtils.computeFileHashStreaming(
              fileURL: candidateTmp,
              algorithm: "sha256"
            )
            if Darwin.rename(candidateTmp.path, destURL.path) != 0 {
              throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            tmpURL = nil
          }
          let size =
            (try? FileManager.default.attributesOfItem(atPath: destURL.path)[.size] as? NSNumber)?
            .int64Value ?? 0
          let now = Int64(Date().timeIntervalSince1970 * 1000)
          let record = CacheRecord(
            key: trimmedKey,
            url: resolvedUrl,
            filePath: destURL.path,
            sizeBytes: size,
            createdAtMs: now,
            lastAccessedAtMs: now,
            expiresAtMs: now + effectiveTtl * 1000,
            hitCount: 1,
            tag: tag,
            mimeType: resolvedMime,
            eTag: nil,
            lastModified: nil,
            checksum: checksum,
            checksumAlgorithm: "sha256",
            pinned: pinned
          )
          continuation.resume(returning: self.storage.putRecord(record, immediatePersist: false))
        } catch {
          if let tmpURL {
            try? FileManager.default.removeItem(at: tmpURL)
          }
          continuation.resume(
            throwing: PigeonError(code: "PUT_FILE_FAILED", message: error.localizedDescription, details: nil)
          )
        }
      }
    }
  }

  func setPinned(keyOrUrl: String, pinned: Bool) async throws -> Bool {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        continuation.resume(returning: self.storage.setPinned(key: self.storage.resolveKey(keyOrUrl), pinned: pinned))
      }
    }
  }

  func removeFile(keyOrUrl: String) async throws -> Bool {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        continuation.resume(returning: self.storage.removeFile(key: self.storage.resolveKey(keyOrUrl)))
      }
    }
  }

  func removeByTag(tag: String) async throws -> Int64 {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        continuation.resume(returning: self.storage.removeByTag(tag: tag))
      }
    }
  }

  func removeExpired() async throws -> Int64 {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        continuation.resume(returning: self.storage.removeExpired())
      }
    }
  }

  func trimToSize(maxBytes: Int64) async throws -> Int64 {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        continuation.resume(returning: self.storage.trimToSize(maxBytes: maxBytes))
      }
    }
  }

  func clearAll(includePinned: Bool) async throws -> Int64 {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        continuation.resume(returning: self.storage.clearAll(includePinned: includePinned))
      }
    }
  }

  func listEntries(tag: String?, includeExpired: Bool) async throws -> [WireCacheEntry] {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        continuation.resume(returning: self.storage.listEntries(tag: tag, includeExpired: includeExpired))
      }
    }
  }

  func getStats() async throws -> WireCacheStats {
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        self.storage.ensureIndexLoaded()
        continuation.resume(returning: self.storage.getStats())
      }
    }
  }

  /// 查询 macOS 宿主平台缓存与分片/断点续传能力 / Queries macOS host caching and chunked/resumable capabilities.
  func getCapabilities() throws -> WireCachePlatformCapabilities {
    return WireCachePlatformCapabilities(
      platformName: "macos",
      supportsFileSystemPaths: true,
      supportsConditionalHttpRevalidation: true,
      supportsNativeCryptoHash: true,
      supportsLowDiskSpaceNotifications: false,
      storageMechanism:
        "~/Library/Caches/<BundleID> + URLSession Chunked pwrite Engine + Streaming CryptoKit",
      defaultCacheRootPath: storage.resolveCacheRootURL().path,
      supportsChunkedDownload: true,
      supportsResumableDownload: true
    )
  }
}
