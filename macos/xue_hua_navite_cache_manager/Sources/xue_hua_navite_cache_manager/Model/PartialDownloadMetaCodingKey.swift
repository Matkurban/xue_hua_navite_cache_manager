import Foundation

/// `PartialDownloadMeta` 的 `Codable` 字段编码键 / Coding keys for `PartialDownloadMeta`.
internal enum PartialDownloadMetaCodingKey: String, CodingKey {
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
