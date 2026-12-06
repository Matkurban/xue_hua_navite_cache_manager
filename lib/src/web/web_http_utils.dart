import 'dart:math' as math;

import 'web_download_control.dart';
import 'web_partial_models.dart';

/// Web 端 HTTP 范围头解析、分片规划与可中断退避休眠工具集。
///
/// HTTP `Content-Range` parsing, chunk planning, and interruptible backoff
/// helpers for the Web cache backend.
final class WebHttpUtils {
  const WebHttpUtils._();

  /// 解析 HTTP `Content-Range: bytes <start>-<end>/<total>` 响应头。
  ///
  /// Parses an HTTP `Content-Range: bytes <start>-<end>/<total>` response header.
  ///
  /// 参数 / Parameters:
  /// - [header]: 原始 `Content-Range` 响应头 / Raw `Content-Range` header value.
  ///
  /// 返回 / Returns:
  /// 解析成功返回 `(start, end, total)` 记录，否则返回 `null` /
  /// Parsed `(start, end, total)` record, or `null` if invalid or unknown length.
  static ({int start, int end, int total})? parseContentRange(String? header) {
    if (header == null || header.isEmpty) return null;
    final RegExpMatch? match = RegExp(
      r'bytes\s+(\d+)-(\d+)/(\d+|\*)',
      caseSensitive: false,
    ).firstMatch(header.trim());
    if (match == null) return null;
    final int? start = int.tryParse(match.group(1)!);
    final int? end = int.tryParse(match.group(2)!);
    final String totalRaw = match.group(3)!;
    if (start == null || end == null || totalRaw == '*') return null;
    final int? total = int.tryParse(totalRaw);
    if (total == null || total <= 0 || end < start) return null;
    return (start: start, end: end, total: total);
  }

  /// 判断 `Content-Range` 是否表示 0 字节空文件（`bytes */0`）。
  ///
  /// Returns `true` if [header] indicates a zero-byte empty resource (`bytes */0`).
  ///
  /// 参数 / Parameters:
  /// - [header]: 原始 `Content-Range` 响应头 / Raw `Content-Range` header value.
  ///
  /// 返回 / Returns:
  /// 是否为空文件范围头 / Whether the header denotes an empty resource.
  static bool isZeroLengthRangeHeader(String? header) {
    if (header == null) return false;
    return RegExp(
      r'bytes\s+\*/0\b',
      caseSensitive: false,
    ).hasMatch(header.trim());
  }

  /// 判断 [eTag] 是否为非弱校验器（强 `ETag`）。
  ///
  /// Returns `true` if [eTag] is a non-empty strong validator (not prefixed with `W/`).
  ///
  /// 参数 / Parameters:
  /// - [eTag]: HTTP `ETag` 响应头 / HTTP `ETag` header value.
  ///
  /// 返回 / Returns:
  /// 是否为强 `ETag` / Whether [eTag] is a strong ETag.
  static bool isStrongETag(String? eTag) {
    if (eTag == null) return false;
    final String trimmed = eTag.trim();
    return trimmed.isNotEmpty &&
        !trimmed.startsWith('W/') &&
        !trimmed.startsWith('w/');
  }

  /// 判断 HTTP 状态码是否属于可重试的临时性错误（408/429/5xx）。
  ///
  /// Returns `true` if [status] is a recoverable transient HTTP status (408, 429, or 5xx).
  ///
  /// 参数 / Parameters:
  /// - [status]: HTTP 状态码 / HTTP status code.
  ///
  /// 返回 / Returns:
  /// 是否应允许指数退避重试 / Whether retry with backoff is permitted.
  static bool isRecoverableHttpStatus(int status) {
    return status == 408 ||
        status == 429 ||
        status == 500 ||
        status == 502 ||
        status == 503 ||
        status == 504;
  }

  /// 规划分片区间：首片覆盖 `[0, firstEnd]`，剩余字节按目标分片大小或线程数均分（下限 64 KB）。
  ///
  /// Plans byte chunks where chunk 0 covers `[0, firstEnd]` and remaining bytes
  /// are split by [chunkSizeBytes] or evenly across remaining workers (64 KB floor).
  ///
  /// 参数 / Parameters:
  /// - [firstEnd]: 首片结束字节偏移（含）/ Inclusive end offset of chunk 0.
  /// - [totalBytes]: 文件总字节数 / Total file size in bytes.
  /// - [threads]: 目标并发线程数 / Target concurrent worker count.
  /// - [chunkSizeBytes]: 单个分片的目标字节大小 / Target chunk size in bytes.
  ///
  /// 返回 / Returns:
  /// 有序的分片元数据列表 / Ordered list of [WebChunkMeta] descriptors.
  static List<WebChunkMeta> planChunks({
    required int firstEnd,
    required int totalBytes,
    required int threads,
    required int chunkSizeBytes,
  }) {
    final List<WebChunkMeta> chunks = <WebChunkMeta>[
      WebChunkMeta(index: 0, start: 0, end: firstEnd, completed: true),
    ];
    final int remainingStart = firstEnd + 1;
    final int remainingBytes = totalBytes - remainingStart;
    if (remainingBytes <= 0) {
      return chunks;
    }

    int effectiveChunkSize = math.max(64 * 1024, chunkSizeBytes);
    final int targetRemainingWorkers = math.max(1, threads - 1);
    final int chunksAtConfiguredSize =
        (remainingBytes + effectiveChunkSize - 1) ~/ effectiveChunkSize;
    if (chunksAtConfiguredSize < targetRemainingWorkers) {
      effectiveChunkSize = math.max(
        64 * 1024,
        (remainingBytes + targetRemainingWorkers - 1) ~/ targetRemainingWorkers,
      );
    }

    int cursor = remainingStart;
    int idx = 1;
    while (cursor < totalBytes) {
      final int end = math.min(totalBytes - 1, cursor + effectiveChunkSize - 1);
      chunks.add(WebChunkMeta(index: idx, start: cursor, end: end));
      cursor = end + 1;
      idx++;
    }
    return chunks;
  }

  /// 可被暂停/取消/致命错误立即打断的延迟等待。
  ///
  /// Sleeps for up to [delayMs] milliseconds in 50 ms slices, returning early
  /// if [control] is paused, canceled, or failed.
  ///
  /// 参数 / Parameters:
  /// - [delayMs]: 等待毫秒数 / Target delay in milliseconds.
  /// - [control]: 当前下载控制句柄 / Active download control handle.
  static Future<void> sleepInterruptible(
    int delayMs,
    WebDownloadControl control,
  ) async {
    if (delayMs <= 0) return;
    const int stepMs = 50;
    int remaining = delayMs;
    while (remaining > 0 && !control.isAborted) {
      final int slice = math.min(stepMs, remaining);
      await Future<void>.delayed(Duration(milliseconds: slice));
      remaining -= slice;
    }
  }
}
