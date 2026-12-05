/// 当磁盘缓存超出最大字节或条目配额时所采用的淘汰策略。
///
/// Eviction strategy used when the cache exceeds its maximum disk byte quota.
enum CacheEvictionPolicy {
  /// 最近最少使用：优先淘汰 `lastAccessedAt` 最旧的条目。
  ///
  /// Least Recently Used: evicts entries with the oldest `lastAccessedAt` timestamp first.
  lru('lru'),

  /// 最少使用频率：优先淘汰 `hitCount` 最低的条目，相同时按 `lastAccessedAt` 升序淘汰。
  ///
  /// Least Frequently Used: evicts entries with the lowest `hitCount` first, breaking ties by `lastAccessedAt`.
  lfu('lfu'),

  /// 先进先出：优先淘汰 `createdAt` 最旧的条目。
  ///
  /// First In, First Out: evicts entries with the oldest `createdAt` timestamp first.
  fifo('fifo'),

  /// 仅清理过期条目（`expiresAt` 已早于当前时间）。
  ///
  /// Evicts only expired entries (where `expiresAt` is in the past).
  ttlOnly('ttlOnly');

  const CacheEvictionPolicy(this.wireValue);

  /// 通过跨平台通道传输的序列化字符串值。
  ///
  /// Serialized string value sent over the platform channel.
  final String wireValue;

  /// 根据 [wireValue] 解析对应的 [CacheEvictionPolicy]，未知值默认返回 [lru]。
  ///
  /// Parses a [CacheEvictionPolicy] from its [wireValue], defaulting to [CacheEvictionPolicy.lru].
  ///
  /// 参数 / Parameters:
  /// - [value]: 序列化字符串值 / Serialized string value.
  static CacheEvictionPolicy fromWire(String? value) {
    for (final policy in CacheEvictionPolicy.values) {
      if (policy.wireValue == value) {
        return policy;
      }
    }
    return CacheEvictionPolicy.lru;
  }
}
