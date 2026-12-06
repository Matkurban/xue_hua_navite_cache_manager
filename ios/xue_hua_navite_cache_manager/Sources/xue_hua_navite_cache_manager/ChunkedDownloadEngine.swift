import Darwin
import Foundation

/// iOS 零额外 RTT 首片探测多线程分片下载与磁盘断点续传引擎。
///
/// iOS zero-extra-RTT multi-threaded chunked download and disk-backed resumable engine.
///
/// 关键并发不变量 / Key concurrency invariants:
/// - `URLSession` 代理队列严格串行（`delegateQueue.maxConcurrentOperationCount = 1`），杜绝同一任务 `didReceive data:` 与 `didCompleteWithError` 乱序竞态导致文件损坏；
/// - 分片工作协程基于 Swift Concurrency `withTaskGroup` + `withCheckedContinuation` 调度，彻底消除 `DispatchSemaphore.wait()` 阻塞 libdispatch 线程池的风险；
/// - `ConnectionPermitPool` 按缓存键记录等待项，`pauseDownload` / `cancelDownload` 毫秒级唤醒并退出排队请求；
/// - Chunk 0（首片）中途断流自动交由 `downloadChunkAsync` 从已落盘偏移重试，最多 `maxChunkRetries` 次；
/// - 保留 `#if targetEnvironment(simulator)` 下 TLS 1.2 + `ephemeral` + `assumesHTTP3Capable = false` + `dataTask` 兼容路径，且首条 `URLSession` 仅在主线程异步初始化。
internal final class ChunkedDownloadEngine:
  NSObject,
  URLSessionDataDelegate,
  @unchecked Sendable
{
  typealias ProgressCallback = (
    _ key: String,
    _ url: String,
    _ state: WireCacheTransferState,
    _ bytesReceived: Int64,
    _ totalBytes: Int64,
    _ filePath: String?,
    _ errorMessage: String?,
    _ speedBytesPerSecond: Int64,
    _ activeThreads: Int64,
    _ completedChunks: Int64,
    _ totalChunks: Int64,
    _ isChunked: Bool,
    _ isResumed: Bool
  ) -> Void

  private let config: CacheConfig
  private let storage: CacheStorageIndex
  private let emitProgress: ProgressCallback
  private let queuePrefix: String

  private let downloadScheduleQueue: DispatchQueue
  private let downloadLock = NSLock()

  private var inFlightDownloads: [String: InFlightDownload] = [:]
  private var pendingAfterStop: [String: [() -> Void]] = [:]
  private var streamTaskStates: [Int: StreamTaskState] = [:]
  private var permitKeys: Set<String> = []
  private var maxConcurrentDownloads: Int = 4
  private var inUseDownloadPermits: Int = 0
  private var pendingDownloadStarts: [(key: String, body: () -> Void, onStop: (Bool) -> Void)] = []
  private let connectionPool = ConnectionPermitPool(maxPermits: 12)
  private var downloadSessionStorage: URLSession?

  init(
    config: CacheConfig,
    storage: CacheStorageIndex,
    queuePrefix: String,
    emitProgress: @escaping ProgressCallback
  ) {
    self.config = config
    self.storage = storage
    self.queuePrefix = queuePrefix
    self.emitProgress = emitProgress
    self.downloadScheduleQueue = DispatchQueue(
      label: "\(queuePrefix).download",
      qos: .userInitiated
    )
    super.init()
  }

  deinit {
    downloadSessionStorage?.invalidateAndCancel()
  }

  /// 优雅关闭下载引擎、取消全部活跃与排队任务并打破 `URLSession` 强引用环。
  ///
  /// Shuts down active/queued downloads and invalidates `URLSession` to break retain cycles.
  func shutdown() {
    downloadLock.lock()
    let flights = inFlightDownloads
    inFlightDownloads.removeAll()
    let queuedStarts = pendingDownloadStarts
    pendingDownloadStarts.removeAll()
    let afterStop = pendingAfterStop
    pendingAfterStop.removeAll()
    permitKeys.removeAll()
    inUseDownloadPermits = 0
    streamTaskStates.removeAll()
    let session = downloadSessionStorage
    downloadSessionStorage = nil
    downloadLock.unlock()

    let cancelErr = PigeonError(code: "CANCELED", message: "Cache manager detached", details: "-2")
    for (key, flight) in flights {
      flight.canceled = true
      flight.paused = false
      Array(flight.activeTasks.values).forEach { $0.cancel() }
      connectionPool.cancelWaiters(forKey: key)
      flight.waiters.forEach { $0(.failure(cancelErr)) }
    }
    for item in queuedStarts {
      connectionPool.cancelWaiters(forKey: item.key)
    }
    _ = afterStop
    session?.invalidateAndCancel()
  }

  /// 判断指定缓存键或磁盘文件名主干当前是否处于活跃下载状态 / Returns whether `key` or stem is active.
  func isKeyActive(_ key: String) -> Bool {
    downloadLock.lock()
    defer { downloadLock.unlock() }
    if inFlightDownloads[key] != nil { return true }
    return inFlightDownloads.keys.contains { CacheCryptoAndHttpUtils.safeFileStem($0) == key }
  }

  /// 动态更新文件并发上限与全局连接池上限 / Dynamically updates file and global connection concurrency limits.
  func updateConcurrencyLimits(maxFiles: Int, maxConnections: Int) {
    let files = max(1, maxFiles)
    var fileStarters: [() -> Void] = []
    downloadLock.lock()
    maxConcurrentDownloads = files
    while inUseDownloadPermits < maxConcurrentDownloads && !pendingDownloadStarts.isEmpty {
      inUseDownloadPermits += 1
      fileStarters.append(pendingDownloadStarts.removeFirst().body)
    }
    downloadLock.unlock()
    fileStarters.forEach { $0() }
    connectionPool.updateLimit(maxConnections)
  }

  /// 提交异步下载请求（同一缓存键自动合并）/ Submits a coalesced async download request.
  func downloadFile(request: WireCacheRequest) async throws -> WireCacheFetchResult {
    return try await withCheckedThrowingContinuation { continuation in
      downloadScheduleQueue.async {
        self.storage.ensureIndexLoaded()
        self.executeDownload(request: request) { outcome in
          continuation.resume(with: outcome)
        }
      }
    }
  }

  /// 同步无锁取消活跃或排队下载并立即唤醒该键在连接池中的所有等待项。
  ///
  /// Synchronously cancels an active or queued download and wakes all queued permit waiters.
  func cancelDownload(keyOrUrl: String, deletePartial: Bool) -> Bool {
    let hashedKey = CacheCryptoAndHttpUtils.computeHash(data: Data(keyOrUrl.utf8), algorithm: "sha256")
    downloadLock.lock()
    let matchedKey: String?
    if inFlightDownloads[hashedKey] != nil {
      matchedKey = hashedKey
    } else if inFlightDownloads[keyOrUrl] != nil {
      matchedKey = keyOrUrl
    } else {
      matchedKey = nil
    }
    if let matchedKey, let flight = inFlightDownloads[matchedKey] {
      flight.deletePartialOnCancel = deletePartial
      flight.canceled = true
      flight.paused = false
      let tasks = Array(flight.activeTasks.values)
      var queuedCallbacks: [(Bool) -> Void] = []
      pendingDownloadStarts.removeAll { item in
        if item.key == matchedKey {
          queuedCallbacks.append(item.onStop)
          return true
        }
        return false
      }
      downloadLock.unlock()
      tasks.forEach { $0.cancel() }
      connectionPool.cancelWaiters(forKey: matchedKey)
      queuedCallbacks.forEach { $0(false) }
      return true
    } else {
      downloadLock.unlock()
      if deletePartial {
        downloadScheduleQueue.async { [weak self] in
          guard let self else { return }
          if !self.isKeyActive(keyOrUrl) {
            self.storage.deletePartialFiles(forKey: keyOrUrl)
          }
          if !self.isKeyActive(hashedKey) {
            self.storage.deletePartialFiles(forKey: hashedKey)
          }
        }
      }
      return false
    }
  }

  /// 同步无锁暂停活跃或排队下载并立即唤醒该键在连接池中的所有等待项（忽略已取消任务）。
  ///
  /// Synchronously pauses an active or queued download (ignoring already-canceled flights).
  func pauseDownload(keyOrUrl: String) -> Bool {
    let hashedKey = CacheCryptoAndHttpUtils.computeHash(data: Data(keyOrUrl.utf8), algorithm: "sha256")
    downloadLock.lock()
    let matchedKey: String?
    if inFlightDownloads[hashedKey] != nil {
      matchedKey = hashedKey
    } else if inFlightDownloads[keyOrUrl] != nil {
      matchedKey = keyOrUrl
    } else {
      matchedKey = nil
    }
    if let matchedKey, let flight = inFlightDownloads[matchedKey] {
      if flight.canceled {
        downloadLock.unlock()
        return false
      }
      flight.paused = true
      let tasks = Array(flight.activeTasks.values)
      var queuedCallbacks: [(Bool) -> Void] = []
      pendingDownloadStarts.removeAll { item in
        if item.key == matchedKey {
          queuedCallbacks.append(item.onStop)
          return true
        }
        return false
      }
      downloadLock.unlock()
      tasks.forEach { $0.cancel() }
      connectionPool.cancelWaiters(forKey: matchedKey)
      queuedCallbacks.forEach { $0(true) }
      return true
    } else {
      downloadLock.unlock()
      return false
    }
  }

  // MARK: - URLSession 初始化 / Session Lifecycle

  private func ensureSessionReady(_ completion: @escaping (URLSession) -> Void) {
    downloadLock.lock()
    if let existing = downloadSessionStorage {
      downloadLock.unlock()
      completion(existing)
      return
    }
    downloadLock.unlock()

    let create: () -> Void = { [weak self] in
      guard let self else { return }
      self.downloadLock.lock()
      if let existing = self.downloadSessionStorage {
        self.downloadLock.unlock()
        completion(existing)
        return
      }
      self.downloadLock.unlock()
      let created = self.makeDownloadSession()
      self.downloadLock.lock()
      if let existing = self.downloadSessionStorage {
        self.downloadLock.unlock()
        created.invalidateAndCancel()
        completion(existing)
        return
      }
      self.downloadSessionStorage = created
      self.downloadLock.unlock()
      completion(created)
    }

    if Thread.isMainThread {
      create()
    } else {
      DispatchQueue.main.async(execute: create)
    }
  }

  private func makeDownloadSession() -> URLSession {
    let snap = config.snapshot()
    #if targetEnvironment(simulator)
    let sessionConfig = URLSessionConfiguration.ephemeral
    sessionConfig.tlsMaximumSupportedProtocolVersion = .TLSv12
    #else
    let sessionConfig = URLSessionConfiguration.default
    #endif
    sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
    sessionConfig.urlCache = nil
    sessionConfig.httpMaximumConnectionsPerHost = 32
    sessionConfig.waitsForConnectivity = false
    sessionConfig.timeoutIntervalForRequest =
      TimeInterval(max(1, snap.connectTimeoutMs + snap.readTimeoutMs)) / 1000.0
    sessionConfig.timeoutIntervalForResource = 24 * 3600
    #if targetEnvironment(simulator)
    return URLSession(configuration: sessionConfig)
    #else
    let delegateQueue = OperationQueue()
    delegateQueue.name = "\(queuePrefix).download-delegate"
    // 严格串行代理回调，防止同一任务的 didReceive data: 乱序并与 didCompleteWithError 竞态关闭 fd
    delegateQueue.maxConcurrentOperationCount = 1
    delegateQueue.qualityOfService = .userInitiated
    return URLSession(configuration: sessionConfig, delegate: self, delegateQueue: delegateQueue)
    #endif
  }

  private func acquireDownloadPermit(
    forKey key: String,
    onStop: @escaping (Bool) -> Void,
    _ body: @escaping () -> Void
  ) {
    downloadLock.lock()
    if inUseDownloadPermits < maxConcurrentDownloads {
      inUseDownloadPermits += 1
      downloadLock.unlock()
      body()
    } else {
      pendingDownloadStarts.append((key: key, body: body, onStop: onStop))
      downloadLock.unlock()
    }
  }

  private func releaseDownloadPermit() {
    var next: (() -> Void)?
    downloadLock.lock()
    inUseDownloadPermits = max(0, inUseDownloadPermits - 1)
    if inUseDownloadPermits < maxConcurrentDownloads && !pendingDownloadStarts.isEmpty {
      inUseDownloadPermits += 1
      next = pendingDownloadStarts.removeFirst().body
    }
    downloadLock.unlock()
    next?()
  }

  private func finishInFlight(key: String, outcome: Result<WireCacheFetchResult, Error>) {
    downloadLock.lock()
    let flight = inFlightDownloads.removeValue(forKey: key)
    let heldPermit = permitKeys.remove(key) != nil
    let activeTasks = flight.map { Array($0.activeTasks.values) } ?? []
    let followUps = pendingAfterStop.removeValue(forKey: key) ?? []
    downloadLock.unlock()

    activeTasks.forEach { $0.cancel() }
    connectionPool.cancelWaiters(forKey: key)
    flight?.waiters.forEach { $0(outcome) }
    if heldPermit {
      releaseDownloadPermit()
    }
    if !followUps.isEmpty {
      downloadScheduleQueue.async {
        followUps.forEach { $0() }
      }
    }
  }

  private func makeURLRequest(
    url: URL,
    requestHeaders: [String: String],
    extraHeaders: [String: String] = [:]
  ) -> URLRequest {
    let snap = config.snapshot()
    let timeoutSec = TimeInterval(max(1, snap.connectTimeoutMs + snap.readTimeoutMs)) / 1000.0

    var req = URLRequest(url: url)
    req.httpMethod = "GET"
    req.timeoutInterval = max(1, timeoutSec)
    req.cachePolicy = .reloadIgnoringLocalCacheData
    #if targetEnvironment(simulator)
    req.assumesHTTP3Capable = false
    #endif

    for (k, v) in snap.defaultHeaders { req.setValue(v, forHTTPHeaderField: k) }
    for (k, v) in requestHeaders { req.setValue(v, forHTTPHeaderField: k) }
    for (k, v) in extraHeaders {
      let existing = req.value(forHTTPHeaderField: k)
      if existing == nil ||
        k.caseInsensitiveCompare("Range") == .orderedSame ||
        k.caseInsensitiveCompare("If-Range") == .orderedSame ||
        k.caseInsensitiveCompare("Accept-Encoding") == .orderedSame
      {
        req.setValue(v, forHTTPHeaderField: k)
      }
    }
    return req
  }

  // MARK: - 下载调度与状态检查 / Download Scheduling & State

  private func executeDownload(
    request: WireCacheRequest,
    completion: @escaping (Result<WireCacheFetchResult, Error>) -> Void
  ) {
    let startMs = Int64(Date().timeIntervalSince1970 * 1000)
    let urlString = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !urlString.isEmpty, let requestURL = URL(string: urlString) else {
      completion(.failure(PigeonError(code: "INVALID_URL", message: "Invalid URL", details: "-1")))
      return
    }

    let expectedChecksum =
      request.expectedChecksum?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let key = storage.resolveKey(urlString, customKey: request.customKey)

    let lookup = storage.lookupForDownload(
      key: key,
      forceRefresh: request.forceRefresh,
      tag: request.tag,
      pinned: request.pinned,
      startMs: startMs
    )
    if let hit = lookup.hit, let hitEntry = hit.entry {
      emitProgress(
        key,
        urlString,
        .cacheHit,
        hitEntry.sizeBytes,
        hitEntry.sizeBytes,
        hitEntry.filePath,
        nil,
        0,
        0,
        1,
        1,
        false,
        false
      )
      completion(.success(hit))
      return
    }

    downloadLock.lock()
    if let flight = inFlightDownloads[key] {
      if flight.isStopped {
        var list = pendingAfterStop[key] ?? []
        list.append { [weak self] in
          self?.executeDownload(request: request, completion: completion)
        }
        pendingAfterStop[key] = list
        downloadLock.unlock()
        return
      }
      flight.waiters.append(completion)
      downloadLock.unlock()
      return
    }
    let flight = InFlightDownload()
    flight.waiters.append(completion)
    inFlightDownloads[key] = flight
    downloadLock.unlock()

    storage.recordMiss()

    let snap = config.snapshot()
    let effChunked = request.enableChunkedDownload ?? snap.enableChunkedDownload
    let effResumable = request.enableResumableDownload ?? snap.enableResumableDownload
    let rawThreads = Int(request.chunkDownloadThreads ?? Int64(snap.chunkDownloadThreads))
    let effThreads = max(1, min(rawThreads, snap.maxTotalDownloadConnections))
    let effChunkSize = max(64 * 1024, request.chunkSizeBytes ?? snap.chunkSizeBytes)

    emitProgress(key, urlString, .started, 0, -1, nil, nil, 0, 0, 0, 0, false, false)

    let params = DownloadParams(
      startMs: startMs,
      urlString: urlString,
      requestURL: requestURL,
      key: key,
      tag: request.tag,
      fileExtension: request.fileExtension,
      headers: request.headers,
      ttlOverride: request.ttlSeconds,
      forceRefresh: request.forceRefresh,
      fallbackToCacheOnError: request.fallbackToCacheOnError,
      pinned: request.pinned,
      checksumAlgorithm: request.checksumAlgorithm,
      expectedChecksum: expectedChecksum,
      existingRecord: lookup.existing,
      enableChunked: effChunked,
      enableResumable: effResumable,
      threads: effThreads,
      chunkSize: effChunkSize
    )

    acquireDownloadPermit(
      forKey: key,
      onStop: { [weak self] isPaused in
        self?.handleStoppedFlight(params: params, isPaused: isPaused)
      }
    ) { [weak self] in
      guard let self else { return }
      self.downloadLock.lock()
      self.permitKeys.insert(key)
      let stopped = self.inFlightDownloads[key]?.isStopped ?? true
      let isCanceled = self.inFlightDownloads[key]?.canceled ?? false
      let isPaused = !isCanceled && (self.inFlightDownloads[key]?.paused ?? false)
      self.downloadLock.unlock()
      if stopped {
        self.handleStoppedFlight(params: params, isPaused: isPaused)
        return
      }
      self.ensureSessionReady { session in
        Task.detached(priority: .userInitiated) {
          await self.runDownloadLifecycle(
            params: params,
            session: session,
            hasRestartedAfterMutation: false
          )
        }
      }
    }
  }

  private func handleStoppedFlight(params: DownloadParams, isPaused: Bool) {
    if isPaused {
      let meta = storage.readPartialMeta(forKey: params.key)
      emitProgress(
        params.key,
        params.urlString,
        .paused,
        meta?.downloadedBytes ?? 0,
        meta?.totalBytes ?? -1,
        nil,
        nil,
        0,
        0,
        Int64(meta?.completedChunks ?? 0),
        Int64(meta?.chunks.count ?? 0),
        (meta?.chunks.count ?? 0) > 1,
        false
      )
      finishInFlight(
        key: params.key,
        outcome: .failure(PigeonError(code: "PAUSED", message: "Download paused", details: nil))
      )
    } else {
      downloadLock.lock()
      let deletePartial = inFlightDownloads[params.key]?.deletePartialOnCancel ?? true
      downloadLock.unlock()
      if deletePartial {
        storage.deletePartialFiles(forKey: params.key)
      }
      emitProgress(params.key, params.urlString, .canceled, 0, -1, nil, nil, 0, 0, 0, 0, false, false)
      finishInFlight(
        key: params.key,
        outcome: .failure(PigeonError(code: "CANCELED", message: "Download canceled", details: "-2"))
      )
    }
  }

  private func isFlightStopped(_ key: String) -> (stopped: Bool, paused: Bool) {
    downloadLock.lock()
    defer { downloadLock.unlock() }
    guard let flight = inFlightDownloads[key] else { return (true, false) }
    return (flight.isStopped, !flight.canceled && flight.paused)
  }

  private func registerTask(_ task: URLSessionTask, forKey key: String) -> Bool {
    downloadLock.lock()
    defer { downloadLock.unlock() }
    guard let flight = inFlightDownloads[key], !flight.isStopped else {
      return false
    }
    flight.activeTasks[task.taskIdentifier] = task
    flight.lastActivityMs = Int64(Date().timeIntervalSince1970 * 1000)
    return true
  }

  private func unregisterTask(_ task: URLSessionTask, forKey key: String) {
    downloadLock.lock()
    inFlightDownloads[key]?.activeTasks.removeValue(forKey: task.taskIdentifier)
    streamTaskStates.removeValue(forKey: task.taskIdentifier)
    downloadLock.unlock()
  }

  private func cancelAllActiveTasks(forKey key: String) {
    downloadLock.lock()
    let tasks = inFlightDownloads[key].map { Array($0.activeTasks.values) } ?? []
    downloadLock.unlock()
    tasks.forEach { $0.cancel() }
    connectionPool.cancelWaiters(forKey: key)
  }

  private func sleepInterruptibleAsync(
    delayMs: Int64,
    key: String,
    shouldStop: () -> Bool = { false }
  ) async {
    var remaining = delayMs
    while remaining > 0 && !isFlightStopped(key).stopped && !shouldStop() {
      let slice = min(Int64(50), remaining)
      try? await Task.sleep(nanoseconds: UInt64(slice) * 1_000_000)
      remaining -= slice
    }
  }

  /// 执行单个流式 HTTP 请求（真机走串行 `URLSessionDataDelegate`，模拟器走 `dataTask` 兼容路径）。
  ///
  /// Executes a single HTTP request using serial `URLSessionDataDelegate` on device and
  /// completion-handler `dataTask` with once-only settlement on Simulator.
  private func runStreamRequest(
    session: URLSession,
    key: String,
    request: URLRequest,
    onResponse: @escaping (HTTPURLResponse, @escaping (URLSession.ResponseDisposition) -> Void) -> Void,
    onData: @escaping (Data) -> Void,
    onComplete: @escaping (Error?) -> Void
  ) {
    connectionPool.acquire(forKey: key) { [weak self] acquired in
      guard let self else {
        onComplete(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        return
      }
      if !acquired {
        onComplete(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        return
      }
      let st = self.isFlightStopped(key)
      if st.stopped {
        self.connectionPool.release()
        onComplete(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        return
      }

      #if targetEnvironment(simulator)
      final class SimulatorSettlement: @unchecked Sendable {
        private let lock = NSLock()
        private var settled = false
        func claim() -> Bool {
          lock.lock()
          defer { lock.unlock() }
          if settled { return false }
          settled = true
          return true
        }
      }
      let settlement = SimulatorSettlement()
      var taskRef: URLSessionDataTask?
      let task = session.dataTask(with: request) { [weak self] data, response, error in
        guard settlement.claim() else { return }
        guard let self else {
          onComplete(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
          return
        }
        if let t = taskRef {
          self.unregisterTask(t, forKey: key)
        }
        self.connectionPool.release()
        if let error {
          onComplete(error)
          return
        }
        guard let httpResp = response as? HTTPURLResponse else {
          onComplete(
            NSError(
              domain: "NETWORK_ERROR",
              code: -1,
              userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response"]
            )
          )
          return
        }
        var allowed = true
        let respSem = DispatchSemaphore(value: 0)
        onResponse(httpResp) { disp in
          allowed = (disp == .allow)
          respSem.signal()
        }
        respSem.wait()
        if !allowed {
          onComplete(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
          return
        }
        if let data, !data.isEmpty {
          onData(data)
        }
        onComplete(nil)
      }
      taskRef = task
      if !self.registerTask(task, forKey: key) {
        if settlement.claim() {
          self.connectionPool.release()
          task.cancel()
          onComplete(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        }
        return
      }
      task.resume()
      #else
      let task = session.dataTask(with: request)
      let state = StreamTaskState(
        key: key,
        onResponse: onResponse,
        onData: onData,
        onComplete: { [weak self] err in
          self?.unregisterTask(task, forKey: key)
          self?.connectionPool.release()
          onComplete(err)
        }
      )
      self.downloadLock.lock()
      guard let flight = self.inFlightDownloads[key], !flight.isStopped else {
        self.downloadLock.unlock()
        self.connectionPool.release()
        task.cancel()
        onComplete(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        return
      }
      flight.activeTasks[task.taskIdentifier] = task
      self.streamTaskStates[task.taskIdentifier] = state
      self.downloadLock.unlock()
      task.resume()
      #endif
    }
  }

  // MARK: - 主生命周期（断点优先 -> 首片探测 -> 分片并行）/ Main Download Lifecycle

  private func runDownloadLifecycle(
    params: DownloadParams,
    session: URLSession,
    hasRestartedAfterMutation: Bool
  ) async {
    let st = isFlightStopped(params.key)
    if st.stopped {
      handleStoppedFlight(params: params, isPaused: st.paused)
      return
    }

    // 1. 优先检查有效磁盘断点
    if params.enableChunked && params.enableResumable {
      let snap = config.snapshot()
      let ttlMs = snap.incompleteDownloadTtlSeconds * 1000
      let now = Int64(Date().timeIntervalSince1970 * 1000)
      let partialURL = storage.getPartialURL(forKey: params.key)
      let fileSize =
        (try? FileManager.default.attributesOfItem(atPath: partialURL.path)[.size] as? NSNumber)?
        .int64Value ?? -1
      if let meta = storage.readPartialMeta(forKey: params.key),
         meta.url == params.urlString,
         !storage.isPartialNullOrExpired(meta: meta, fileSize: fileSize, now: now, ttlMs: ttlMs)
      {
        await runChunkedWorkers(
          params: params,
          session: session,
          meta: meta,
          partialURL: partialURL,
          isResumed: true,
          hasRestartedAfterMutation: hasRestartedAfterMutation,
          externalChunk0Waiter: nil,
          externalChunk0Fd: -1
        )
        return
      }
    }

    // 2. 若未启用分片下载则单流直下
    if !params.enableChunked {
      await runSingleStreamGET(params: params, session: session)
      return
    }

    // 3. 零额外 RTT 首片探测
    let snap = config.snapshot()
    var extraHeaders: [String: String] = [
      "Range": "bytes=0-\(snap.minChunkedDownloadBytes - 1)",
      "Accept-Encoding": "identity",
    ]
    if snap.respectHttpCacheHeaders, let existing = params.existingRecord {
      if let eTag = existing.eTag, !eTag.isEmpty { extraHeaders["If-None-Match"] = eTag }
      if let lm = existing.lastModified, !lm.isEmpty { extraHeaders["If-Modified-Since"] = lm }
    }

    let probeReq = makeURLRequest(
      url: params.requestURL,
      requestHeaders: params.headers,
      extraHeaders: extraHeaders
    )

    final class Chunk0CompletionBridge: @unchecked Sendable {
      private let lock = NSLock()
      private var completed = false
      private var error: Error?
      private var continuation: CheckedContinuation<Error?, Never>?

      func finish(error: Error?) {
        lock.lock()
        guard !completed else {
          lock.unlock()
          return
        }
        completed = true
        self.error = error
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: error)
      }

      private func registerContinuation(_ cont: CheckedContinuation<Error?, Never>) {
        lock.lock()
        if completed {
          let err = self.error
          lock.unlock()
          cont.resume(returning: err)
        } else {
          continuation = cont
          lock.unlock()
        }
      }

      func wait() async -> Error? {
        return await withCheckedContinuation { cont in
          registerContinuation(cont)
        }
      }
    }

    enum ProbeOutcome {
      case handedOffToChunked(PartialDownloadMeta, URL, Int32, Chunk0CompletionBridge)
      case fallbackSingleGET(dropExistingRecord: Bool)
      case finished
    }

    let probeOutcome: ProbeOutcome = await withCheckedContinuation { probeCont in
      let resumeLock = NSLock()
      var probeContResumed = false
      func resumeProbeOnce(_ value: ProbeOutcome) {
        resumeLock.lock()
        guard !probeContResumed else {
          resumeLock.unlock()
          return
        }
        probeContResumed = true
        resumeLock.unlock()
        probeCont.resume(returning: value)
      }

      var probeStatus = 0
      var probeResp: HTTPURLResponse?
      var singleTempURL: URL?
      var singleFd: Int32 = -1
      var singleBytesWritten: Int64 = 0
      var singleExpectedTotal: Int64 = -1
      var singleOpenError: Error?
      var singleWriteError: Error?
      var lastProgressMs: Int64 = 0
      let speedTracker = SpeedTracker(initialBytes: 0)

      var chunkedMode = false
      var chunkedMeta: PartialDownloadMeta?
      var chunkedFd: Int32 = -1
      var chunk0Offset: Int64 = 0
      var chunk0WriteError: Error?
      let chunk0Bridge = Chunk0CompletionBridge()
      var probeFinished = false

      self.runStreamRequest(
        session: session,
        key: params.key,
        request: probeReq,
        onResponse: { [weak self] httpResp, allow in
          guard let self else { allow(.cancel); return }
          probeResp = httpResp
          probeStatus = httpResp.statusCode

          if probeStatus == 304, params.existingRecord != nil {
            allow(.cancel)
            return
          }
          if probeStatus == 416 {
            allow(.cancel)
            return
          }
          if probeStatus == 200 {
            singleExpectedTotal = httpResp.expectedContentLength
            let stem = CacheCryptoAndHttpUtils.safeFileStem(params.key)
            let tmp = self.storage.getCacheRootURL()
              .appendingPathComponent("\(stem).\(UUID().uuidString).tmp")
            singleTempURL = tmp
            singleFd = Darwin.open(tmp.path, O_CREAT | O_RDWR | O_TRUNC, S_IRUSR | S_IWUSR)
            if singleFd < 0 {
              singleOpenError = PigeonError(
                code: "DISK_WRITE_ERROR",
                message: "Failed to open temporary file",
                details: "\(errno)"
              )
              allow(.cancel)
              return
            }
            allow(.allow)
            return
          }
          if probeStatus == 206 {
            let contentEncoding = httpResp.value(forHTTPHeaderField: "Content-Encoding")
            if let ce = contentEncoding, !ce.isEmpty, ce.caseInsensitiveCompare("identity") != .orderedSame {
              allow(.cancel)
              return
            }
            guard let parsed = CacheCryptoAndHttpUtils.parseContentRange(
              httpResp.value(forHTTPHeaderField: "Content-Range")
            ), parsed.start == 0 else {
              allow(.cancel)
              return
            }
            if parsed.end + 1 >= parsed.total {
              singleExpectedTotal = parsed.total
              let stem = CacheCryptoAndHttpUtils.safeFileStem(params.key)
              let tmp = self.storage.getCacheRootURL()
                .appendingPathComponent("\(stem).\(UUID().uuidString).tmp")
              singleTempURL = tmp
              singleFd = Darwin.open(tmp.path, O_CREAT | O_RDWR | O_TRUNC, S_IRUSR | S_IWUSR)
              if singleFd < 0 {
                singleOpenError = PigeonError(
                  code: "DISK_WRITE_ERROR",
                  message: "Failed to open temporary file",
                  details: "\(errno)"
                )
                allow(.cancel)
                return
              }
              allow(.allow)
              return
            }

            let partialURL = self.storage.getPartialURL(forKey: params.key)
            let fd = Darwin.open(partialURL.path, O_CREAT | O_RDWR | O_TRUNC, S_IRUSR | S_IWUSR)
            if fd < 0 || Darwin.ftruncate(fd, off_t(parsed.total)) != 0 {
              if fd >= 0 { Darwin.close(fd) }
              singleOpenError = PigeonError(
                code: "DISK_WRITE_ERROR",
                message: "Failed to preallocate partial file",
                details: "\(errno)"
              )
              allow(.cancel)
              return
            }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let pTtl = self.config.snapshot().incompleteDownloadTtlSeconds
            let chunks = CacheCryptoAndHttpUtils.planChunks(
              firstEnd: parsed.end,
              totalBytes: parsed.total,
              threads: params.threads,
              targetChunkSize: params.chunkSize
            )
            let meta = PartialDownloadMeta(
              key: params.key,
              url: params.urlString,
              totalBytes: parsed.total,
              contentType: httpResp.value(forHTTPHeaderField: "Content-Type")?
                .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces),
              eTag: httpResp.value(forHTTPHeaderField: "ETag"),
              lastModified: httpResp.value(forHTTPHeaderField: "Last-Modified"),
              cacheControl: httpResp.value(forHTTPHeaderField: "Cache-Control"),
              updatedAtMs: now,
              expiresAtMs: now + pTtl * 1000,
              chunks: chunks
            )
            self.storage.writePartialMetaAtomic(meta)
            chunkedMode = true
            chunkedMeta = meta
            chunkedFd = fd
            allow(.allow)
            resumeProbeOnce(.handedOffToChunked(meta, partialURL, fd, chunk0Bridge))
            return
          }
          allow(.cancel)
        },
        onData: { [weak self] data in
          guard let self else { return }
          if chunkedMode, let meta = chunkedMeta, chunkedFd >= 0 {
            guard chunk0WriteError == nil else { return }
            let chunk0 = meta.chunks[0]
            let remaining = max(0, chunk0.length - chunk0Offset)
            let toWrite = min(Int64(data.count), remaining)
            if toWrite > 0 {
              let slice = toWrite == Int64(data.count) ? data : data.prefix(Int(toWrite))
              if CacheCryptoAndHttpUtils.pwriteAll(fd: chunkedFd, data: slice, offset: chunk0Offset) {
                chunk0Offset += toWrite
                chunk0.setDownloaded(chunk0Offset)
              } else {
                chunk0WriteError = NSError(domain: "DISK_WRITE_ERROR", code: Int(errno))
                self.cancelAllActiveTasks(forKey: params.key)
              }
            }
            return
          }
          if singleFd >= 0 {
            guard singleWriteError == nil else { return }
            if CacheCryptoAndHttpUtils.pwriteAll(fd: singleFd, data: data, offset: singleBytesWritten) {
              singleBytesWritten += Int64(data.count)
              let now = Int64(Date().timeIntervalSince1970 * 1000)
              if now - lastProgressMs >= 50 || singleBytesWritten == singleExpectedTotal {
                lastProgressMs = now
                self.emitProgress(
                  params.key,
                  params.urlString,
                  .inProgress,
                  singleBytesWritten,
                  singleExpectedTotal,
                  nil,
                  nil,
                  speedTracker.sample(currentBytes: singleBytesWritten),
                  1,
                  0,
                  1,
                  false,
                  false
                )
              }
            } else {
              singleWriteError = PigeonError(
                code: "DISK_WRITE_ERROR",
                message: "Disk write failed while streaming response",
                details: "\(errno)"
              )
              self.cancelAllActiveTasks(forKey: params.key)
            }
          }
        },
        onComplete: { [weak self] error in
          guard let self else {
            chunk0Bridge.finish(error: error)
            resumeProbeOnce(.finished)
            return
          }
          if probeFinished { return }
          probeFinished = true

          if chunkedMode {
            let stNow = self.isFlightStopped(params.key)
            let finalErr: Error? = stNow.stopped ? nil : (chunk0WriteError ?? error)
            chunk0Bridge.finish(error: finalErr)
            return
          }

          if singleFd >= 0 {
            Darwin.close(singleFd)
            singleFd = -1
          }

          let stNow = self.isFlightStopped(params.key)
          if stNow.stopped {
            if let tmp = singleTempURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleStoppedFlight(params: params, isPaused: stNow.paused)
            resumeProbeOnce(.finished)
            return
          }

          if probeStatus == 304, let existing = params.existingRecord {
            if self.complete304Revalidated(params: params, existing: existing, response: probeResp) {
              resumeProbeOnce(.finished)
            } else {
              resumeProbeOnce(.fallbackSingleGET(dropExistingRecord: true))
            }
            return
          }

          if probeStatus == 416 {
            if CacheCryptoAndHttpUtils.isZeroLengthContentRange(
              probeResp?.value(forHTTPHeaderField: "Content-Range")
            ) {
              let stem = CacheCryptoAndHttpUtils.safeFileStem(params.key)
              let emptyTmp = self.storage.getCacheRootURL()
                .appendingPathComponent("\(stem).\(UUID().uuidString).tmp")
              try? Data().write(to: emptyTmp)
              self.commitFileToCache(
                params: params,
                sourceFileURL: emptyTmp,
                statusCode: 200,
                contentType: probeResp?.value(forHTTPHeaderField: "Content-Type")?
                  .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces),
                eTag: probeResp?.value(forHTTPHeaderField: "ETag"),
                lastModified: probeResp?.value(forHTTPHeaderField: "Last-Modified"),
                cacheControl: probeResp?.value(forHTTPHeaderField: "Cache-Control"),
                usedChunked: false,
                resumedFromPartial: false,
                chunkCount: 1,
                threadsUsed: 1,
                cleanupPartialMeta: false
              )
              resumeProbeOnce(.finished)
              return
            }
            resumeProbeOnce(.fallbackSingleGET(dropExistingRecord: false))
            return
          }

          if let openError = singleOpenError {
            if let tmp = singleTempURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(params: params, error: openError, httpStatus: nil)
            resumeProbeOnce(.finished)
            return
          }

          if let writeError = singleWriteError {
            if let tmp = singleTempURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(params: params, error: writeError, httpStatus: nil)
            resumeProbeOnce(.finished)
            return
          }

          if probeStatus == 206 && singleTempURL == nil {
            resumeProbeOnce(.fallbackSingleGET(dropExistingRecord: false))
            return
          }

          if probeStatus > 0 && !(200...299).contains(probeStatus) {
            if let tmp = singleTempURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(
              params: params,
              error: PigeonError(
                code: "HTTP_ERROR",
                message: "HTTP \(probeStatus) for \(params.urlString)",
                details: "\(probeStatus)"
              ),
              httpStatus: probeStatus
            )
            resumeProbeOnce(.finished)
            return
          }

          if let error {
            if let tmp = singleTempURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(
              params: params,
              error: error,
              httpStatus: probeStatus > 0 ? probeStatus : nil
            )
            resumeProbeOnce(.finished)
            return
          }

          if singleExpectedTotal >= 0 && singleBytesWritten != singleExpectedTotal {
            if let tmp = singleTempURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(
              params: params,
              error: PigeonError(
                code: "NETWORK_ERROR",
                message: "Truncated response: expected \(singleExpectedTotal) bytes, got \(singleBytesWritten)",
                details: nil
              ),
              httpStatus: probeStatus
            )
            resumeProbeOnce(.finished)
            return
          }

          guard (200...299).contains(probeStatus), let tmp = singleTempURL else {
            if let tmp = singleTempURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(
              params: params,
              error: PigeonError(
                code: "HTTP_ERROR",
                message: "HTTP \(probeStatus) for \(params.urlString)",
                details: "\(probeStatus)"
              ),
              httpStatus: probeStatus
            )
            resumeProbeOnce(.finished)
            return
          }

          self.commitFileToCache(
            params: params,
            sourceFileURL: tmp,
            statusCode: probeStatus,
            contentType: probeResp?.value(forHTTPHeaderField: "Content-Type")?
              .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces),
            eTag: probeResp?.value(forHTTPHeaderField: "ETag"),
            lastModified: probeResp?.value(forHTTPHeaderField: "Last-Modified"),
            cacheControl: probeResp?.value(forHTTPHeaderField: "Cache-Control"),
            usedChunked: false,
            resumedFromPartial: false,
            chunkCount: 1,
            threadsUsed: 1,
            cleanupPartialMeta: false
          )
          resumeProbeOnce(.finished)
        }
      )
    }

    switch probeOutcome {
    case .finished:
      return
    case .fallbackSingleGET(let dropExistingRecord):
      let nextParams = dropExistingRecord
        ? DownloadParams(
            startMs: params.startMs,
            urlString: params.urlString,
            requestURL: params.requestURL,
            key: params.key,
            tag: params.tag,
            fileExtension: params.fileExtension,
            headers: params.headers,
            ttlOverride: params.ttlOverride,
            forceRefresh: params.forceRefresh,
            fallbackToCacheOnError: params.fallbackToCacheOnError,
            pinned: params.pinned,
            checksumAlgorithm: params.checksumAlgorithm,
            expectedChecksum: params.expectedChecksum,
            existingRecord: nil,
            enableChunked: params.enableChunked,
            enableResumable: params.enableResumable,
            threads: params.threads,
            chunkSize: params.chunkSize
          )
        : params
      await runSingleStreamGET(params: nextParams, session: session)
      return
    case .handedOffToChunked(let meta, let partialURL, let fd, let chunk0Bridge):
      await runChunkedWorkers(
        params: params,
        session: session,
        meta: meta,
        partialURL: partialURL,
        isResumed: false,
        hasRestartedAfterMutation: hasRestartedAfterMutation,
        externalChunk0Waiter: { await chunk0Bridge.wait() },
        externalChunk0Fd: fd
      )
    }
  }

  // MARK: - Swift Concurrency 并发分片工作引擎 / Async Chunked Workers

  private func runChunkedWorkers(
    params: DownloadParams,
    session: URLSession,
    meta: PartialDownloadMeta,
    partialURL: URL,
    isResumed: Bool,
    hasRestartedAfterMutation: Bool,
    externalChunk0Waiter: (() async -> Error?)?,
    externalChunk0Fd: Int32
  ) async {
    let fd: Int32
    if externalChunk0Fd >= 0 {
      fd = externalChunk0Fd
    } else {
      fd = Darwin.open(partialURL.path, O_RDWR)
      if fd < 0 {
        handleDownloadFailure(
          params: params,
          error: PigeonError(code: "DISK_WRITE_ERROR", message: "Failed to open partial file", details: "-4"),
          httpStatus: nil
        )
        return
      }
    }

    final class CoordinatorState: @unchecked Sendable {
      private let lock = NSLock()
      private var pendingQueue: [ChunkMeta]
      private var activeWorkerCount: Int
      private var peakWorkerCount: Int
      private var fatalError: Error?
      private var mutationDetected: Bool = false
      private var lastProgressMs: Int64 = 0
      private var lastMetaFlushMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)

      init(pending: [ChunkMeta], initialActive: Int) {
        self.pendingQueue = pending
        self.activeWorkerCount = initialActive
        self.peakWorkerCount = max(1, initialActive)
      }

      func shouldEmitProgress(now: Int64, force: Bool) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        if !force && now - lastProgressMs < 50 {
          return nil
        }
        lastProgressMs = now
        return activeWorkerCount
      }

      func shouldFlushMeta(now: Int64, force: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !force && now - lastMetaFlushMs < 250 {
          return false
        }
        lastMetaFlushMs = now
        return true
      }

      func isAborted() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return fatalError != nil || mutationDetected
      }

      func markMutated() {
        lock.lock()
        mutationDetected = true
        lock.unlock()
      }

      func setFatalErrorIfNil(_ error: Error) {
        lock.lock()
        if fatalError == nil {
          fatalError = error
        }
        lock.unlock()
      }

      func popNextChunkAndTrackActive() -> ChunkMeta? {
        lock.lock()
        defer { lock.unlock() }
        if fatalError != nil || mutationDetected || pendingQueue.isEmpty {
          return nil
        }
        let nextChunk = pendingQueue.removeFirst()
        activeWorkerCount += 1
        if activeWorkerCount > peakWorkerCount {
          peakWorkerCount = activeWorkerCount
        }
        return nextChunk
      }

      func decrementActiveWorker() {
        lock.lock()
        activeWorkerCount = max(0, activeWorkerCount - 1)
        lock.unlock()
      }

      func isMutationDetected() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return mutationDetected
      }

      func getFatalError() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return fatalError
      }

      func getPeakWorkerCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return peakWorkerCount
      }
    }

    let initialPending = meta.chunks.filter { c in
      if externalChunk0Waiter != nil && c.index == 0 { return false }
      return !c.isComplete
    }
    let coord = CoordinatorState(
      pending: initialPending,
      initialActive: externalChunk0Waiter != nil ? 1 : 0
    )
    let speedTracker = SpeedTracker(initialBytes: meta.downloadedBytes)
    let totalChunks = meta.chunks.count

    func emitChunkProgress(force: Bool = false) {
      let now = Int64(Date().timeIntervalSince1970 * 1000)
      guard let active = coord.shouldEmitProgress(now: now, force: force) else {
        return
      }

      let received = meta.downloadedBytes
      let completed = meta.completedChunks
      emitProgress(
        params.key,
        params.urlString,
        .inProgress,
        min(received, meta.totalBytes),
        meta.totalBytes,
        nil,
        nil,
        speedTracker.sample(currentBytes: received),
        Int64(active),
        Int64(completed),
        Int64(totalChunks),
        totalChunks > 1,
        isResumed
      )
    }

    func flushMeta(force: Bool = false) {
      let now = Int64(Date().timeIntervalSince1970 * 1000)
      guard coord.shouldFlushMeta(now: now, force: force) else {
        return
      }

      let pTtl = config.snapshot().incompleteDownloadTtlSeconds
      meta.updateTimestamps(updatedAtMs: now, expiresAtMs: now + pTtl * 1000)
      storage.writePartialMetaAtomic(meta)
    }

    func downloadChunkAsync(_ chunk: ChunkMeta) async {
      let snap = config.snapshot()
      let maxRetries = snap.maxChunkRetries
      let baseDelay = snap.chunkRetryDelayMs

      var attempt = 0
      while !chunk.isComplete {
        if isFlightStopped(params.key).stopped { return }
        if coord.isAborted() { return }

        let rangeStart = chunk.start + chunk.getDownloaded()
        var extra: [String: String] = [
          "Range": "bytes=\(rangeStart)-\(chunk.end)",
          "Accept-Encoding": "identity",
        ]
        if CacheCryptoAndHttpUtils.isStrongETag(meta.eTag), let eTag = meta.eTag {
          extra["If-Range"] = eTag
        } else if let lm = meta.lastModified, !lm.isEmpty {
          extra["If-Range"] = lm
        }

        let req = makeURLRequest(
          url: params.requestURL,
          requestHeaders: params.headers,
          extraHeaders: extra
        )

        struct AttemptResult {
          let statusCode: Int
          let error: Error?
          let mutated: Bool
          let isDiskWriteError: Bool
        }

        let attemptResult: AttemptResult = await withCheckedContinuation { cont in
          let contLock = NSLock()
          var statusCode = 0
          var chunkErr: Error?
          var mutated = false
          var sinceMetaBytes: Int64 = 0
          var resumed = false

          self.runStreamRequest(
            session: session,
            key: params.key,
            request: req,
            onResponse: { resp, allow in
              statusCode = resp.statusCode
              if statusCode == 200 || statusCode == 412 || statusCode == 416 {
                mutated = true
                allow(.cancel)
                return
              }
              if statusCode == 206 {
                let ce = resp.value(forHTTPHeaderField: "Content-Encoding")
                if let ce, !ce.isEmpty, ce.caseInsensitiveCompare("identity") != .orderedSame {
                  mutated = true
                  allow(.cancel)
                  return
                }
                guard let cr = CacheCryptoAndHttpUtils.parseContentRange(
                  resp.value(forHTTPHeaderField: "Content-Range")
                ), cr.start == rangeStart, cr.end >= rangeStart, cr.total == meta.totalBytes else {
                  mutated = true
                  allow(.cancel)
                  return
                }
                if let expectedETag = meta.eTag, !expectedETag.isEmpty,
                   let respETag = resp.value(forHTTPHeaderField: "ETag"), !respETag.isEmpty,
                   respETag != expectedETag
                {
                  mutated = true
                  allow(.cancel)
                  return
                }
                if let expectedLm = meta.lastModified, !expectedLm.isEmpty,
                   let respLm = resp.value(forHTTPHeaderField: "Last-Modified"), !respLm.isEmpty,
                   respLm != expectedLm
                {
                  mutated = true
                  allow(.cancel)
                  return
                }
                allow(.allow)
                return
              }
              allow(.cancel)
            },
            onData: { [weak self] data in
              guard chunkErr == nil else { return }
              let curDownloaded = chunk.getDownloaded()
              let remaining = max(0, chunk.length - curDownloaded)
              let toWrite = min(Int64(data.count), remaining)
              if toWrite > 0 {
                let slice = toWrite == Int64(data.count) ? data : data.prefix(Int(toWrite))
                let writeOffset = chunk.start + curDownloaded
                if CacheCryptoAndHttpUtils.pwriteAll(fd: fd, data: slice, offset: writeOffset) {
                  chunk.addDownloaded(toWrite)
                  sinceMetaBytes += toWrite
                  emitChunkProgress(force: false)
                  if sinceMetaBytes >= 512 * 1024 {
                    sinceMetaBytes = 0
                    flushMeta(force: false)
                  }
                } else {
                  chunkErr = NSError(domain: "DISK_WRITE_ERROR", code: Int(errno))
                  self?.cancelAllActiveTasks(forKey: params.key)
                }
              }
            },
            onComplete: { err in
              contLock.lock()
              guard !resumed else {
                contLock.unlock()
                return
              }
              resumed = true
              contLock.unlock()
              let diskErr = chunkErr != nil
              cont.resume(returning: AttemptResult(
                statusCode: statusCode,
                error: chunkErr ?? err,
                mutated: mutated,
                isDiskWriteError: diskErr
              ))
            }
          )
        }

        if attemptResult.mutated {
          coord.markMutated()
          cancelAllActiveTasks(forKey: params.key)
          return
        }

        if isFlightStopped(params.key).stopped || coord.isAborted() { return }

        if attemptResult.isDiskWriteError, let diskErr = attemptResult.error {
          coord.setFatalErrorIfNil(diskErr)
          cancelAllActiveTasks(forKey: params.key)
          return
        }

        if attemptResult.error == nil && attemptResult.statusCode == 206 && chunk.isComplete {
          flushMeta(force: true)
          emitChunkProgress(force: false)
          return
        }

        let recoverable =
          (attemptResult.statusCode == 0 && attemptResult.error != nil) ||
          (attemptResult.statusCode == 206 && !chunk.isComplete) ||
          CacheCryptoAndHttpUtils.isRecoverableHttpStatus(attemptResult.statusCode)
        if recoverable && attempt < maxRetries {
          let delayMs = min(Int64(10000), baseDelay * Int64(1 << min(attempt, 10)))
          attempt += 1
          await sleepInterruptibleAsync(
            delayMs: delayMs,
            key: params.key,
            shouldStop: { coord.isAborted() }
          )
          continue
        }

        if attemptResult.statusCode > 0 && attemptResult.statusCode != 206 {
          coord.setFatalErrorIfNil(
            PigeonError(
              code: "HTTP_ERROR",
              message: "Chunk \(chunk.index) failed with HTTP \(attemptResult.statusCode)",
              details: "\(attemptResult.statusCode)"
            )
          )
        } else {
          coord.setFatalErrorIfNil(
            attemptResult.error ?? PigeonError(
              code: "HTTP_ERROR",
              message: "Chunk \(chunk.index) failed with HTTP \(attemptResult.statusCode)",
              details: "\(attemptResult.statusCode)"
            )
          )
        }
        cancelAllActiveTasks(forKey: params.key)
        return
      }
    }

    func runWorkerLoop() async {
      while true {
        if isFlightStopped(params.key).stopped || coord.isAborted() { return }
        guard let nextChunk = coord.popNextChunkAndTrackActive() else {
          return
        }

        await downloadChunkAsync(nextChunk)

        coord.decrementActiveWorker()
      }
    }

    emitChunkProgress(force: true)

    let siblingCount = externalChunk0Waiter != nil
      ? max(0, min(params.threads - 1, initialPending.count))
      : max(0, min(params.threads, initialPending.count))

    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<siblingCount {
        group.addTask {
          await runWorkerLoop()
        }
      }

      if let chunk0Waiter = externalChunk0Waiter {
        group.addTask {
          let c0Err = await chunk0Waiter()
          let chunk0 = meta.chunks[0]
          if !chunk0.isComplete && !self.isFlightStopped(params.key).stopped && !coord.isAborted() {
            let isDiskWriteErr = (c0Err as NSError?)?.domain == "DISK_WRITE_ERROR"
            if isDiskWriteErr, let c0Err {
              coord.setFatalErrorIfNil(c0Err)
              self.cancelAllActiveTasks(forKey: params.key)
            } else {
              await downloadChunkAsync(chunk0)
            }
          }
          coord.decrementActiveWorker()
          flushMeta(force: true)
          emitChunkProgress(force: false)
          await runWorkerLoop()
        }
      }
    }

    if fd >= 0 {
      Darwin.fsync(fd)
      Darwin.close(fd)
    }
    flushMeta(force: true)

    let stAfter = isFlightStopped(params.key)
    if stAfter.stopped {
      handleStoppedFlight(params: params, isPaused: stAfter.paused)
      return
    }

    if coord.isMutationDetected() {
      storage.deletePartialFiles(forKey: params.key)
      if hasRestartedAfterMutation {
        handleDownloadFailure(
          params: params,
          error: PigeonError(
            code: "REMOTE_FILE_MUTATED",
            message: "Remote file mutated repeatedly",
            details: nil
          ),
          httpStatus: nil
        )
        return
      }
      await runDownloadLifecycle(
        params: params,
        session: session,
        hasRestartedAfterMutation: true
      )
      return
    }

    if let err = coord.getFatalError() {
      if !params.enableResumable {
        storage.deletePartialFiles(forKey: params.key)
      }
      handleDownloadFailure(params: params, error: err, httpStatus: nil)
      return
    }

    let finalSize =
      (try? FileManager.default.attributesOfItem(atPath: partialURL.path)[.size] as? NSNumber)?
      .int64Value ?? -1
    guard finalSize == meta.totalBytes, meta.chunks.allSatisfy({ $0.isComplete }) else {
      handleDownloadFailure(
        params: params,
        error: PigeonError(code: "DOWNLOAD_INCOMPLETE", message: "Partial file incomplete", details: nil),
        httpStatus: nil
      )
      return
    }

    commitFileToCache(
      params: params,
      sourceFileURL: partialURL,
      statusCode: 206,
      contentType: meta.contentType,
      eTag: meta.eTag,
      lastModified: meta.lastModified,
      cacheControl: meta.cacheControl,
      usedChunked: totalChunks > 1,
      resumedFromPartial: isResumed,
      chunkCount: totalChunks,
      threadsUsed: max(1, coord.getPeakWorkerCount()),
      cleanupPartialMeta: true
    )
  }

  // MARK: - 单流下载与提交 / Single-Stream GET & Commit

  private func runSingleStreamGET(params: DownloadParams, session: URLSession) async {
    let snap = config.snapshot()
    var extraHeaders: [String: String] = [:]
    if snap.respectHttpCacheHeaders, let existing = params.existingRecord {
      if let eTag = existing.eTag, !eTag.isEmpty { extraHeaders["If-None-Match"] = eTag }
      if let lm = existing.lastModified, !lm.isEmpty { extraHeaders["If-Modified-Since"] = lm }
    }
    let req = makeURLRequest(
      url: params.requestURL,
      requestHeaders: params.headers,
      extraHeaders: extraHeaders
    )

    let needsFreshRetry: Bool = await withCheckedContinuation { cont in
      let contLock = NSLock()
      var status = 0
      var respRef: HTTPURLResponse?
      var tmpURL: URL?
      var fd: Int32 = -1
      var written: Int64 = 0
      var expectedTotal: Int64 = -1
      var openError: Error?
      var writeError: Error?
      var lastProgressMs: Int64 = 0
      let speedTracker = SpeedTracker(initialBytes: 0)
      var resumed = false
      func finishOnce(_ retryWithoutExisting: Bool = false) {
        contLock.lock()
        guard !resumed else {
          contLock.unlock()
          return
        }
        resumed = true
        contLock.unlock()
        cont.resume(returning: retryWithoutExisting)
      }

      self.runStreamRequest(
        session: session,
        key: params.key,
        request: req,
        onResponse: { [weak self] resp, allow in
          guard let self else { allow(.cancel); return }
          respRef = resp
          status = resp.statusCode
          if status == 304, params.existingRecord != nil {
            allow(.cancel)
            return
          }
          guard (200...299).contains(status) else {
            allow(.cancel)
            return
          }
          expectedTotal = resp.expectedContentLength
          let stem = CacheCryptoAndHttpUtils.safeFileStem(params.key)
          let tmp = self.storage.getCacheRootURL()
            .appendingPathComponent("\(stem).\(UUID().uuidString).tmp")
          tmpURL = tmp
          fd = Darwin.open(tmp.path, O_CREAT | O_RDWR | O_TRUNC, S_IRUSR | S_IWUSR)
          if fd < 0 {
            openError = PigeonError(
              code: "DISK_WRITE_ERROR",
              message: "Failed to open temporary file",
              details: "\(errno)"
            )
            allow(.cancel)
            return
          }
          allow(.allow)
        },
        onData: { [weak self] data in
          guard let self, fd >= 0, writeError == nil else { return }
          if CacheCryptoAndHttpUtils.pwriteAll(fd: fd, data: data, offset: written) {
            written += Int64(data.count)
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            if now - lastProgressMs >= 50 || written == expectedTotal {
              lastProgressMs = now
              self.emitProgress(
                params.key,
                params.urlString,
                .inProgress,
                written,
                expectedTotal,
                nil,
                nil,
                speedTracker.sample(currentBytes: written),
                1,
                0,
                1,
                false,
                false
              )
            }
          } else {
            writeError = PigeonError(
              code: "DISK_WRITE_ERROR",
              message: "Disk write failed while streaming response",
              details: "\(errno)"
            )
            self.cancelAllActiveTasks(forKey: params.key)
          }
        },
        onComplete: { [weak self] error in
          guard let self else { finishOnce(); return }
          if fd >= 0 {
            Darwin.close(fd)
            fd = -1
          }
          let st = self.isFlightStopped(params.key)
          if st.stopped {
            if let tmp = tmpURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleStoppedFlight(params: params, isPaused: st.paused)
            finishOnce()
            return
          }
          if status == 304, let existing = params.existingRecord {
            if self.complete304Revalidated(params: params, existing: existing, response: respRef) {
              finishOnce(false)
            } else {
              finishOnce(true)
            }
            return
          }
          if let openErr = openError {
            if let tmp = tmpURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(params: params, error: openErr, httpStatus: nil)
            finishOnce()
            return
          }
          if let writeErr = writeError {
            if let tmp = tmpURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(params: params, error: writeErr, httpStatus: nil)
            finishOnce()
            return
          }
          if status > 0 && !(200...299).contains(status) {
            if let tmp = tmpURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(
              params: params,
              error: PigeonError(
                code: "HTTP_ERROR",
                message: "HTTP \(status) for \(params.urlString)",
                details: "\(status)"
              ),
              httpStatus: status
            )
            finishOnce()
            return
          }
          if let error {
            if let tmp = tmpURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(
              params: params,
              error: error,
              httpStatus: status > 0 ? status : nil
            )
            finishOnce()
            return
          }
          if expectedTotal >= 0 && written != expectedTotal {
            if let tmp = tmpURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(
              params: params,
              error: PigeonError(
                code: "NETWORK_ERROR",
                message: "Truncated response: expected \(expectedTotal) bytes, got \(written)",
                details: nil
              ),
              httpStatus: status
            )
            finishOnce()
            return
          }
          guard (200...299).contains(status), let tmp = tmpURL else {
            if let tmp = tmpURL { try? FileManager.default.removeItem(at: tmp) }
            self.handleDownloadFailure(
              params: params,
              error: PigeonError(
                code: "HTTP_ERROR",
                message: "HTTP \(status) for \(params.urlString)",
                details: "\(status)"
              ),
              httpStatus: status
            )
            finishOnce()
            return
          }
          self.commitFileToCache(
            params: params,
            sourceFileURL: tmp,
            statusCode: status,
            contentType: respRef?.value(forHTTPHeaderField: "Content-Type")?
              .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces),
            eTag: respRef?.value(forHTTPHeaderField: "ETag"),
            lastModified: respRef?.value(forHTTPHeaderField: "Last-Modified"),
            cacheControl: respRef?.value(forHTTPHeaderField: "Cache-Control"),
            usedChunked: false,
            resumedFromPartial: false,
            chunkCount: 1,
            threadsUsed: 1,
            cleanupPartialMeta: false
          )
          finishOnce()
        }
      )
    }

    if needsFreshRetry {
      let freshParams = DownloadParams(
        startMs: params.startMs,
        urlString: params.urlString,
        requestURL: params.requestURL,
        key: params.key,
        tag: params.tag,
        fileExtension: params.fileExtension,
        headers: params.headers,
        ttlOverride: params.ttlOverride,
        forceRefresh: params.forceRefresh,
        fallbackToCacheOnError: params.fallbackToCacheOnError,
        pinned: params.pinned,
        checksumAlgorithm: params.checksumAlgorithm,
        expectedChecksum: params.expectedChecksum,
        existingRecord: nil,
        enableChunked: params.enableChunked,
        enableResumable: params.enableResumable,
        threads: params.threads,
        chunkSize: params.chunkSize
      )
      await runSingleStreamGET(params: freshParams, session: session)
    }
  }

  @discardableResult
  private func complete304Revalidated(
    params: DownloadParams,
    existing: CacheRecord,
    response: HTTPURLResponse?
  ) -> Bool {
    let snap = config.snapshot()
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let cacheControl = response?.value(forHTTPHeaderField: "Cache-Control")
    let ttlSec = params.ttlOverride
      ?? (snap.respectHttpCacheHeaders ? CacheCryptoAndHttpUtils.parseMaxAgeSeconds(cacheControl) : nil)
      ?? snap.defaultTtlSeconds

    guard let wireEntry = storage.updateAfter304(
      key: params.key,
      existing: existing,
      now: now,
      ttlSec: ttlSec,
      newETag: response?.value(forHTTPHeaderField: "ETag"),
      newLastModified: response?.value(forHTTPHeaderField: "Last-Modified"),
      tag: params.tag,
      pinned: params.pinned
    ) else {
      return false
    }
    emitProgress(
      params.key,
      params.urlString,
      .cacheHit,
      wireEntry.sizeBytes,
      wireEntry.sizeBytes,
      wireEntry.filePath,
      nil,
      0,
      0,
      1,
      1,
      false,
      false
    )
    finishInFlight(
      key: params.key,
      outcome: .success(
        WireCacheFetchResult(
          entry: wireEntry,
          source: .revalidated,
          httpStatusCode: 304,
          elapsedMs: now - params.startMs,
          usedChunkedDownload: false,
          resumedFromPartial: false,
          chunkCount: 1,
          threadsUsed: 1
        )
      )
    )
    return true
  }

  private func commitFileToCache(
    params: DownloadParams,
    sourceFileURL: URL,
    statusCode: Int,
    contentType: String?,
    eTag: String?,
    lastModified: String?,
    cacheControl: String?,
    usedChunked: Bool,
    resumedFromPartial: Bool,
    chunkCount: Int,
    threadsUsed: Int,
    cleanupPartialMeta: Bool
  ) {
    let byteCount =
      (try? FileManager.default.attributesOfItem(atPath: sourceFileURL.path)[.size] as? NSNumber)?
      .int64Value ?? 0

    var computedHash: String?
    if params.checksumAlgorithm != .none {
      let hash = CacheCryptoAndHttpUtils.computeFileHashStreaming(
        fileURL: sourceFileURL,
        algorithm: params.checksumAlgorithm.wireString
      )
      computedHash = hash
      if let expected = params.expectedChecksum, !expected.isEmpty, hash.lowercased() != expected {
        try? FileManager.default.removeItem(at: sourceFileURL)
        storage.deletePartialFiles(forKey: params.key)
        emitProgress(
          params.key,
          params.urlString,
          .failed,
          byteCount,
          byteCount,
          nil,
          "Checksum mismatch",
          0,
          0,
          0,
          0,
          false,
          false
        )
        finishInFlight(
          key: params.key,
          outcome: .failure(
            PigeonError(
              code: "CHECKSUM_MISMATCH",
              message: "Checksum mismatch: expected \(expected), got \(hash)",
              details: "-3"
            )
          )
        )
        return
      }
    }

    let ext = CacheCryptoAndHttpUtils.inferExtension(
      url: params.urlString,
      mimeType: contentType,
      explicitExtension: params.fileExtension
    )
    let stem = CacheCryptoAndHttpUtils.safeFileStem(params.key)
    let destURL = storage.getCacheRootURL().appendingPathComponent("\(stem).\(ext)")
    if Darwin.rename(sourceFileURL.path, destURL.path) != 0 {
      let errCode = errno
      try? FileManager.default.removeItem(at: sourceFileURL)
      if cleanupPartialMeta {
        storage.deletePartialFiles(forKey: params.key)
      }
      emitProgress(
        params.key,
        params.urlString,
        .failed,
        0,
        -1,
        nil,
        "Atomic rename failed (errno \(errCode))",
        0,
        0,
        0,
        0,
        false,
        false
      )
      finishInFlight(
        key: params.key,
        outcome: .failure(
          PigeonError(
            code: "DISK_WRITE_ERROR",
            message: "Atomic rename failed (errno \(errCode))",
            details: "-4"
          )
        )
      )
      return
    }

    if cleanupPartialMeta {
      try? FileManager.default.removeItem(at: storage.getPartialMetaURL(forKey: params.key))
      try? FileManager.default.removeItem(
        at: storage.getCacheRootURL().appendingPathComponent("\(stem).partial.meta.tmp")
      )
    }

    let snap = config.snapshot()
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let ttlSec = params.ttlOverride
      ?? (snap.respectHttpCacheHeaders ? CacheCryptoAndHttpUtils.parseMaxAgeSeconds(cacheControl) : nil)
      ?? snap.defaultTtlSeconds
    let record = CacheRecord(
      key: params.key,
      url: params.urlString,
      filePath: destURL.path,
      sizeBytes: byteCount,
      createdAtMs: now,
      lastAccessedAtMs: now,
      expiresAtMs: now + ttlSec * 1000,
      hitCount: 1,
      tag: params.tag,
      mimeType: contentType ?? "application/octet-stream",
      eTag: eTag,
      lastModified: lastModified,
      checksum: computedHash,
      checksumAlgorithm: params.checksumAlgorithm.wireString,
      pinned: params.pinned
    )
    let wireEntry = storage.putRecord(record, immediatePersist: true)

    emitProgress(
      params.key,
      params.urlString,
      .completed,
      byteCount,
      byteCount,
      destURL.path,
      nil,
      0,
      0,
      Int64(chunkCount),
      Int64(chunkCount),
      usedChunked,
      resumedFromPartial
    )
    finishInFlight(
      key: params.key,
      outcome: .success(
        WireCacheFetchResult(
          entry: wireEntry,
          source: .networkDownload,
          httpStatusCode: Int64(statusCode),
          elapsedMs: Int64(Date().timeIntervalSince1970 * 1000) - params.startMs,
          usedChunkedDownload: usedChunked,
          resumedFromPartial: resumedFromPartial,
          chunkCount: Int64(chunkCount),
          threadsUsed: Int64(threadsUsed)
        )
      )
    )
  }

  private func handleDownloadFailure(params: DownloadParams, error: Error, httpStatus: Int?) {
    let isChecksumMismatch = (error as? PigeonError)?.code == "CHECKSUM_MISMATCH"
    if !isChecksumMismatch,
       params.fallbackToCacheOnError,
       let existing = params.existingRecord,
       FileManager.default.fileExists(atPath: existing.filePath)
    {
      let fallbackWire = existing.toWire()
      emitProgress(
        params.key,
        params.urlString,
        .cacheHit,
        fallbackWire.sizeBytes,
        fallbackWire.sizeBytes,
        fallbackWire.filePath,
        nil,
        0,
        0,
        1,
        1,
        false,
        false
      )
      finishInFlight(
        key: params.key,
        outcome: .success(
          WireCacheFetchResult(
            entry: fallbackWire,
            source: .staleCacheFallback,
            httpStatusCode: httpStatus.map { Int64($0) },
            elapsedMs: Int64(Date().timeIntervalSince1970 * 1000) - params.startMs,
            usedChunkedDownload: false,
            resumedFromPartial: false,
            chunkCount: 1,
            threadsUsed: 1
          )
        )
      )
      return
    }
    emitProgress(
      params.key,
      params.urlString,
      .failed,
      0,
      -1,
      nil,
      error.localizedDescription,
      0,
      0,
      0,
      0,
      false,
      false
    )
    if let pigeonErr = error as? PigeonError {
      finishInFlight(key: params.key, outcome: .failure(pigeonErr))
    } else {
      let ns = error as NSError
      finishInFlight(
        key: params.key,
        outcome: .failure(
          PigeonError(code: "NETWORK_ERROR", message: error.localizedDescription, details: "\(ns.code)")
        )
      )
    }
  }

  // MARK: - URLSessionDataDelegate

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    downloadLock.lock()
    let state = streamTaskStates[dataTask.taskIdentifier]
    downloadLock.unlock()
    guard let state, let httpResp = response as? HTTPURLResponse else {
      completionHandler(.cancel)
      return
    }
    state.onResponse(httpResp, completionHandler)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    downloadLock.lock()
    let state = streamTaskStates[dataTask.taskIdentifier]
    if let key = state?.key {
      inFlightDownloads[key]?.lastActivityMs = Int64(Date().timeIntervalSince1970 * 1000)
    }
    downloadLock.unlock()
    state?.onData(data)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    downloadLock.lock()
    let state = streamTaskStates[task.taskIdentifier]
    downloadLock.unlock()
    state?.onComplete(error)
  }
}
