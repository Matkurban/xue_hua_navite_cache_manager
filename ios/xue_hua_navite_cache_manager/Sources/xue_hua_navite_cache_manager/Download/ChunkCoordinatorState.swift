import Foundation

/// 多线程分片工作协程的共享同步协调状态。
///
/// Thread-safe shared coordination state for concurrent chunked download workers.
internal final class ChunkCoordinatorState: @unchecked Sendable {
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
