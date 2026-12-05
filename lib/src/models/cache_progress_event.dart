import 'cache_transfer_state.dart';

/// 通过 `progressStream` 广播的实时下载进度与缓存生命周期事件。
///
/// Real-time download progress and cache lifecycle event emitted on `progressStream`.
class CacheProgressEvent {
  /// 构造一个 [CacheProgressEvent] 事件对象。
  ///
  /// Constructs a [CacheProgressEvent].
  ///
  /// 参数 / Parameters:
  /// - [key]: 解析后的缓存键 / Resolved cache key.
  /// - [url]: 正在拉取的远程 URL / Source URL being fetched.
  /// - [state]: 当前传输状态 / Current transfer state.
  /// - [bytesReceived]: 已接收累计字节数 / Cumulative bytes received so far.
  /// - [totalBytes]: 预期总字节数，未知时为 `-1` / Expected total bytes, or `-1` if unknown.
  /// - [filePath]: 可选本地缓存文件路径 / Optional resolved local cache file path.
  /// - [errorMessage]: 可选错误描述信息 / Optional error description.
  /// - [speedBytesPerSecond]: 实时平滑下载速率（字节/秒），默认 `0` / Smoothed download speed in bytes/sec (default `0`).
  /// - [activeThreads]: 当前活跃的分片下载线程/连接数，默认 `0` / Number of active chunk download threads/connections (default `0`).
  /// - [completedChunks]: 已完成的分片数量，默认 `0` / Number of completed chunks (default `0`).
  /// - [totalChunks]: 总分片数量（单流为 `1`，未知为 `0`），默认 `0` / Total chunk count (`1` for single-stream, `0` when unknown; default `0`).
  /// - [isChunked]: 当前是否处于多线程分片模式，默认 `false` / Whether currently transferring in multi-threaded chunked mode (default `false`).
  /// - [isResumed]: 当前传输是否从历史磁盘断点恢复，默认 `false` / Whether this transfer resumed from a saved disk checkpoint (default `false`).
  const CacheProgressEvent({
    required this.key,
    required this.url,
    required this.state,
    required this.bytesReceived,
    required this.totalBytes,
    this.filePath,
    this.errorMessage,
    this.speedBytesPerSecond = 0,
    this.activeThreads = 0,
    this.completedChunks = 0,
    this.totalChunks = 0,
    this.isChunked = false,
    this.isResumed = false,
  });

  /// 从事件通道负载映射反序列化 [CacheProgressEvent]。
  ///
  /// Deserializes a [CacheProgressEvent] from an event channel payload.
  ///
  /// 参数 / Parameters:
  /// - [map]: 序列化事件映射 / Serialized event payload map.
  ///
  /// 返回 / Returns:
  /// 反序列化得到的 [CacheProgressEvent] 实例 / The deserialized [CacheProgressEvent] instance.
  factory CacheProgressEvent.fromMap(Map<Object?, Object?> map) {
    return CacheProgressEvent(
      key: (map['key'] as String?) ?? '',
      url: (map['url'] as String?) ?? '',
      state: CacheTransferState.fromWire(map['state'] as String?),
      bytesReceived: (map['bytesReceived'] as num?)?.toInt() ?? 0,
      totalBytes: (map['totalBytes'] as num?)?.toInt() ?? -1,
      filePath: map['filePath'] as String?,
      errorMessage: map['errorMessage'] as String?,
      speedBytesPerSecond: (map['speedBytesPerSecond'] as num?)?.toInt() ?? 0,
      activeThreads: (map['activeThreads'] as num?)?.toInt() ?? 0,
      completedChunks: (map['completedChunks'] as num?)?.toInt() ?? 0,
      totalChunks: (map['totalChunks'] as num?)?.toInt() ?? 0,
      isChunked: (map['isChunked'] as bool?) ?? false,
      isResumed: (map['isResumed'] as bool?) ?? false,
    );
  }

  /// 当前下载任务对应的缓存键。
  ///
  /// Resolved cache key for this download.
  final String key;

  /// 正在拉取的远程源 URL。
  ///
  /// Source URL being fetched.
  final String url;

  /// 当前传输生命周期状态。
  ///
  /// Current transfer state.
  final CacheTransferState state;

  /// 截至目前已接收的累计字节数。
  ///
  /// Number of bytes received so far.
  final int bytesReceived;

  /// 从 `Content-Length` 或 `Content-Range` 解析的预期总字节数；未知时为 `-1`。
  ///
  /// Expected total bytes from `Content-Length` or `Content-Range`, or `-1` if unknown.
  final int totalBytes;

  /// 当 [state] 进入 [CacheTransferState.completed] 或 [CacheTransferState.cacheHit] 时的缓存文件路径。
  ///
  /// Resolved file path once [state] reaches [CacheTransferState.completed] or [CacheTransferState.cacheHit].
  final String? filePath;

  /// 当 [state] 为 [CacheTransferState.failed] 时的错误描述信息。
  ///
  /// Error description if [state] is [CacheTransferState.failed].
  final String? errorMessage;

  /// 实时下载速率（字节/秒，由滑动窗口与 EWMA 平滑计算）。
  ///
  /// Real-time download speed in bytes per second (smoothed over a sliding window).
  final int speedBytesPerSecond;

  /// 当前活跃的分片下载线程或并发连接数。
  ///
  /// Number of currently active chunk download threads or connections.
  final int activeThreads;

  /// 已下载完成的分片数量。
  ///
  /// Number of chunks completed so far.
  final int completedChunks;

  /// 总分片数量（单流下载时为 `1`，尚未确定时为 `0`）。
  ///
  /// Total number of chunks (`1` for single-stream downloads, `0` when undetermined).
  final int totalChunks;

  /// 当前是否正处于多线程分片传输模式。
  ///
  /// Whether this transfer is currently running in multi-threaded chunked mode.
  final bool isChunked;

  /// 当前传输是否从历史磁盘断点恢复续传。
  ///
  /// Whether this transfer resumed from a previously saved disk checkpoint.
  final bool isResumed;

  /// 归一化进度比例（`0.0` 到 `1.0`）；若 [totalBytes] 未知则返回 `null`。
  ///
  /// Normalized progress value between `0.0` and `1.0`, or `null` if [totalBytes] is unknown.
  ///
  /// 返回 / Returns:
  /// 归一化进度值或 `null` / Normalized progress ratio or `null`.
  double? get progress {
    if (state == CacheTransferState.completed ||
        state == CacheTransferState.cacheHit) {
      return 1.0;
    }
    if (totalBytes <= 0) {
      return null;
    }
    final ratio = bytesReceived / totalBytes;
    if (ratio < 0.0) return 0.0;
    if (ratio > 1.0) return 1.0;
    return ratio;
  }

  /// 将当前进度事件序列化为键值映射。
  ///
  /// Serializes this event to a map.
  ///
  /// 返回 / Returns:
  /// 包含事件全部字段的映射 / A map containing all progress event fields.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'key': key,
      'url': url,
      'state': state.wireValue,
      'bytesReceived': bytesReceived,
      'totalBytes': totalBytes,
      'filePath': filePath,
      'errorMessage': errorMessage,
      'speedBytesPerSecond': speedBytesPerSecond,
      'activeThreads': activeThreads,
      'completedChunks': completedChunks,
      'totalChunks': totalChunks,
      'isChunked': isChunked,
      'isResumed': isResumed,
    };
  }
}
