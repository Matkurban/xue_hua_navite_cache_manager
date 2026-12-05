/// 磁盘或浏览器临时桶中保留的未完成下载断点记录。
///
/// Represents an incomplete download checkpoint preserved on disk or in Web temporary storage.
class CacheIncompleteDownload {
  /// 构造一条 [CacheIncompleteDownload] 断点记录。
  ///
  /// Constructs a [CacheIncompleteDownload] checkpoint record.
  ///
  /// 参数 / Parameters:
  /// - [key]: 解析后的缓存键 / Resolved cache key.
  /// - [url]: 原始远程下载 URL / Original remote download URL.
  /// - [totalBytes]: 服务端声明的文件总字节数 / Total expected file size in bytes.
  /// - [downloadedBytes]: 已落盘保存的累计字节数 / Cumulative bytes already persisted on disk.
  /// - [totalChunks]: 文件切分后的总分片数量 / Total number of chunks for this download.
  /// - [completedChunks]: 已下载完成的分片数量 / Number of chunks fully downloaded.
  /// - [eTag]: 可选服务端 ETag 验证器 / Optional HTTP `ETag` validator.
  /// - [lastModified]: 可选服务端 Last-Modified 验证器 / Optional HTTP `Last-Modified` validator.
  /// - [updatedAtMs]: 断点最后更新的 Unix 毫秒时间戳 / Last checkpoint update timestamp in milliseconds since Unix epoch.
  /// - [expiresAtMs]: 断点过期的 Unix 毫秒时间戳 / Checkpoint expiration timestamp in milliseconds since Unix epoch.
  const CacheIncompleteDownload({
    required this.key,
    required this.url,
    required this.totalBytes,
    required this.downloadedBytes,
    required this.totalChunks,
    required this.completedChunks,
    this.eTag,
    this.lastModified,
    required this.updatedAtMs,
    required this.expiresAtMs,
  });

  /// 从序列化映射反序列化 [CacheIncompleteDownload] 对象。
  ///
  /// Deserializes a [CacheIncompleteDownload] from a serialized map.
  ///
  /// 参数 / Parameters:
  /// - [map]: 包含断点字段的键值映射 / Map containing serialized checkpoint fields.
  ///
  /// 返回 / Returns:
  /// 反序列化得到的 [CacheIncompleteDownload] 实例 / The deserialized [CacheIncompleteDownload] instance.
  factory CacheIncompleteDownload.fromMap(Map<Object?, Object?> map) {
    return CacheIncompleteDownload(
      key: (map['key'] as String?) ?? '',
      url: (map['url'] as String?) ?? '',
      totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
      downloadedBytes: (map['downloadedBytes'] as num?)?.toInt() ?? 0,
      totalChunks: (map['totalChunks'] as num?)?.toInt() ?? 0,
      completedChunks: (map['completedChunks'] as num?)?.toInt() ?? 0,
      eTag: map['eTag'] as String?,
      lastModified: map['lastModified'] as String?,
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
      expiresAtMs: (map['expiresAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  /// 唯一标识该未完成下载任务的缓存键。
  ///
  /// Unique cache key identifying this incomplete download.
  final String key;

  /// 原始远程文件 URL。
  ///
  /// Original remote file URL.
  final String url;

  /// 目标文件总字节数。
  ///
  /// Expected total size of the file in bytes.
  final int totalBytes;

  /// 已落盘保存的字节数。
  ///
  /// Number of bytes already persisted on disk.
  final int downloadedBytes;

  /// 分片总数。
  ///
  /// Total number of chunks.
  final int totalChunks;

  /// 已完成的分片数。
  ///
  /// Number of completed chunks.
  final int completedChunks;

  /// 可选 HTTP `ETag` 校验头，用于续传时通过 `If-Range` 校验一致性。
  ///
  /// Optional HTTP `ETag` header used for `If-Range` consistency checks on resume.
  final String? eTag;

  /// 可选 HTTP `Last-Modified` 校验头，用于续传时通过 `If-Range` 校验一致性。
  ///
  /// Optional HTTP `Last-Modified` header used for `If-Range` consistency checks on resume.
  final String? lastModified;

  /// 断点最近一次更新的 Unix 毫秒时间戳。
  ///
  /// Last update timestamp in milliseconds since Unix epoch.
  final int updatedAtMs;

  /// 断点自动过期的 Unix 毫秒时间戳。
  ///
  /// Expiration timestamp in milliseconds since Unix epoch.
  final int expiresAtMs;

  /// 归一化下载进度（钳制在 `0.0` 到 `1.0` 之间）；当 [totalBytes] 非正数时返回 `0.0`。
  ///
  /// Normalized download progress clamped to `0.0..1.0`; returns `0.0` if [totalBytes] is non-positive.
  ///
  /// 返回 / Returns:
  /// 当前断点的完成比例（`0.0` 至 `1.0`）/ Completion ratio between `0.0` and `1.0`.
  double get progress {
    if (totalBytes <= 0) {
      return 0.0;
    }
    final double ratio = downloadedBytes / totalBytes;
    if (ratio < 0.0) return 0.0;
    if (ratio > 1.0) return 1.0;
    return ratio;
  }

  /// 断点最后更新时间的本地 [DateTime] 表示。
  ///
  /// Last update timestamp converted to local [DateTime].
  ///
  /// 返回 / Returns:
  /// 对应的本地时间对象 / The corresponding local [DateTime].
  DateTime get updatedAt =>
      DateTime.fromMillisecondsSinceEpoch(updatedAtMs, isUtc: true).toLocal();

  /// 断点过期时间的本地 [DateTime] 表示。
  ///
  /// Expiration timestamp converted to local [DateTime].
  ///
  /// 返回 / Returns:
  /// 对应的本地过期时间对象 / The corresponding local expiration [DateTime].
  DateTime get expiresAt =>
      DateTime.fromMillisecondsSinceEpoch(expiresAtMs, isUtc: true).toLocal();

  /// 当前时间是否已经超过 [expiresAtMs]。
  ///
  /// Whether the current time is past [expiresAtMs].
  ///
  /// 返回 / Returns:
  /// 若断点已过期则返回 `true`，否则返回 `false` / `true` if the checkpoint has expired; otherwise `false`.
  bool get isExpired =>
      expiresAtMs > 0 && DateTime.now().millisecondsSinceEpoch > expiresAtMs;

  /// 将当前断点记录序列化为键值映射。
  ///
  /// Serializes this checkpoint record to a map.
  ///
  /// 返回 / Returns:
  /// 包含所有断点字段的映射 / A map containing all checkpoint fields.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'key': key,
      'url': url,
      'totalBytes': totalBytes,
      'downloadedBytes': downloadedBytes,
      'totalChunks': totalChunks,
      'completedChunks': completedChunks,
      'eTag': eTag,
      'lastModified': lastModified,
      'updatedAtMs': updatedAtMs,
      'expiresAtMs': expiresAtMs,
    };
  }
}
