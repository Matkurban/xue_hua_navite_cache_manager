import Foundation

/// `ChunkMeta` 的 `Codable` 字段编码键 / Coding keys for `ChunkMeta`.
internal enum ChunkMetaCodingKey: String, CodingKey {
  case index
  case start
  case end
  case downloaded
}
