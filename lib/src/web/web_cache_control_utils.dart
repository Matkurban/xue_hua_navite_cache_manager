/// HTTP `Cache-Control: max-age` 解析与缓存 TTL 计算工具（纯 Dart 实现，可在 VM 单元测试中直接验证）。
///
/// Pure-Dart HTTP `Cache-Control: max-age` parsing and TTL resolution helpers
/// shared by Web 304 revalidation and full-response commits.
final class WebCacheControlUtils {
  const WebCacheControlUtils._();

  static final RegExp _maxAgePattern = RegExp(
    r'(?:^|[,\s])max-age\s*=\s*(\d+)',
    caseSensitive: false,
  );

  /// 从 HTTP `Cache-Control` 响应头中解析 `max-age`（秒）。
  ///
  /// Parses the non-negative `max-age` directive in seconds from [cacheControl],
  /// or returns `null` if absent or invalid.
  static int? parseMaxAgeSeconds(String? cacheControl) {
    if (cacheControl == null || cacheControl.isEmpty) {
      return null;
    }
    final RegExpMatch? match = _maxAgePattern.firstMatch(cacheControl);
    if (match == null) {
      return null;
    }
    final int? parsed = int.tryParse(match.group(1)!);
    if (parsed == null || parsed < 0) {
      return null;
    }
    return parsed;
  }

  /// 计算最终生效的 TTL（秒）。
  ///
  /// Resolves the effective TTL in seconds:
  /// 1. Explicit [requestTtlSeconds] always wins.
  /// 2. Otherwise, when [respectHttpCacheHeaders] is `true`, uses `max-age` from [cacheControl].
  /// 3. Falls back to [defaultTtlSeconds].
  static int resolveTtlSeconds({
    required int? requestTtlSeconds,
    required int defaultTtlSeconds,
    required bool respectHttpCacheHeaders,
    required String? cacheControl,
  }) {
    if (requestTtlSeconds != null) {
      return requestTtlSeconds;
    }
    if (respectHttpCacheHeaders) {
      final int? maxAge = parseMaxAgeSeconds(cacheControl);
      if (maxAge != null) {
        return maxAge;
      }
    }
    return defaultTtlSeconds;
  }
}
