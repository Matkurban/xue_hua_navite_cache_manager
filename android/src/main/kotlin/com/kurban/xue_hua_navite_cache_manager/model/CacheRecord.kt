package com.kurban.xue_hua_navite_cache_manager

import org.json.JSONObject

/**
 * 已提交磁盘缓存条目的内存与 JSON 持久化模型。
 *
 * In-memory and JSON-serializable model representing a committed disk cache entry.
 */
internal data class CacheRecord(
    val key: String,
    val url: String,
    val filePath: String,
    val sizeBytes: Long,
    val createdAtMs: Long,
    var lastAccessedAtMs: Long,
    var expiresAtMs: Long,
    var hitCount: Long,
    var tag: String?,
    var mimeType: String?,
    var eTag: String?,
    var lastModified: String?,
    var checksum: String?,
    var checksumAlgorithm: String,
    var pinned: Boolean,
) {
    /**
     * 判断当前缓存条目是否已超过过期时间戳。
     *
     * Returns whether this cache entry has expired at [nowMs].
     */
    fun isExpired(nowMs: Long = System.currentTimeMillis()): Boolean {
        return expiresAtMs > 0L && nowMs > expiresAtMs
    }

    /**
     * 转换为 Pigeon 传输层 [WireCacheEntry] 对象。
     *
     * Converts this record into a Pigeon [WireCacheEntry].
     */
    fun toWire(): WireCacheEntry {
        return WireCacheEntry(
            key = key,
            url = url,
            filePath = filePath,
            sizeBytes = sizeBytes,
            createdAtMs = createdAtMs,
            lastAccessedAtMs = lastAccessedAtMs,
            expiresAtMs = expiresAtMs,
            hitCount = hitCount,
            tag = tag,
            mimeType = mimeType,
            eTag = eTag,
            lastModified = lastModified,
            checksum = checksum,
            checksumAlgorithm = CacheCryptoUtils.toWireChecksumAlgorithm(checksumAlgorithm),
            pinned = pinned,
        )
    }

    /**
     * 序列化为 JSON 对象以便写入磁盘索引。
     *
     * Serializes this record into a [JSONObject] for disk index persistence.
     */
    fun toJson(): JSONObject {
        val obj = JSONObject()
        obj.put("key", key)
        obj.put("url", url)
        obj.put("filePath", filePath)
        obj.put("sizeBytes", sizeBytes)
        obj.put("createdAtMs", createdAtMs)
        obj.put("lastAccessedAtMs", lastAccessedAtMs)
        obj.put("expiresAtMs", expiresAtMs)
        obj.put("hitCount", hitCount)
        if (tag != null) obj.put("tag", tag)
        if (mimeType != null) obj.put("mimeType", mimeType)
        if (eTag != null) obj.put("eTag", eTag)
        if (lastModified != null) obj.put("lastModified", lastModified)
        if (checksum != null) obj.put("checksum", checksum)
        obj.put("checksumAlgorithm", checksumAlgorithm)
        obj.put("pinned", pinned)
        return obj
    }

    companion object {
        /**
         * 从磁盘索引 JSON 对象反序列化 [CacheRecord]。
         *
         * Deserializes a [CacheRecord] from a persisted [JSONObject].
         */
        fun fromJson(obj: JSONObject): CacheRecord {
            return CacheRecord(
                key = obj.optString("key", ""),
                url = obj.optString("url", ""),
                filePath = obj.optString("filePath", ""),
                sizeBytes = obj.optLong("sizeBytes", 0L),
                createdAtMs = obj.optLong("createdAtMs", 0L),
                lastAccessedAtMs = obj.optLong("lastAccessedAtMs", 0L),
                expiresAtMs = obj.optLong("expiresAtMs", 0L),
                hitCount = obj.optLong("hitCount", 0L),
                tag = if (obj.has("tag") && !obj.isNull("tag")) obj.getString("tag") else null,
                mimeType = if (obj.has("mimeType") && !obj.isNull("mimeType")) obj.getString("mimeType") else null,
                eTag = if (obj.has("eTag") && !obj.isNull("eTag")) obj.getString("eTag") else null,
                lastModified = if (obj.has("lastModified") && !obj.isNull("lastModified")) {
                    obj.getString("lastModified")
                } else {
                    null
                },
                checksum = if (obj.has("checksum") && !obj.isNull("checksum")) obj.getString("checksum") else null,
                checksumAlgorithm = obj.optString("checksumAlgorithm", "none"),
                pinned = obj.optBoolean("pinned", false),
            )
        }
    }
}
