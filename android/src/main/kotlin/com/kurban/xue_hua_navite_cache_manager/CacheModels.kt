package com.kurban.xue_hua_navite_cache_manager

import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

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

/**
 * 活跃下载任务的无锁控制句柄，支持毫秒级暂停与取消中断。
 *
 * Lock-free control handle for an active download supporting millisecond-level pause and cancel.
 */
internal class DownloadControl {
    val paused = AtomicBoolean(false)
    val canceled = AtomicBoolean(false)
    val deletePartialOnCancel = AtomicBoolean(true)
    val activeConnections = CopyOnWriteArrayList<HttpURLConnection>()

    /** 返回任务是否已进入暂停或取消状态 / Returns whether the task has been paused or canceled. */
    fun isStopped(): Boolean = paused.get() || canceled.get()

    /**
     * 注册活跃 HTTP 连接以便在暂停或取消时立即断开。
     *
     * Registers an active HTTP connection so pause/cancel immediately aborts socket reads.
     */
    fun registerConnection(conn: HttpURLConnection) {
        activeConnections.add(conn)
        if (isStopped()) {
            try {
                conn.disconnect()
            } catch (_: Throwable) {
            }
        }
    }

    /** 注销已结束的 HTTP 连接 / Unregisters a finished HTTP connection. */
    fun unregisterConnection(conn: HttpURLConnection) {
        activeConnections.remove(conn)
    }

    /** 断开当前任务关联的所有活跃 HTTP 连接 / Disconnects all active HTTP connections for this task. */
    fun disconnectAll() {
        for (conn in activeConnections) {
            try {
                conn.disconnect()
            } catch (_: Throwable) {
            }
        }
    }
}

/**
 * 进行中的合并下载占位对象，供并发请求共享同一个底层下载 Future。
 *
 * Coalesced in-flight download handle shared by concurrent callers for the same cache key.
 */
internal class InFlightDownload(
    val future: CompletableFuture<WireCacheFetchResult>,
    val control: DownloadControl = DownloadControl(),
)

/**
 * 支持动态平滑调整上限与暂停/取消毫秒级中断的全局连接许可控制器。
 *
 * Global HTTP connection permit limiter supporting smooth dynamic limit updates and
 * millisecond-level wakeup when downloads are paused or canceled.
 */
internal class ConnectionPermitLimiter(initialLimit: Int) {
    private val lock = ReentrantLock(true)
    private val condition = lock.newCondition()
    private var maxPermits: Int = initialLimit.coerceAtLeast(1)
    private var activePermits: Int = 0

    /**
     * 动态调整全局最大活跃连接上限，不替换对象实例以避免旧许可叠加超限。
     *
     * Smoothly updates the global connection limit in place without replacing the limiter instance.
     *
     * @param newLimit 新的连接数上限 / New maximum concurrent connections.
     */
    fun updateLimit(newLimit: Int) {
        lock.withLock {
            maxPermits = newLimit.coerceAtLeast(1)
            condition.signalAll()
        }
    }

    /**
     * 唤醒所有正在等待连接许可的线程（通常在暂停或取消下载时调用）。
     *
     * Wakes all threads currently waiting for a connection permit (e.g. on pause/cancel).
     */
    fun notifyWaiters() {
        lock.withLock {
            condition.signalAll()
        }
    }

    /**
     * 阻塞申请一个连接许可，等待期间响应 [control] 的暂停/取消信号及额外 [shouldStop] 中止谓词。
     *
     * Acquires a connection permit while polling and waking immediately on [control] or [shouldStop].
     *
     * @param control 下载控制句柄 / Download control handle checked during waiting.
     * @param shouldStop 可选附加中止判断谓词（如检测同胞分片致命错误）/ Optional extra stop predicate.
     * @return 获取成功返回 `true`，若被暂停、取消、中止或线程中断则返回 `false` / `true` if acquired, `false` if stopped.
     */
    fun acquire(
        control: DownloadControl,
        shouldStop: () -> Boolean = { control.isStopped() },
    ): Boolean {
        lock.withLock {
            while (!control.isStopped() && !shouldStop()) {
                if (activePermits < maxPermits) {
                    activePermits++
                    return true
                }
                try {
                    condition.await(50L, TimeUnit.MILLISECONDS)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return false
                }
            }
            return false
        }
    }

    /**
     * 归还一个已获取的连接许可并唤醒等待者。
     *
     * Releases a previously acquired connection permit and signals waiting threads.
     */
    fun release() {
        lock.withLock {
            if (activePermits > 0) {
                activePermits--
            }
            condition.signalAll()
        }
    }

    /** 返回当前活跃连接数（用于诊断与单元测试）/ Returns the current active permit count. */
    fun activeCount(): Int = lock.withLock { activePermits }

    /** 返回当前连接上限（用于诊断与单元测试）/ Returns the current permit limit. */
    fun currentLimit(): Int = lock.withLock { maxPermits }
}

/**
 * 基于滑动窗口与 EWMA 平滑算法的实时下载速率计算器。
 *
 * Sliding-window EWMA real-time download speed tracker.
 */
internal class SpeedTracker(initialBytes: Long) {
    private val lock = Any()
    private var lastBytes = initialBytes
    private var lastSampleMs = System.currentTimeMillis()
    private var ewmaSpeed = 0.0

    /**
     * 采样最新累计字节数并返回平滑后的下载速率（字节/秒）。
     *
     * Samples the latest cumulative byte count and returns the smoothed download speed in bytes/sec.
     */
    fun sample(currentBytes: Long): Long = synchronized(lock) {
        val now = System.currentTimeMillis()
        val dt = now - lastSampleMs
        if (dt >= 250L) {
            val delta = (currentBytes - lastBytes).coerceAtLeast(0L)
            val instant = delta * 1000.0 / dt.toDouble()
            ewmaSpeed = if (ewmaSpeed <= 0.0) instant else (ewmaSpeed * 0.65 + instant * 0.35)
            lastBytes = currentBytes
            lastSampleMs = now
        }
        ewmaSpeed.toLong().coerceAtLeast(0L)
    }
}

/**
 * 服务端文件变更异常，用于触发自动丢弃旧断点并重启下载。
 *
 * Exception signaling that the remote resource mutated mid-download, triggering a clean restart.
 */
internal class RemoteMutationException(message: String) : Exception(message)

/**
 * 解析后的 HTTP `Content-Range` 响应头信息。
 *
 * Parsed HTTP `Content-Range` response header values.
 */
internal data class ContentRangeInfo(val start: Long, val end: Long, val total: Long)
