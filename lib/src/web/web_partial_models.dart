import '../cache_models.dart';

/// 单个分片的断点状态记录（Web 内部使用）。
///
/// Internal checkpoint record for a single download chunk on Web.
final class WebChunkMeta {
  /// 构造分片断点元数据。
  ///
  /// Constructs chunk checkpoint metadata.
  ///
  /// 参数 / Parameters:
  /// - [index]: 分片序号（从 0 开始）/ Zero-based chunk index.
  /// - [start]: 起始字节偏移（含）/ Inclusive start byte offset.
  /// - [end]: 结束字节偏移（含）/ Inclusive end byte offset.
  /// - [completed]: 该分片是否已完整下载并写入临时桶 / Whether this chunk is fully persisted.
  WebChunkMeta({
    required this.index,
    required this.start,
    required this.end,
    this.completed = false,
  });

  /// 从 JSON 映射反序列化分片元数据。
  ///
  /// Deserializes chunk metadata from a JSON map.
  ///
  /// 参数 / Parameters:
  /// - [map]: 解码后的 JSON 映射 / Decoded JSON map.
  ///
  /// 返回 / Returns:
  /// 反序列化后的 [WebChunkMeta] 实例 / Deserialized [WebChunkMeta] instance.
  factory WebChunkMeta.fromMap(Map<Object?, Object?> map) {
    return WebChunkMeta(
      index: (map['index'] as num?)?.toInt() ?? 0,
      start: (map['start'] as num?)?.toInt() ?? 0,
      end: (map['end'] as num?)?.toInt() ?? 0,
      completed: (map['completed'] as bool?) ?? false,
    );
  }

  /// 分片序号（从 0 开始）/ Zero-based chunk index.
  final int index;

  /// 起始字节偏移（含）/ Inclusive start byte offset.
  final int start;

  /// 结束字节偏移（含）/ Inclusive end byte offset.
  final int end;

  /// 该分片是否已完成 / Whether this chunk has completed.
  bool completed;

  /// 该分片的预期总字节长度 / Expected byte length of this chunk.
  int get length => end >= start ? (end - start + 1) : 0;

  /// 将当前分片元数据序列化为 JSON 映射。
  ///
  /// Serializes this chunk metadata to a JSON map.
  ///
  /// 返回 / Returns:
  /// 可编码为 JSON 的键值映射 / JSON-encodable key-value map.
  Map<String, Object?> toMap() => <String, Object?>{
    'index': index,
    'start': start,
    'end': end,
    'completed': completed,
  };
}

/// Web 端持久化在 `localStorage` 中的未完成下载断点元数据。
///
/// Persistent checkpoint metadata stored in `localStorage` for incomplete Web downloads.
final class WebPartialMeta {
  /// 构造断点元数据对象。
  ///
  /// Constructs partial download metadata.
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [url]: 原始下载 URL / Source download URL.
  /// - [totalBytes]: 文件总字节数 / Total file size in bytes.
  /// - [contentType]: 响应 MIME 类型 / Response MIME content type.
  /// - [eTag]: 可选 HTTP `ETag` 响应头 / Optional HTTP `ETag` header.
  /// - [lastModified]: 可选 HTTP `Last-Modified` 响应头 / Optional HTTP `Last-Modified` header.
  /// - [cacheControl]: 可选 HTTP `Cache-Control` 响应头 / Optional HTTP `Cache-Control` header.
  /// - [updatedAtMs]: 最后更新时间戳（毫秒）/ Last update timestamp in milliseconds.
  /// - [expiresAtMs]: 过期时间戳（毫秒）/ Expiration timestamp in milliseconds.
  /// - [chunks]: 分片状态列表 / List of chunk metadata entries.
  WebPartialMeta({
    required this.key,
    required this.url,
    required this.totalBytes,
    required this.contentType,
    this.eTag,
    this.lastModified,
    this.cacheControl,
    required this.updatedAtMs,
    required this.expiresAtMs,
    required this.chunks,
  });

