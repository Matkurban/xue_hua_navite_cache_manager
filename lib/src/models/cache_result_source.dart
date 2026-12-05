/// 返回的 `CacheFetchResult` 数据来源。
///
/// Origin of a returned `CacheFetchResult`.
enum CacheResultSource {
  /// 直接命中本地缓存，未发生网络传输。
  ///
  /// Loaded directly from local cache without network transfer.
  cacheHit('cacheHit'),

  /// 条件 HTTP 请求（`If-None-Match` / `If-Modified-Since`）返回 `304 Not Modified`，
  /// 并刷新了本地条目的过期时间。
  ///
  /// Conditional HTTP request (`If-None-Match` / `If-Modified-Since`) returned `304 Not Modified`
  /// and refreshed the local entry's expiration timestamp.
  revalidated('revalidated'),

  /// 从远端服务器全新下载并写入本地缓存。
  ///
  /// Downloaded fresh content from the remote server and stored it in the cache.
  networkDownload('networkDownload'),

  /// 网络请求失败后在启用 `fallbackToCacheOnError` 时回退返回的过期本地缓存。
  ///
  /// Returned from existing local cache because a network revalidation attempt failed
  /// while `fallbackToCacheOnError` was enabled.
  staleCacheFallback('staleCacheFallback');

  const CacheResultSource(this.wireValue);

  /// 通过跨平台通道传输的序列化字符串值。
  ///
  /// Serialized string value sent over the platform channel.
  final String wireValue;

  /// 根据 [wireValue] 解析对应的 [CacheResultSource]，未知值默认返回 [networkDownload]。
  ///
  /// Parses a [CacheResultSource] from its [wireValue], defaulting to [networkDownload].
  ///
  /// 参数 / Parameters:
  /// - [value]: 序列化字符串值 / Serialized string value.
  static CacheResultSource fromWire(String? value) {
    for (final source in CacheResultSource.values) {
      if (source.wireValue == value) {
        return source;
      }
    }
    return CacheResultSource.networkDownload;
  }
}
