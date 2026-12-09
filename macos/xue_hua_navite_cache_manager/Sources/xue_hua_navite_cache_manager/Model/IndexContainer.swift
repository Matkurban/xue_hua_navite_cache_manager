import Foundation

/// 持久化在 `cache_index_v1.json` 中的索引容器。
///
/// JSON container persisted in `cache_index_v1.json`.
internal struct IndexContainer: Codable {
  var hitCount: Int64
  var missCount: Int64
  var evictionCount: Int64
  var entries: [CacheRecord]
}
