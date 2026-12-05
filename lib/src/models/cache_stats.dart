/// 缓存存储的聚合统计与可观测指标。
///
/// Aggregated statistics and telemetry for the cache store.
class CacheStats {
  /// 创建一个 [CacheStats] 实例。
  ///
  /// Constructs a [CacheStats] instance.
  const CacheStats({
    required this.totalEntries,
    required this.totalBytes,
    required this.expiredEntries,
    required this.pinnedEntries,
    required this.maxDiskCacheBytes,
    required this.cacheDirectoryPath,
    required this.hitCount,
    required this.missCount,
    required this.evictionCount,
    required this.bytesByTag,
  });

  /// 从序列化 Map 反序列化构造 [CacheStats]。
  ///
  /// Deserializes [CacheStats] from a platform channel map.
  ///
  /// 参数 / Parameters:
  /// - [map]: 序列化后的统计映射 / Serialized statistics map.
  factory CacheStats.fromMap(Map<Object?, Object?> map) {
    final rawTags = map['bytesByTag'] as Map<Object?, Object?>?;
    final parsedTags = <String, int>{};
    if (rawTags != null) {
      for (final entry in rawTags.entries) {
        final k = entry.key?.toString();
        final v = (entry.value as num?)?.toInt();
        if (k != null && v != null) {
          parsedTags[k] = v;
        }
      }
    }
    return CacheStats(
      totalEntries: (map['totalEntries'] as num?)?.toInt() ?? 0,
      totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
      expiredEntries: (map['expiredEntries'] as num?)?.toInt() ?? 0,
      pinnedEntries: (map['pinnedEntries'] as num?)?.toInt() ?? 0,
      maxDiskCacheBytes: (map['maxDiskCacheBytes'] as num?)?.toInt() ?? 0,
      cacheDirectoryPath: (map['cacheDirectoryPath'] as String?) ?? '',
      hitCount: (map['hitCount'] as num?)?.toInt() ?? 0,
      missCount: (map['missCount'] as num?)?.toInt() ?? 0,
      evictionCount: (map['evictionCount'] as num?)?.toInt() ?? 0,
      bytesByTag: parsedTags,
    );
  }

  /// 当前已存储的缓存文件总条目数。
  ///
  /// Total number of cached files currently stored.
  final int totalEntries;

  /// 当前所有缓存文件占用的磁盘或浏览器存储总字节数。
  ///
  /// Total disk or storage bytes occupied by cached files.
  final int totalBytes;

  /// 当前已超过过期时间戳的条目数量。
  ///
  /// Number of entries currently past their expiration timestamp.
  final int expiredEntries;

  /// 当前已标记为 `pinned` 的条目数量。
  ///
  /// Number of entries marked as `pinned`.
  final int pinnedEntries;

  /// 已配置的最大磁盘缓存配额（字节）。
  ///
  /// Configured maximum cache quota in bytes.
  final int maxDiskCacheBytes;

  /// 当前激活缓存目录的绝对路径（Web 端为虚拟存储标识）。
  ///
  /// Absolute path to the active cache directory (or virtual storage identifier on Web).
  final String cacheDirectoryPath;

  /// 当前会话/索引生命周期内的累计缓存命中次数。
  ///
  /// Cumulative cache hits during the current session/index lifetime.
  final int hitCount;

  /// 当前会话/索引生命周期内的累计缓存未命中次数。
  ///
  /// Cumulative cache misses during the current session/index lifetime.
  final int missCount;

  /// 因配额或 TTL 清理累计淘汰的条目数。
  ///
  /// Cumulative number of entries evicted due to quota or TTL trimming.
  final int evictionCount;

  /// 按 `tag` 分组统计的字节分布（无标签条目归入 `'untagged'`）。
  ///
  /// Breakdown of total bytes grouped by entry `tag` (untagged entries are grouped under `'untagged'`).
  final Map<String, int> bytesByTag;

  /// 当前已用空间占 [maxDiskCacheBytes] 的比例（钳制在 `0.0` 到 `1.0`）。
  ///
  /// Fraction of [maxDiskCacheBytes] currently used (`0.0` to `1.0`).
  double get quotaUsageRatio {
    if (maxDiskCacheBytes <= 0) return 0.0;
    final ratio = totalBytes / maxDiskCacheBytes;
    return ratio > 1.0 ? 1.0 : (ratio < 0.0 ? 0.0 : ratio);
  }

  /// 缓存命中率，范围在 `0.0` 到 `1.0` 之间。
  ///
  /// Cache hit rate between `0.0` and `1.0`.
  double get hitRate {
    final totalLookups = hitCount + missCount;
    if (totalLookups <= 0) return 0.0;
    return hitCount / totalLookups;
  }

  /// 将当前 [CacheStats] 序列化为 Map。
  ///
  /// Serializes this [CacheStats] to a map.
  ///
  /// 返回 / Returns:
  /// 包含全部统计指标的键值对映射 / Key-value map representing these statistics.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'totalEntries': totalEntries,
      'totalBytes': totalBytes,
      'expiredEntries': expiredEntries,
      'pinnedEntries': pinnedEntries,
      'maxDiskCacheBytes': maxDiskCacheBytes,
      'cacheDirectoryPath': cacheDirectoryPath,
      'hitCount': hitCount,
      'missCount': missCount,
      'evictionCount': evictionCount,
      'bytesByTag': bytesByTag,
    };
  }
}
