import 'cache_checksum_algorithm.dart';

/// 已缓存文件的元数据与本地存储信息。
///
/// Metadata and local storage information for a cached file entry.
class CacheEntry {
  /// 创建一个 [CacheEntry] 实例。
  ///
  /// Constructs a [CacheEntry] instance.
  const CacheEntry({
    required this.key,
    required this.url,
    required this.filePath,
    required this.sizeBytes,
    required this.createdAtMs,
    required this.lastAccessedAtMs,
    required this.expiresAtMs,
    required this.hitCount,
    this.tag,
    this.mimeType,
    this.eTag,
    this.lastModified,
    this.checksum,
    this.checksumAlgorithm = CacheChecksumAlgorithm.none,
    this.pinned = false,
  });

  /// 从序列化 Map 反序列化构造 [CacheEntry]。
  ///
  /// Deserializes a [CacheEntry] from a serialized map.
  ///
  /// 参数 / Parameters:
  /// - [map]: 序列化后的键值对映射 / Serialized key-value map.
  factory CacheEntry.fromMap(Map<Object?, Object?> map) {
    return CacheEntry(
      key: (map['key'] as String?) ?? '',
      url: (map['url'] as String?) ?? '',
      filePath: (map['filePath'] as String?) ?? '',
      sizeBytes: (map['sizeBytes'] as num?)?.toInt() ?? 0,
      createdAtMs: (map['createdAtMs'] as num?)?.toInt() ?? 0,
      lastAccessedAtMs: (map['lastAccessedAtMs'] as num?)?.toInt() ?? 0,
      expiresAtMs: (map['expiresAtMs'] as num?)?.toInt() ?? 0,
      hitCount: (map['hitCount'] as num?)?.toInt() ?? 0,
      tag: map['tag'] as String?,
      mimeType: map['mimeType'] as String?,
      eTag: map['eTag'] as String?,
      lastModified: map['lastModified'] as String?,
      checksum: map['checksum'] as String?,
      checksumAlgorithm: CacheChecksumAlgorithm.fromWire(
        map['checksumAlgorithm'] as String?,
      ),
      pinned: (map['pinned'] as bool?) ?? false,
    );
  }

  /// 唯一标识该缓存条目的缓存键。
  ///
  /// Unique cache key identifying this entry.
  final String key;

  /// 原始来源 URL（手动写入的条目通常为 `'local://<key>'`）。
  ///
  /// Original source URL (or `'local://<key>'` for manually inserted entries).
  final String url;

  /// 原生平台上的绝对本地文件路径，或 Web 平台上的虚拟/Blob URL。
  ///
  /// Absolute local filesystem path on native platforms, or a virtual/Blob URL on Web.
  final String filePath;

  /// 文件字节大小。
  ///
  /// File size in bytes.
  final int sizeBytes;

  /// 创建时间戳（自 Unix 纪元以来的毫秒数）。
  ///
  /// Creation timestamp in milliseconds since Unix epoch.
  final int createdAtMs;

  /// 最近一次访问时间戳（自 Unix 纪元以来的毫秒数）。
  ///
  /// Last access timestamp in milliseconds since Unix epoch.
  final int lastAccessedAtMs;

  /// 过期时间戳（自 Unix 纪元以来的毫秒数）。
  ///
  /// Expiration timestamp in milliseconds since Unix epoch.
  final int expiresAtMs;

  /// 累计缓存命中次数。
  ///
  /// Number of times this entry has been accessed from cache.
  final int hitCount;

  /// 可选逻辑分组标签。
  ///
  /// Optional logical category tag.
  final String? tag;

  /// 探测或 HTTP 返回的 MIME 类型（如 `'image/png'`、`'application/pdf'`）。
  ///
  /// Detected or HTTP-provided MIME type (e.g. `'image/png'`, `'application/pdf'`).
  final String? mimeType;

  /// 用于 HTTP `If-None-Match` 条件重校验的 `ETag` 响应头。
  ///
  /// HTTP `ETag` header stored for conditional `If-None-Match` revalidation.
  final String? eTag;

  /// 用于 HTTP `If-Modified-Since` 条件重校验的 `Last-Modified` 响应头。
  ///
  /// HTTP `Last-Modified` header stored for conditional `If-Modified-Since` revalidation.
  final String? lastModified;

  /// 已计算的文件十六进制校验摘要（若启用校验或已计算）。
  ///
  /// Computed hex checksum of the stored file, if requested or calculated.
  final String? checksum;

  /// 用于计算 [checksum] 的校验和算法。
  ///
  /// Checksum algorithm used to compute [checksum].
  final CacheChecksumAlgorithm checksumAlgorithm;

  /// 是否已置顶保护以豁免自动配额淘汰。
  ///
  /// Whether this entry is protected from automatic quota eviction.
  final bool pinned;

  /// 以本地时区 [DateTime] 表示的创建时间。
  ///
  /// Creation timestamp as a local [DateTime].
  DateTime get createdAt =>
      DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true).toLocal();

  /// 以本地时区 [DateTime] 表示的最近访问时间。
  ///
  /// Last access timestamp as a local [DateTime].
  DateTime get lastAccessedAt => DateTime.fromMillisecondsSinceEpoch(
    lastAccessedAtMs,
    isUtc: true,
  ).toLocal();

  /// 以本地时区 [DateTime] 表示的过期时间。
  ///
  /// Expiration timestamp as a local [DateTime].
  DateTime get expiresAt =>
      DateTime.fromMillisecondsSinceEpoch(expiresAtMs, isUtc: true).toLocal();

  /// 当前时间是否已超过 [expiresAtMs]。
  ///
  /// Returns `true` if the current time is past [expiresAtMs].
  bool get isExpired =>
      expiresAtMs > 0 && DateTime.now().millisecondsSinceEpoch > expiresAtMs;

  /// 将当前 [CacheEntry] 序列化为 Map。
  ///
  /// Serializes this [CacheEntry] to a map.
  ///
  /// 返回 / Returns:
  /// 包含全部字段的键值对映射 / Key-value map representing this entry.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'key': key,
      'url': url,
      'filePath': filePath,
      'sizeBytes': sizeBytes,
      'createdAtMs': createdAtMs,
      'lastAccessedAtMs': lastAccessedAtMs,
      'expiresAtMs': expiresAtMs,
      'hitCount': hitCount,
      'tag': tag,
      'mimeType': mimeType,
      'eTag': eTag,
      'lastModified': lastModified,
      'checksum': checksum,
      'checksumAlgorithm': checksumAlgorithm.wireValue,
      'pinned': pinned,
    };
  }
}
