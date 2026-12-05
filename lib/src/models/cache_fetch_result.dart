import 'cache_entry.dart';
import 'cache_result_source.dart';

/// `downloadFile` 或 `getSingleFile` 操作的执行结果。
///
/// Result of a `downloadFile` or `getSingleFile` operation.
class CacheFetchResult {
  /// 构造一个 [CacheFetchResult] 实例。
  ///
  /// Constructs a [CacheFetchResult].
  ///
  /// 参数 / Parameters:
  /// - [entry]: 缓存条目元数据与文件位置 / Metadata and file location of the cached entry.
  /// - [source]: 结果来源（本地命中、304 重校验、网络下载或失败回退）/ Origin of the resolved file.
  /// - [httpStatusCode]: 可选 HTTP 状态码，纯本地命中时为 `null` / Optional HTTP status code, or `null` on pure cache hit.
  /// - [elapsedMs]: 本次请求总耗时（毫秒），默认 `0` / Total elapsed duration in milliseconds (default `0`).
  /// - [usedChunkedDownload]: 本次下载是否实际使用了多线程分片模式，默认 `false` / Whether multi-threaded chunked download was used (default `false`).
  /// - [resumedFromPartial]: 本次下载是否从磁盘断点续传恢复，默认 `false` / Whether download resumed from a disk checkpoint (default `false`).
  /// - [chunkCount]: 实际下载分片总数，默认 `1` / Actual total number of downloaded chunks (default `1`).
  /// - [threadsUsed]: 实际使用的最大并发线程数，默认 `1` / Maximum concurrent threads actually used (default `1`).
  const CacheFetchResult({
    required this.entry,
    required this.source,
    this.httpStatusCode,
    this.elapsedMs = 0,
    this.usedChunkedDownload = false,
    this.resumedFromPartial = false,
    this.chunkCount = 1,
    this.threadsUsed = 1,
  });

  /// 从平台通道映射反序列化 [CacheFetchResult]。
  ///
  /// Deserializes a [CacheFetchResult] from a platform channel map.
  ///
  /// 参数 / Parameters:
  /// - [map]: 序列化结果映射 / Serialized fetch result map.
  ///
  /// 返回 / Returns:
  /// 反序列化得到的 [CacheFetchResult] 实例 / The deserialized [CacheFetchResult] instance.
  factory CacheFetchResult.fromMap(Map<Object?, Object?> map) {
    final entryMap =
        (map['entry'] as Map<Object?, Object?>?) ?? const <Object?, Object?>{};
    return CacheFetchResult(
      entry: CacheEntry.fromMap(entryMap),
      source: CacheResultSource.fromWire(map['source'] as String?),
      httpStatusCode: (map['httpStatusCode'] as num?)?.toInt(),
      elapsedMs: (map['elapsedMs'] as num?)?.toInt() ?? 0,
      usedChunkedDownload: (map['usedChunkedDownload'] as bool?) ?? false,
      resumedFromPartial: (map['resumedFromPartial'] as bool?) ?? false,
      chunkCount: (map['chunkCount'] as num?)?.toInt() ?? 1,
      threadsUsed: (map['threadsUsed'] as num?)?.toInt() ?? 1,
    );
  }

  /// 已缓存条目的完整元数据与路径信息。
  ///
  /// Metadata and file location of the cached entry.
  final CacheEntry entry;

  /// 指示文件来自本地缓存、HTTP 304 重校验、全新网络下载还是失败回退。
  ///
  /// Indicates whether the file was served from cache, revalidated (304), or downloaded.
  final CacheResultSource source;

  /// 若发起过网络请求则记录对应 HTTP 状态码（如 `200`、`206`、`304`），纯缓存命中时为 `null`。
  ///
  /// HTTP status code if a network request was made (e.g. `200`, `206`, `304`), or `null` on pure cache hit.
  final int? httpStatusCode;

  /// 完成本次解析的总耗时（毫秒）。
  ///
  /// Total time taken to resolve the request in milliseconds.
  final int elapsedMs;

  /// 本次下载是否实际采用了多线程分片传输。
  ///
  /// Whether this download actually used multi-threaded chunked downloading.
  final bool usedChunkedDownload;

  /// 本次下载是否从磁盘断点续传恢复。
  ///
  /// Whether this download resumed from an existing disk checkpoint.
  final bool resumedFromPartial;

  /// 实际下载的分片总数（单流或缓存命中时为 `1`）。
  ///
  /// Actual total number of chunks downloaded (`1` for single-stream or cache hit).
  final int chunkCount;

  /// 实际参与下载的最大并发线程数。
  ///
  /// Maximum number of concurrent download threads actually used.
  final int threadsUsed;

  /// 本地文件路径（或 Web 端 Blob/Cache 虚拟 URI）的便捷访问属性。
  ///
  /// Convenience getter for the local file path (or Web Blob/Cache URI).
  ///
  /// 返回 / Returns:
  /// 缓存条目对应的文件路径字符串 / The file path string of [entry].
  String get filePath => entry.filePath;

  /// 将当前结果序列化为键值映射。
  ///
  /// Serializes this result to a map.
  ///
  /// 返回 / Returns:
  /// 包含所有结果字段的映射 / A map containing all fetch result fields.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'entry': entry.toMap(),
      'source': source.wireValue,
      'httpStatusCode': httpStatusCode,
      'elapsedMs': elapsedMs,
      'usedChunkedDownload': usedChunkedDownload,
      'resumedFromPartial': resumedFromPartial,
      'chunkCount': chunkCount,
      'threadsUsed': threadsUsed,
    };
  }
}
