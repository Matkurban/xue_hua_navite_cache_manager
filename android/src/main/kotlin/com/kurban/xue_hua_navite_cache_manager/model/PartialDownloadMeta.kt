package com.kurban.xue_hua_navite_cache_manager

import org.json.JSONArray
import org.json.JSONObject

/**
 * 持久化在 `<key>.partial.meta` 中的未完成下载断点元数据。
 *
 * Persistent partial download metadata stored in `<key>.partial.meta`.
 */
internal class PartialDownloadMeta(
    val key: String,
    val url: String,
    val totalBytes: Long,
    val contentType: String?,
    val eTag: String?,
    val lastModified: String?,
    val cacheControl: String?,
    @Volatile var updatedAtMs: Long,
    @Volatile var expiresAtMs: Long,
    val chunks: List<ChunkMeta>,
) {
    /** 汇总所有分片已下载字节数 / Sums downloaded bytes across all chunks. */
    fun downloadedBytes(): Long = chunks.sumOf { it.downloaded.coerceAtMost(it.length) }

    /** 统计已完成的分片数 / Counts completed chunks. */
    fun completedChunks(): Int = chunks.count { it.isComplete() }

    /** 序列化为磁盘 JSON 元数据 / Serializes checkpoint metadata to JSON. */
    fun toJson(): JSONObject = JSONObject().apply {
        put("version", 1)
        put("key", key)
        put("url", url)
        put("totalBytes", totalBytes)
        if (contentType != null) put("contentType", contentType)
        if (eTag != null) put("eTag", eTag)
        if (lastModified != null) put("lastModified", lastModified)
        if (cacheControl != null) put("cacheControl", cacheControl)
        put("updatedAtMs", updatedAtMs)
        put("expiresAtMs", expiresAtMs)
        val arr = JSONArray()
        for (c in chunks) arr.put(c.toJson())
        put("chunks", arr)
    }

    /** 转换为 Pigeon [WireCacheIncompleteDownload] 消息 / Converts to Pigeon [WireCacheIncompleteDownload]. */
    fun toWire(): WireCacheIncompleteDownload = WireCacheIncompleteDownload(
        key = key,
        url = url,
        totalBytes = totalBytes,
        downloadedBytes = downloadedBytes(),
        totalChunks = chunks.size.toLong(),
        completedChunks = completedChunks().toLong(),
        eTag = eTag,
        lastModified = lastModified,
        updatedAtMs = updatedAtMs,
        expiresAtMs = expiresAtMs,
    )

    companion object {
        /** 从 JSON 对象解析断点元数据 / Parses [PartialDownloadMeta] from JSON. */
        fun fromJson(obj: JSONObject): PartialDownloadMeta? {
            val key = obj.optString("key", "")
            val url = obj.optString("url", "")
            val totalBytes = obj.optLong("totalBytes", 0L)
            if (key.isEmpty() || url.isEmpty() || totalBytes <= 0L) return null
            val arr = obj.optJSONArray("chunks") ?: return null
            val chunks = ArrayList<ChunkMeta>(arr.length())
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                chunks.add(ChunkMeta.fromJson(item))
            }
            if (chunks.isEmpty()) return null
            return PartialDownloadMeta(
                key = key,
                url = url,
                totalBytes = totalBytes,
                contentType = if (obj.has("contentType") && !obj.isNull("contentType")) obj.getString("contentType") else null,
                eTag = if (obj.has("eTag") && !obj.isNull("eTag")) obj.getString("eTag") else null,
                lastModified = if (obj.has("lastModified") && !obj.isNull("lastModified")) obj.getString("lastModified") else null,
                cacheControl = if (obj.has("cacheControl") && !obj.isNull("cacheControl")) obj.getString("cacheControl") else null,
                updatedAtMs = obj.optLong("updatedAtMs", 0L),
                expiresAtMs = obj.optLong("expiresAtMs", 0L),
                chunks = chunks,
            )
        }
    }
}
