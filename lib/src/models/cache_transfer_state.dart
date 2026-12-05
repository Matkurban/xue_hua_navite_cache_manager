/// 实时 `CacheProgressEvent` 传输生命周期状态枚举。
///
/// Lifecycle status of a real-time `CacheProgressEvent`.
enum CacheTransferState {
  /// 下载或缓存操作已排队或正在启动。
  ///
  /// Download or cache operation is queued or starting.
  started('started'),

  /// 正在持续接收网络字节并写入临时存储。
  ///
  /// Bytes are actively being received and written to temporary storage.
  inProgress('inProgress'),

  /// 文件已在本地缓存中有效命中，或通过 HTTP 304 条件重校验刷新。
  ///
  /// File was already valid in cache or revalidated via HTTP 304.
  cacheHit('cacheHit'),

  /// 下载完成、通过可选校验和验证并已原子提交到缓存目录。
  ///
  /// Download finished, passed optional checksum verification, and was committed to cache.
  completed('completed'),

  /// 下载已暂停且保留了磁盘断点信息，后续可通过 `resumeDownload` 恢复。
  ///
  /// Download was paused while preserving disk checkpoint metadata for later resumption.
  paused('paused'),

  /// 下载已被调用方通过 `cancelDownload` 取消。
  ///
  /// Download was canceled by calling `cancelDownload`.
  canceled('canceled'),

  /// 下载、网络传输或完整性校验失败。
  ///
  /// Download or verification failed.
  failed('failed');

  /// 使用传输层字符串标识构造枚举成员。
  ///
  /// Constructs an enum value with its serialized [wireValue].
  ///
  /// 参数 / Parameters:
  /// - [wireValue]: 跨平台传输使用的字符串枚举值 / Serialized string identifier sent over the wire.
  const CacheTransferState(this.wireValue);

  /// 通过平台通道或序列化映射传输的字符串值。
  ///
  /// Serialized string value sent over the platform channel.
  final String wireValue;

  /// 根据 [wireValue] 解析对应的 [CacheTransferState]，未匹配时回退为 [CacheTransferState.inProgress]。
  ///
  /// Parses a [CacheTransferState] from its [wireValue], falling back to [CacheTransferState.inProgress].
  ///
  /// 参数 / Parameters:
  /// - [value]: 待解析的传输层字符串 / Serialized wire string to parse.
  ///
  /// 返回 / Returns:
  /// 解析得到的 [CacheTransferState] 枚举值 / The matching [CacheTransferState] enum value.
  static CacheTransferState fromWire(String? value) {
    for (final state in CacheTransferState.values) {
      if (state.wireValue == value) {
        return state;
      }
    }
    return CacheTransferState.inProgress;
  }
}
