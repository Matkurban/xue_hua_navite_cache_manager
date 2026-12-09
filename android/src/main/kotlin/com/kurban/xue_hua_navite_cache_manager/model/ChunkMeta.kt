package com.kurban.xue_hua_navite_cache_manager

import org.json.JSONObject

/**
 * 单个分片的磁盘断点记录。
 *
 * Disk checkpoint state for a single download chunk.
 */
internal class ChunkMeta(
    val index: Int,
    val start: Long,
    val end: Long,
    @Volatile var downloaded: Long = 0L,
) {
    /** 当前分片的字节总长度 / Total byte length of this chunk. */
    val length: Long get() = (end - start + 1L).coerceAtLeast(0L)

    /** 判断当前分片是否已完整下载 / Returns whether this chunk has been completely downloaded. */
    fun isComplete(): Boolean = downloaded >= length

    /** 序列化为 JSON 对象 / Serializes this chunk state to JSON. */
    fun toJson(): JSONObject = JSONObject().apply {
        put("index", index)
        put("start", start)
        put("end", end)
        put("downloaded", downloaded)
    }

    companion object {
        /** 从 JSON 对象反序列化 [ChunkMeta] / Deserializes a [ChunkMeta] from JSON. */
        fun fromJson(obj: JSONObject): ChunkMeta = ChunkMeta(
            index = obj.optInt("index", 0),
            start = obj.optLong("start", 0L),
            end = obj.optLong("end", 0L),
            downloaded = obj.optLong("downloaded", 0L),
        )
    }
}
