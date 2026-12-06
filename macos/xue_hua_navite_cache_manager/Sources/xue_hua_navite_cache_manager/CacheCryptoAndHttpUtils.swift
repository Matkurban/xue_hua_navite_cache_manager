import CryptoKit
import Darwin
import Foundation

/// macOS 端流式加密哈希、安全文件名净化、HTTP 头解析、POSIX `pwrite` 随机写盘与分片规划工具集。
///
/// Streaming CryptoKit hashing, safe disk filename sanitization, HTTP header parsing,
/// POSIX `pwrite` positional disk I/O, and chunk planning utilities for macOS.
internal enum CacheCryptoAndHttpUtils {
  static let defaultCacheSubdirectory = "xue_hua_network_cache"

  private static let reservedWindowsNames: Set<String> = [
    "CON", "PRN", "AUX", "NUL",
    "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
    "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
  ]

  /// 将逻辑缓存键映射为安全的磁盘文件名主干（防止路径穿越、保留设备名与索引文件名冲突）。
  ///
  /// Maps a logical cache `key` to a filesystem-safe stem preventing path traversal,
  /// reserved Windows device names, and index filename collisions.
  static func safeFileStem(_ key: String) -> String {
    let isSafeFormat = !key.isEmpty &&
      key.count <= 120 &&
      key.unicodeScalars.allSatisfy { scalar in
        let v = scalar.value
        return (v >= 48 && v <= 57) || // 0-9
          (v >= 65 && v <= 90) || // A-Z
          (v >= 97 && v <= 122) || // a-z
          v == 95 || // _
          v == 45 // -
      }
    if isSafeFormat &&
      key.caseInsensitiveCompare("cache_index_v1") != .orderedSame &&
      !reservedWindowsNames.contains(key.uppercased())
    {
      return key
    }
    return "k_" + computeHash(data: Data(key.utf8), algorithm: "sha256")
  }

  /// 校验并净化缓存子目录名称，拒绝 `..`、绝对路径、盘符、分隔符与控制字符。
  ///
  /// Validates and sanitizes `raw` cache subdirectory name, falling back to default when invalid.
  static func sanitizeCacheSubdirectory(_ raw: String?) -> String {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty,
          trimmed != ".",
          !trimmed.contains("..")
    else {
      return defaultCacheSubdirectory
    }
    for scalar in trimmed.unicodeScalars {
      let v = scalar.value
      if v == 47 || v == 92 || v == 58 || v < 0x20 || v == 0x7F {
        return defaultCacheSubdirectory
      }
    }
    return trimmed
  }

  /// 计算内存数据的 MD5 或 SHA-256 小写十六进制摘要 / Computes MD5 or SHA-256 hex digest of `data`.
  static func computeHash(data: Data, algorithm: String) -> String {
    if algorithm.lowercased() == "md5" {
      let digest = Insecure.MD5.hash(data: data)
      return digest.map { String(format: "%02x", $0) }.joined()
    } else {
      let digest = SHA256.hash(data: data)
      return digest.map { String(format: "%02x", $0) }.joined()
    }
  }

