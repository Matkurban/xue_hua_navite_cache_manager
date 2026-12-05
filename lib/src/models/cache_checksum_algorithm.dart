/// 用于验证已下载或已缓存文件完整性的校验和算法。
///
/// Checksum algorithm used to verify downloaded or cached file integrity.
enum CacheChecksumAlgorithm {
  /// 不执行校验和验证。
  ///
  /// No checksum verification.
  none('none'),

  /// 128 位 MD5 十六进制摘要。
  ///
  /// 128-bit MD5 digest (hex-encoded).
  md5('md5'),

  /// 256 位 SHA-256 十六进制摘要。
  ///
  /// 256-bit SHA-256 digest (hex-encoded).
  sha256('sha256');

  const CacheChecksumAlgorithm(this.wireValue);

  /// 通过跨平台通道传输的序列化字符串值。
  ///
  /// Serialized string value sent over the platform channel.
  final String wireValue;

  /// 根据 [wireValue] 解析对应的 [CacheChecksumAlgorithm]，未知值默认返回 [none]。
  ///
  /// Parses a [CacheChecksumAlgorithm] from its [wireValue], defaulting to [none].
  ///
  /// 参数 / Parameters:
  /// - [value]: 序列化字符串值 / Serialized string value.
  static CacheChecksumAlgorithm fromWire(String? value) {
    for (final algorithm in CacheChecksumAlgorithm.values) {
      if (algorithm.wireValue == value) {
        return algorithm;
      }
    }
    return CacheChecksumAlgorithm.none;
  }
}
