import Foundation

/// 单个分片单次 HTTP Range 尝试结果 / Single HTTP Range attempt result for a chunk.
internal struct ChunkAttemptResult {
  let statusCode: Int
  let error: Error?
  let mutated: Bool
  let isDiskWriteError: Bool
}