  /// 以 POSIX `open`/`read` 复用 64 KB 缓冲流式计算文件 MD5 或 SHA-256 哈希，避免 OOM 与废弃 API。
  ///
  /// Computes MD5 or SHA-256 file hash via POSIX `open`/`read` with a reusable 64 KB buffer.
  static func computeFileHashStreaming(fileURL: URL, algorithm: String) -> String {
    let fd = Darwin.open(fileURL.path, O_RDONLY)
    guard fd >= 0 else { return "" }
    defer { Darwin.close(fd) }

    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    if algorithm.lowercased() == "md5" {
      var hasher = Insecure.MD5()
      while true {
        let n = buffer.withUnsafeMutableBytes { rawBuf in
          Darwin.read(fd, rawBuf.baseAddress, rawBuf.count)
        }
        if n > 0 {
          buffer.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
              hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
            }
          }
        } else if n == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          return ""
        }
      }
      return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    } else {
      var hasher = SHA256()
      while true {
        let n = buffer.withUnsafeMutableBytes { rawBuf in
          Darwin.read(fd, rawBuf.baseAddress, rawBuf.count)
        }
        if n > 0 {
          buffer.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
              hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
            }
          }
        } else if n == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          return ""
        }
      }
      return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
  }

  /// 推断缓存文件扩展名（显式扩展名严格校验 `[a-z0-9]{1,16}`）。
  ///
  /// Infers the cached file extension from a validated explicit override (`[a-z0-9]{1,16}`),
  /// URL path, or MIME type.
  static func inferExtension(url: String, mimeType: String?, explicitExtension: String?) -> String {
    if let raw = explicitExtension?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "."))
      .lowercased(),
      !raw.isEmpty,
      raw.count <= 16,
      raw.unicodeScalars.allSatisfy({ s in
        let v = s.value
        return (v >= 97 && v <= 122) || (v >= 48 && v <= 57)
      })
    {
      return raw
    }
    if let parsed = URL(string: url) {
      let pathExt = parsed.pathExtension.lowercased()
      if !pathExt.isEmpty &&
        pathExt.count <= 8 &&
        pathExt.unicodeScalars.allSatisfy({ s in
          let v = s.value
          return (v >= 97 && v <= 122) || (v >= 48 && v <= 57)
        })
      {
        return pathExt
      }
    }
    let cleanMime = mimeType?
      .components(separatedBy: ";")
      .first?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    switch cleanMime {
    case "image/png": return "png"
    case "image/jpeg", "image/jpg": return "jpg"
    case "image/webp": return "webp"
    case "image/gif": return "gif"
    case "image/svg+xml": return "svg"
    case "application/pdf": return "pdf"
    case "application/json": return "json"
    case "audio/mpeg", "audio/mp3": return "mp3"
    case "video/mp4": return "mp4"
    case "text/plain": return "txt"
    default: return "bin"
    }
  }

  /// 解析 `Cache-Control` 中的 `max-age` 秒数（忽略 `s-maxage`，大小写不敏感）。
  ///
  /// Parses `max-age` seconds from `Cache-Control` (case-insensitive, ignoring `s-maxage`).
  static func parseMaxAgeSeconds(_ cacheControl: String?) -> Int64? {
    guard let cc = cacheControl else { return nil }
    let pattern = "(?:^|[,\\s])max-age\\s*=\\s*(\\d+)"
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
      return nil
    }
    let nsString = cc as NSString
    if let match = regex.firstMatch(
      in: cc,
      options: [],
      range: NSRange(location: 0, length: nsString.length)
    ), match.numberOfRanges > 1 {
      return Int64(nsString.substring(with: match.range(at: 1)))
    }
    return nil
  }

  /// 解析 HTTP `Content-Range: bytes start-end/total` 并校验 `0 <= start <= end < total`。
  ///
  /// Parses HTTP `Content-Range` and validates `0 <= start <= end < total`.
  static func parseContentRange(_ header: String?) -> (start: Int64, end: Int64, total: Int64)? {
    guard let header, !header.isEmpty else { return nil }
    let pattern = "bytes\\s+(\\d+)-(\\d+)/(\\d+|\\*)"
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
      return nil
    }
    let ns = header.trimmingCharacters(in: .whitespaces) as NSString
    guard let m = regex.firstMatch(
      in: ns as String,
      options: [],
      range: NSRange(location: 0, length: ns.length)
    ), m.numberOfRanges == 4 else { return nil }
    let totalRaw = ns.substring(with: m.range(at: 3))
    if totalRaw == "*" { return nil }
    guard let start = Int64(ns.substring(with: m.range(at: 1))),
          let end = Int64(ns.substring(with: m.range(at: 2))),
          let total = Int64(totalRaw),
          total > 0, start >= 0, end >= start, end < total else { return nil }
    return (start, end, total)
  }

  /// 判断是否为 0 字节资源（`bytes */0`）/ Returns whether `header` denotes a 0-byte resource.
  static func isZeroLengthContentRange(_ header: String?) -> Bool {
    guard let header else { return false }
    return header.range(of: "bytes\\s+\\*/0\\b", options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// 判断是否为强 `ETag` / Returns whether `eTag` is a strong validator.
  static func isStrongETag(_ eTag: String?) -> Bool {
    guard let eTag else { return false }
    let trimmed = eTag.trimmingCharacters(in: .whitespaces)
    return !trimmed.isEmpty && !trimmed.hasPrefix("W/") && !trimmed.hasPrefix("w/")
  }

  /// 判断 HTTP 状态码是否可重试 / Returns whether HTTP `status` is transiently recoverable.
  static func isRecoverableHttpStatus(_ status: Int) -> Bool {
    return status == 408 || status == 429 || status == 500 ||
      status == 502 || status == 503 || status == 504
  }

  /// 使用 POSIX `pwrite` 将整段字节流原子写入指定文件偏移（仅 `n < 0 && errno == EINTR` 重试，`n == 0` 立即失败）。
  ///
  /// Writes all bytes of `data` at `offset` using POSIX `pwrite`, retrying only on `n < 0 && errno == EINTR`.
  static func pwriteAll(fd: Int32, data: Data, offset: Int64) -> Bool {
    return data.withUnsafeBytes { rawBuf in
      guard let basePtr = rawBuf.baseAddress else { return true }
      var writtenTotal = 0
      let total = data.count
      while writtenTotal < total {
        let ptr = basePtr.advanced(by: writtenTotal)
        let n = Darwin.pwrite(fd, ptr, total - writtenTotal, off_t(offset + Int64(writtenTotal)))
        if n < 0 {
          if errno == EINTR { continue }
          return false
        }
        if n == 0 {
          return false
        }
        writtenTotal += n
      }
      return true
    }
  }

  /// 基于首片结束偏移与文件总大小规划全部分片区间 / Plans all chunk ranges including Chunk 0.
  static func planChunks(
    firstEnd: Int64,
    totalBytes: Int64,
    threads: Int,
    targetChunkSize: Int64
  ) -> [ChunkMeta] {
    var chunks = [ChunkMeta(index: 0, start: 0, end: firstEnd, downloaded: 0)]
    let remStart = firstEnd + 1
    let remBytes = totalBytes - remStart
    if remBytes <= 0 { return chunks }

    var effectiveChunkSize = max(64 * 1024, targetChunkSize)
    let remainingWorkers = max(1, threads - 1)
    let chunksAtConfig = (remBytes + effectiveChunkSize - 1) / effectiveChunkSize
    if chunksAtConfig < Int64(remainingWorkers) {
      effectiveChunkSize = max(
        64 * 1024,
        (remBytes + Int64(remainingWorkers) - 1) / Int64(remainingWorkers)
      )
    }

    var cursor = remStart
    var idx = 1
    while cursor < totalBytes {
      let end = min(totalBytes - 1, cursor + effectiveChunkSize - 1)
      chunks.append(ChunkMeta(index: idx, start: cursor, end: end, downloaded: 0))
      cursor = end + 1
      idx += 1
    }
    return chunks
  }
}