  /// 从 JSON 映射反序列化断点元数据。
  ///
  /// Deserializes partial download metadata from a JSON map.
  ///
  /// 参数 / Parameters:
  /// - [map]: 解码后的 JSON 映射 / Decoded JSON map.
  ///
  /// 返回 / Returns:
  /// 反序列化后的 [WebPartialMeta] 实例 / Deserialized [WebPartialMeta] instance.
  factory WebPartialMeta.fromMap(Map<Object?, Object?> map) {
    final List<Object?> rawChunks =
        (map['chunks'] as List<Object?>?) ?? const <Object?>[];
    return WebPartialMeta(
      key: (map['key'] as String?) ?? '',
      url: (map['url'] as String?) ?? '',
      totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
      contentType:
          (map['contentType'] as String?) ?? 'application/octet-stream',
      eTag: map['eTag'] as String?,
      lastModified: map['lastModified'] as String?,
      cacheControl: map['cacheControl'] as String?,
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
      expiresAtMs: (map['expiresAtMs'] as num?)?.toInt() ?? 0,
      chunks: rawChunks
          .whereType<Map<Object?, Object?>>()
          .map(WebChunkMeta.fromMap)
          .toList(),
    );
  }

  /// 缓存键 / Cache key.
  final String key;

  /// 源 URL / Source URL.
  final String url;

  /// 文件总字节数 / Total file size in bytes.
  final int totalBytes;

  /// 响应 MIME 类型 / Response MIME content type.
  final String contentType;

  /// 可选 ETag / Optional HTTP ETag.
  final String? eTag;

  /// 可选 Last-Modified / Optional HTTP Last-Modified.
  final String? lastModified;

  /// 可选 Cache-Control / Optional HTTP Cache-Control.
  final String? cacheControl;

  /// 最后更新时间戳（毫秒）/ Last update timestamp in ms.
  int updatedAtMs;

  /// 过期时间戳（毫秒）/ Expiration timestamp in ms.
  int expiresAtMs;

  /// 分片元数据列表 / List of chunk metadata entries.
  final List<WebChunkMeta> chunks;

  /// 已完成的分片数 / Number of completed chunks.
  int get completedChunks => chunks.where((c) => c.completed).length;

  /// 已落盘的累计字节数 / Total persisted bytes across completed chunks.
  int get downloadedBytes => chunks
      .where((c) => c.completed)
      .fold<int>(0, (sum, c) => sum + c.length);

  /// 转换为公开模型 [CacheIncompleteDownload]。
  ///
  /// Converts this internal checkpoint to the public [CacheIncompleteDownload] model.
  ///
  /// 返回 / Returns:
  /// 对应的 [CacheIncompleteDownload] 实例 / Corresponding [CacheIncompleteDownload].
  CacheIncompleteDownload toPublic() {
    return CacheIncompleteDownload(
      key: key,
      url: url,
      totalBytes: totalBytes,
      downloadedBytes: downloadedBytes,
      totalChunks: chunks.length,
      completedChunks: completedChunks,
      eTag: eTag,
      lastModified: lastModified,
      updatedAtMs: updatedAtMs,
      expiresAtMs: expiresAtMs,
    );
  }

  /// 将当前断点元数据序列化为 JSON 映射。
  ///
  /// Serializes this checkpoint metadata to a JSON map.
  ///
  /// 返回 / Returns:
  /// 可编码为 JSON 的键值映射 / JSON-encodable key-value map.
  Map<String, Object?> toMap() => <String, Object?>{
    'version': 1,
    'key': key,
    'url': url,
    'totalBytes': totalBytes,
    'contentType': contentType,
    'eTag': eTag,
    'lastModified': lastModified,
    'cacheControl': cacheControl,
    'updatedAtMs': updatedAtMs,
    'expiresAtMs': expiresAtMs,
    'chunks': chunks.map((c) => c.toMap()).toList(),
  };
}
