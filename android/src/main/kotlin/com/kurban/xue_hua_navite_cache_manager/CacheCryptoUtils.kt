package com.kurban.xue_hua_navite_cache_manager

import java.io.File
import java.io.FileInputStream
import java.net.URI
import java.security.MessageDigest
import java.util.regex.Pattern

/**
 * Android 端哈希计算、HTTP 响应头解析、文件扩展名推断与 Pigeon 枚举转换工具集。
 *
 * Hashing, HTTP header parsing, file extension inference, and Pigeon enum mapping utilities for Android.
 */
internal object CacheCryptoUtils {
    private val CONTENT_RANGE_PATTERN =
        Pattern.compile("bytes\\s+(\\d+)-(\\d+)/(\\d+|\\*)", Pattern.CASE_INSENSITIVE)
    private val ZERO_RANGE_PATTERN =
        Pattern.compile("bytes\\s+\\*/0\\b", Pattern.CASE_INSENSITIVE)
    private val MAX_AGE_PATTERN = Pattern.compile("max-age=(\\d+)")

    /**
     * 计算字节数组的 64 位小写十六进制 SHA-256 摘要。
     *
     * Computes a 64-character lowercase hex SHA-256 digest of [bytes].
     */
    fun computeSha256String(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val hash = digest.digest(bytes)
        return hash.joinToString("") { "%02x".format(it) }
    }

    /**
     * 以 64 KB 分块流式计算文件 MD5 或 SHA-256 校验和，避免大文件 OOM。
     *
     * Computes MD5 or SHA-256 file hash in streaming 64 KB chunks to prevent OOM on large files.
     *
     * @param file 目标磁盘文件 / Target file on disk.
     * @param algorithm 校验算法（`md5` 或 `sha256`）/ Checksum algorithm (`md5` or `sha256`).
     * @return 小写十六进制摘要字符串 / Lowercase hex digest string.
     */
    fun computeFileHash(file: File, algorithm: String): String {
        val digestName = when (algorithm.lowercase()) {
            "md5" -> "MD5"
            else -> "SHA-256"
        }
        val digest = MessageDigest.getInstance(digestName)
        FileInputStream(file).use { fis ->
            val buffer = ByteArray(64 * 1024)
            var read = fis.read(buffer)
            while (read != -1) {
                digest.update(buffer, 0, read)
                read = fis.read(buffer)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    /**
     * 根据显式扩展名、URL 路径或 MIME 类型推断缓存文件扩展名。
     *
     * Infers the cached file extension from an explicit override, URL path, or MIME type.
     */
    fun inferExtension(url: String, mimeType: String?, explicitExtension: String?): String {
        if (!explicitExtension.isNullOrBlank()) {
            return explicitExtension.trim().trimStart('.')
        }
        try {
            val path = URI.create(url).path ?: ""
            val lastSegment = path.substringAfterLast('/', "")
            val ext = lastSegment.substringAfterLast('.', "")
            if (ext.isNotEmpty() && ext.length <= 8 && ext.all { it.isLetterOrDigit() }) {
                return ext.lowercase()
            }
        } catch (_: Exception) {
        }
        return when (mimeType?.lowercase()?.substringBefore(';')?.trim()) {
            "image/png" -> "png"
            "image/jpeg", "image/jpg" -> "jpg"
            "image/webp" -> "webp"
            "image/gif" -> "gif"
            "image/svg+xml" -> "svg"
            "application/pdf" -> "pdf"
            "application/json" -> "json"
            "audio/mpeg", "audio/mp3" -> "mp3"
            "video/mp4" -> "mp4"
            "text/plain" -> "txt"
            else -> "bin"
        }
    }

    /**
     * 解析 `Cache-Control` 响应头中的 `max-age` 秒数。
     *
     * Parses `max-age` seconds from a `Cache-Control` header value.
     */
    fun parseMaxAgeSeconds(cacheControl: String?): Long? {
        if (cacheControl.isNullOrBlank()) return null
        val matcher = MAX_AGE_PATTERN.matcher(cacheControl)
        return if (matcher.find()) matcher.group(1)?.toLongOrNull() else null
    }

    /**
     * 解析 HTTP `Content-Range: bytes start-end/total` 响应头。
     *
     * Parses an HTTP `Content-Range: bytes start-end/total` header.
     */
    fun parseContentRange(header: String?): ContentRangeInfo? {
        if (header.isNullOrBlank()) return null
        val matcher = CONTENT_RANGE_PATTERN.matcher(header.trim())
        if (!matcher.find()) return null
        val start = matcher.group(1)?.toLongOrNull() ?: return null
        val end = matcher.group(2)?.toLongOrNull() ?: return null
        val totalRaw = matcher.group(3) ?: return null
        if (totalRaw == "*") return null
        val total = totalRaw.toLongOrNull() ?: return null
        if (total <= 0L || end < start) return null
        return ContentRangeInfo(start, end, total)
    }

    /**
     * 判断 `Content-Range` 是否表示 0 字节资源（`bytes *&#47;0`）。
     *
     * Returns whether [header] represents a zero-length resource (`bytes *&#47;0`).
     */
    fun isZeroLengthContentRange(header: String?): Boolean {
        if (header.isNullOrBlank()) return false
        return ZERO_RANGE_PATTERN.matcher(header.trim()).find()
    }

    /**
     * 判断 `ETag` 是否为强验证器（非 `W/` 弱 ETag）。
     *
     * Returns whether [eTag] is a strong validator (does not start with `W/` or `w/`).
     */
    fun isStrongETag(eTag: String?): Boolean {
        if (eTag.isNullOrBlank()) return false
        val trimmed = eTag.trim()
        return trimmed.isNotEmpty() && !trimmed.startsWith("W/") && !trimmed.startsWith("w/")
    }

    /**
     * 判断 HTTP 状态码是否属于可重试的临时性错误（408 / 429 / 5xx）。
     *
     * Returns whether an HTTP [status] code is transiently recoverable (408 / 429 / 5xx).
     */
    fun isRecoverableHttpStatus(status: Int): Boolean {
        return status == 408 || status == 429 || status == 500 ||
            status == 502 || status == 503 || status == 504
    }

    /** 将字符串校验算法映射为 Pigeon 枚举 / Maps a checksum algorithm string to its Pigeon enum. */
    fun toWireChecksumAlgorithm(value: String): WireCacheChecksumAlgorithm {
        return when (value.lowercase()) {
            "md5" -> WireCacheChecksumAlgorithm.MD5
            "sha256" -> WireCacheChecksumAlgorithm.SHA256
            else -> WireCacheChecksumAlgorithm.NONE
        }
    }

    /** 将 Pigeon 校验算法枚举映射为内部字符串 / Maps a Pigeon checksum enum to its internal string. */
    fun fromWireChecksumAlgorithm(value: WireCacheChecksumAlgorithm): String {
        return when (value) {
            WireCacheChecksumAlgorithm.MD5 -> "md5"
            WireCacheChecksumAlgorithm.SHA256 -> "sha256"
            WireCacheChecksumAlgorithm.NONE -> "none"
        }
    }

    /** 将 Pigeon 淘汰策略枚举映射为内部字符串 / Maps a Pigeon eviction policy enum to its internal string. */
    fun fromWireEvictionPolicy(value: WireCacheEvictionPolicy): String {
        return when (value) {
            WireCacheEvictionPolicy.LRU -> "lru"
            WireCacheEvictionPolicy.LFU -> "lfu"
            WireCacheEvictionPolicy.FIFO -> "fifo"
            WireCacheEvictionPolicy.TTL_ONLY -> "ttlOnly"
        }
    }
}
