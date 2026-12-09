import Foundation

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
