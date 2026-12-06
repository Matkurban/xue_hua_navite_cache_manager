package com.kurban.xue_hua_navite_cache_manager

/**
 * Android 缓存管理器运行时配置快照与参数容器。
 *
 * Runtime configuration container for the Android native cache manager.
 *
 * 保存磁盘配额、TTL、淘汰策略、超时时间、默认请求头以及 v1.4.0 多线程分片下载与断点续传参数，
 * 所有字段使用 `@Volatile` 保证多线程读取可见性。
 *
 * Holds disk quotas, TTLs, eviction policy, timeouts, default headers, and v1.4.0 chunked/resumable
 * download settings with `@Volatile` visibility across worker threads.
 */
internal class CacheConfig {
    @Volatile
    var maxDiskCacheBytes: Long = 500L * 1024L * 1024L

    @Volatile
    var maxEntries: Int = 20000

    @Volatile
    var defaultTtlSeconds: Long = 7L * 24L * 3600L

    @Volatile
    var evictionPolicy: String = "lru"

    @Volatile
    var cacheSubdirectory: String = CacheCryptoUtils.DEFAULT_CACHE_SUBDIRECTORY

    @Volatile
    var maxConcurrentDownloads: Int = 4

    @Volatile
    var connectTimeoutMs: Int = 15000

    @Volatile
    var readTimeoutMs: Int = 30000

    @Volatile
    var defaultHeaders: Map<String, String> = emptyMap()

    @Volatile
    var respectHttpCacheHeaders: Boolean = true

    @Volatile
    var autoTrimOnWrite: Boolean = true

    @Volatile
    var enableChunkedDownload: Boolean = true

    @Volatile
    var chunkDownloadThreads: Int = 3

    @Volatile
    var minChunkedDownloadBytes: Long = 1L * 1024L * 1024L

    @Volatile
    var chunkSizeBytes: Long = 2L * 1024L * 1024L

    @Volatile
    var enableResumableDownload: Boolean = true

    @Volatile
    var maxChunkRetries: Int = 3

    @Volatile
    var chunkRetryDelayMs: Long = 500L

    @Volatile
    var incompleteDownloadTtlSeconds: Long = 24L * 3600L

    @Volatile
    var maxTotalDownloadConnections: Int = 12

    /**
     * 将 Pigeon 传输层配置应用到当前配置对象，并返回需要联动调整的变更信息。
     *
     * Applies a Pigeon wire configuration payload and returns flags describing structural changes.
     * 子目录变更由调用方在刷盘旧目录后再原子切换，避免跨目录覆盖索引。
     * Subdirectory switches are returned without mutating [cacheSubdirectory] immediately so the
     * caller can flush the previous directory first.
     *
     * @param wire 传输层配置对象 / Wire configuration payload.
     * @return 配置变更摘要 / Summary of structural changes requiring pool or directory updates.
     */
    fun applyWireConfig(wire: WireCacheManagerConfig): ConfigApplyResult {
        val prevSubdir = cacheSubdirectory
        val nextSubdir = CacheCryptoUtils.sanitizeCacheSubdirectory(wire.cacheSubdirectory)
        val prevConcurrency = maxConcurrentDownloads
        val prevMaxConnections = maxTotalDownloadConnections

        maxDiskCacheBytes = wire.maxDiskCacheBytes.coerceAtLeast(1L)
        maxEntries = wire.maxEntries.coerceIn(1L, Int.MAX_VALUE.toLong()).toInt()
        defaultTtlSeconds = wire.defaultTtlSeconds.coerceAtLeast(0L)
        evictionPolicy = CacheCryptoUtils.fromWireEvictionPolicy(wire.evictionPolicy)
        maxConcurrentDownloads = wire.maxConcurrentDownloads.coerceIn(1L, Int.MAX_VALUE.toLong()).toInt()
        connectTimeoutMs = wire.connectTimeoutMs.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
        readTimeoutMs = wire.readTimeoutMs.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
        defaultHeaders = HashMap(wire.defaultHeaders)
        respectHttpCacheHeaders = wire.respectHttpCacheHeaders
        autoTrimOnWrite = wire.autoTrimOnWrite

        enableChunkedDownload = wire.enableChunkedDownload
        chunkDownloadThreads = wire.chunkDownloadThreads.coerceIn(1L, Int.MAX_VALUE.toLong()).toInt()
        minChunkedDownloadBytes = wire.minChunkedDownloadBytes.coerceAtLeast(1L)
        chunkSizeBytes = wire.chunkSizeBytes.coerceAtLeast(64L * 1024L)
        enableResumableDownload = wire.enableResumableDownload
        maxChunkRetries = wire.maxChunkRetries.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt()
        chunkRetryDelayMs = wire.chunkRetryDelayMs.coerceAtLeast(0L)
        incompleteDownloadTtlSeconds = wire.incompleteDownloadTtlSeconds.coerceAtLeast(0L)
        maxTotalDownloadConnections = wire.maxTotalDownloadConnections.coerceIn(1L, Int.MAX_VALUE.toLong()).toInt()

        return ConfigApplyResult(
            subdirectoryChanged = prevSubdir != nextSubdir,
            previousSubdirectory = prevSubdir,
            nextSubdirectory = nextSubdir,
            concurrencyChanged = prevConcurrency != maxConcurrentDownloads,
            maxConnectionsChanged = prevMaxConnections != maxTotalDownloadConnections,
        )
    }

    /**
     * 配置更新结果摘要。
     *
     * Summary of structural changes produced by [applyWireConfig].
     */
    internal data class ConfigApplyResult(
        val subdirectoryChanged: Boolean,
        val previousSubdirectory: String,
        val nextSubdirectory: String,
        val concurrencyChanged: Boolean,
        val maxConnectionsChanged: Boolean,
    )
}
