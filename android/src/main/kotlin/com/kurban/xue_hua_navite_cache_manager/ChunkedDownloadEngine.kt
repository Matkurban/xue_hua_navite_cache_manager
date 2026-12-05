package com.kurban.xue_hua_navite_cache_manager

import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URI
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

/**
 * 进度事件发送回调接口，解耦下载引擎与 Pigeon FlutterApi。
 *
 * Callback interface for emitting progress events, decoupling the download engine from Pigeon.
 */
internal fun interface ProgressEmitter {
    fun emit(
        key: String,
        url: String,
        state: WireCacheTransferState,
        bytesReceived: Long,
        totalBytes: Long,
        filePath: String?,
        errorMessage: String?,
        speedBytesPerSecond: Long,
        activeThreads: Long,
        completedChunks: Long,
        totalChunks: Long,
        isChunked: Boolean,
        isResumed: Boolean,
    )
}

/**
 * Android 零额外 RTT 首片探测多线程分片下载与磁盘断点续传引擎。
 *
 * Android zero-extra-RTT multi-threaded chunked download and disk-backed resumable engine.
 *
 * 支持请求合并（Request Coalescing）、`ConnectionPermitLimiter` 可中断全局连接限流、
 * `FileChannel.write(ByteBuffer, offset)` 零拷贝并发随机写盘、Chunk 0 中途断流自动重试、
 * `If-Range` 远端变更检测自动重启以及无锁毫秒级暂停/取消。
 *
 * Supports request coalescing, interruptible global connection limiting via [ConnectionPermitLimiter],
 * zero-copy positional writes via `FileChannel`, automatic Chunk 0 mid-stream retry,
 * `If-Range` remote mutation recovery, and lock-free millisecond-level pause/cancel.
 */
internal class ChunkedDownloadEngine(
    private val config: CacheConfig,
    private val storage: CacheStorageIndex,
    private val progressEmitter: ProgressEmitter,
) {
    /** 文件级下载调度线程池（受 `maxConcurrentDownloads` 限制）/ File-level download scheduler pool. */
    private val downloadExecutor = ThreadPoolExecutor(
        4,
        4,
        30L,
        TimeUnit.SECONDS,
        LinkedBlockingQueue<Runnable>(),
        ThreadFactory { r -> Thread(r, "xuehua-cache-dl").apply { isDaemon = true } },
    )

    /** 独立分片工作线程池，避免与父任务共用 `downloadExecutor` 导致饥饿死锁 / Dedicated chunk worker pool. */
    private val chunkExecutor: ExecutorService = Executors.newCachedThreadPool { r ->
        Thread(r, "xuehua-cache-chunk").apply { isDaemon = true }
    }

    /** 支持平滑调优与暂停/取消唤醒的全局连接许可控制器 / Global interruptible connection permit limiter. */
    internal val connectionLimiter = ConnectionPermitLimiter(config.maxTotalDownloadConnections)

    private val activeControls = ConcurrentHashMap<String, DownloadControl>()
    private val inFlightDownloads = ConcurrentHashMap<String, InFlightDownload>()

    /** 判断指定缓存键当前是否处于活跃下载状态 / Returns whether [key] currently has an active download. */
    fun isKeyActive(key: String): Boolean {
        return activeControls.containsKey(key) || inFlightDownloads.containsKey(key)
    }

    /**
     * 动态调整文件级下载线程池大小。
     *
     * Dynamically resizes the file-level download thread pool.
     */
    fun resizeDownloadPool(newConcurrency: Int) {
        val size = newConcurrency.coerceAtLeast(1)
        if (size > downloadExecutor.maximumPoolSize) {
            downloadExecutor.maximumPoolSize = size
            downloadExecutor.corePoolSize = size
        } else {
            downloadExecutor.corePoolSize = size
            downloadExecutor.maximumPoolSize = size
        }
    }

    /**
     * 动态平滑更新全局活跃连接数上限。
     *
     * Smoothly updates the global active HTTP connection limit.
     */
    fun updateConnectionLimit(newLimit: Int) {
        connectionLimiter.updateLimit(newLimit)
    }

    /**
     * 同步触发取消指定下载任务（无锁，不阻塞主线程），并唤醒可能阻塞在连接许可等待队列中的线程。
     *
     * Synchronously cancels an active download without lock contention and wakes waiting permit acquirers.
     *
     * @param keyOrUrl 缓存键或原始 URL / Cache key or original URL.
     * @param deletePartial 是否删除 `.partial` 与 `.partial.meta` / Whether to delete partial checkpoint files.
     * @return 若找到活跃任务则返回 `true` / `true` if an active download was found.
     */
    fun cancelDownload(keyOrUrl: String, deletePartial: Boolean): Boolean {
        val direct = activeControls[keyOrUrl]
        if (direct != null) {
            direct.deletePartialOnCancel.set(deletePartial)
            direct.canceled.set(true)
            direct.disconnectAll()
            connectionLimiter.notifyWaiters()
            return true
        }
        val shaKey = CacheCryptoUtils.computeSha256String(keyOrUrl.toByteArray(Charsets.UTF_8))
        val bySha = activeControls[shaKey]
        if (bySha != null) {
            bySha.deletePartialOnCancel.set(deletePartial)
            bySha.canceled.set(true)
            bySha.disconnectAll()
            connectionLimiter.notifyWaiters()
            return true
        }
        if (deletePartial && storage.getCacheRootPathOrEmpty().isNotEmpty()) {
            chunkExecutor.execute {
                storage.deletePartialFiles(keyOrUrl)
                storage.deletePartialFiles(shaKey)
            }
        }
        return false
    }

    /**
     * 同步触发暂停指定下载任务并立即断开活跃连接、唤醒等待许可的线程。
     *
     * Synchronously pauses an active download, disconnects active sockets, and wakes waiting permit acquirers.
     *
     * @param keyOrUrl 缓存键或原始 URL / Cache key or original URL.
     * @return 若找到活跃任务则返回 `true` / `true` if an active download was found.
     */
    fun pauseDownload(keyOrUrl: String): Boolean {
        val direct = activeControls[keyOrUrl]
        if (direct != null) {
            direct.paused.set(true)
            direct.disconnectAll()
            connectionLimiter.notifyWaiters()
            return true
        }
        val shaKey = CacheCryptoUtils.computeSha256String(keyOrUrl.toByteArray(Charsets.UTF_8))
        val bySha = activeControls[shaKey]
        if (bySha != null) {
            bySha.paused.set(true)
            bySha.disconnectAll()
            connectionLimiter.notifyWaiters()
            return true
        }
        return false
    }

    /**
     * 提交合并下载请求：相同缓存键的并发请求共享同一底层下载任务。
     *
     * Submits a coalesced download request so concurrent callers for the same key share one transfer.
     */
    fun downloadCoalesced(request: WireCacheRequest): CompletableFuture<WireCacheFetchResult> {
        val url = request.url.trim()
        if (url.isEmpty()) {
            val failed = CompletableFuture<WireCacheFetchResult>()
            failed.completeExceptionally(FlutterError("INVALID_URL", "URL is required", null))
            return failed
        }
        val key = storage.resolveKey(url, request.customKey)
        if (!request.forceRefresh) {
            val cached = storage.tryFreshHit(key, request.tag, request.pinned, System.currentTimeMillis())
            if (cached != null) {
                val hitEntry = cached.entry
                progressEmitter.emit(
                    key = key,
                    url = url,
                    state = WireCacheTransferState.CACHE_HIT,
                    bytesReceived = hitEntry?.sizeBytes ?: 0L,
                    totalBytes = hitEntry?.sizeBytes ?: 0L,
                    filePath = hitEntry?.filePath,
                    errorMessage = null,
                    speedBytesPerSecond = 0L,
                    activeThreads = 0L,
                    completedChunks = 1L,
                    totalChunks = 1L,
                    isChunked = false,
                    isResumed = false,
                )
                return CompletableFuture.completedFuture(cached)
            }
        }

        val created = InFlightDownload(CompletableFuture())
        val existing = inFlightDownloads.putIfAbsent(key, created)
        if (existing != null) {
            return existing.future
        }
        activeControls[key] = created.control
        try {
            downloadExecutor.execute {
                var value: WireCacheFetchResult? = null
                var error: Throwable? = null
                try {
                    if (created.control.canceled.get()) {
                        throw FlutterError("CANCELED", "Download canceled for $key", null)
                    }
                    if (created.control.paused.get()) {
                        throw FlutterError("PAUSED", "Download paused for $key", null)
                    }
                    value = executeDownloadRequest(request, created.control)
                } catch (t: Throwable) {
                    error = t
                } finally {
                    inFlightDownloads.remove(key, created)
                    activeControls.remove(key, created.control)
                }
                if (error != null) {
                    created.future.completeExceptionally(error)
                } else if (value != null) {
                    created.future.complete(value)
                } else {
                    created.future.completeExceptionally(
                        FlutterError("DOWNLOAD_FAILED", "Download failed", null),
                    )
                }
            }
        } catch (e: RejectedExecutionException) {
            inFlightDownloads.remove(key, created)
            activeControls.remove(key, created.control)
            created.future.completeExceptionally(e)
        }
        return created.future
    }

    /** 关闭所有下载与分片工作线程池 / Shuts down download and chunk worker thread pools. */
    fun shutdown() {
        for (control in activeControls.values) {
            control.canceled.set(true)
            control.disconnectAll()
        }
        connectionLimiter.notifyWaiters()
        downloadExecutor.shutdownNow()
        chunkExecutor.shutdownNow()
    }

    private fun openConfiguredConnection(
        url: String,
        requestHeaders: Map<String, String>,
        extraHeaders: Map<String, String> = emptyMap(),
    ): HttpURLConnection {
        val conn = (URI.create(url).toURL().openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = config.connectTimeoutMs
            readTimeout = config.readTimeoutMs
            instanceFollowRedirects = true
        }
        val merged = LinkedHashMap<String, String>()
        for ((k, v) in config.defaultHeaders) merged[k] = v
        for ((k, v) in requestHeaders) merged[k] = v
        for ((k, v) in extraHeaders) {
            val exists = merged.keys.any { it.equals(k, ignoreCase = true) }
            if (!exists || k.equals("Range", ignoreCase = true) || k.equals("If-Range", ignoreCase = true)) {
                merged[k] = v
            }
        }
        for ((k, v) in merged) {
            conn.setRequestProperty(k, v)
        }
        return conn
    }

    private fun sleepInterruptible(delayMs: Long, control: DownloadControl) {
        if (delayMs <= 0L) return
        var remaining = delayMs
        while (remaining > 0L && !control.isStopped()) {
            val slice = remaining.coerceAtMost(50L)
            try {
                Thread.sleep(slice)
            } catch (_: InterruptedException) {
                return
            }
            remaining -= slice
        }
    }

    private fun executeDownloadRequest(
        request: WireCacheRequest,
        control: DownloadControl,
    ): WireCacheFetchResult {
        val startMs = System.currentTimeMillis()
        val url = request.url.trim()
        if (url.isEmpty()) {
            throw FlutterError("INVALID_URL", "URL is required", null)
        }
        val ttlOverride = request.ttlSeconds
        val forceRefresh = request.forceRefresh
        val fallbackToCacheOnError = request.fallbackToCacheOnError
        val checksumAlgorithm = CacheCryptoUtils.fromWireChecksumAlgorithm(request.checksumAlgorithm)
        val expectedChecksum = request.expectedChecksum?.trim()?.lowercase()

        val effectiveEnableChunked = request.enableChunkedDownload ?: config.enableChunkedDownload
        val effectiveEnableResumable = request.enableResumableDownload ?: config.enableResumableDownload
        val configuredThreads =
            (request.chunkDownloadThreads?.toInt() ?: config.chunkDownloadThreads).coerceAtLeast(1)
        val effectiveThreads =
            configuredThreads.coerceAtMost(config.maxTotalDownloadConnections.coerceAtLeast(1))
        val effectiveChunkSize =
            (request.chunkSizeBytes ?: config.chunkSizeBytes).coerceAtLeast(64L * 1024L)

        val key = storage.resolveKey(url, request.customKey)
        val (freshHit, existingRecord) = storage.lookupOrRecordMiss(
            key = key,
            forceRefresh = forceRefresh,
            tag = request.tag,
            pinned = request.pinned,
            startMs = startMs,
        )
        if (freshHit != null) {
            val hitEntry = freshHit.entry
            progressEmitter.emit(
                key = key,
                url = url,
                state = WireCacheTransferState.CACHE_HIT,
                bytesReceived = hitEntry?.sizeBytes ?: 0L,
                totalBytes = hitEntry?.sizeBytes ?: 0L,
                filePath = hitEntry?.filePath,
                errorMessage = null,
                speedBytesPerSecond = 0L,
                activeThreads = 0L,
                completedChunks = 1L,
                totalChunks = 1L,
                isChunked = false,
                isResumed = false,
            )
            return freshHit
        }

        progressEmitter.emit(
            key = key,
            url = url,
            state = WireCacheTransferState.STARTED,
            bytesReceived = 0L,
            totalBytes = -1L,
            filePath = null,
            errorMessage = null,
            speedBytesPerSecond = 0L,
            activeThreads = 0L,
            completedChunks = 0L,
            totalChunks = 0L,
            isChunked = false,
            isResumed = false,
        )

        var hasRestartedAfterMutation = false
        try {
            while (true) {
                try {
                    return performDownloadAttempt(
                        key = key,
                        url = url,
                        request = request,
                        existing = existingRecord,
                        control = control,
                        startMs = startMs,
                        ttlOverride = ttlOverride,
                        checksumAlgorithm = checksumAlgorithm,
                        expectedChecksum = expectedChecksum,
                        enableChunked = effectiveEnableChunked,
                        enableResumable = effectiveEnableResumable,
                        threads = effectiveThreads,
                        chunkSize = effectiveChunkSize,
                    )
                } catch (m: RemoteMutationException) {
                    storage.deletePartialFiles(key)
                    if (hasRestartedAfterMutation) {
                        throw FlutterError(
                            "REMOTE_FILE_MUTATED",
                            "Remote file changed repeatedly during chunked download: ${m.message}",
                            null,
                        )
                    }
                    hasRestartedAfterMutation = true
                }
            }
        } catch (t: Throwable) {
            val isPaused = control.paused.get() || (t is FlutterError && t.code == "PAUSED")
            val isCanceled = control.canceled.get() || (t is FlutterError && t.code == "CANCELED")

            if (isPaused) {
                val meta = storage.readPartialMeta(storage.getPartialMetaFile(key))
                progressEmitter.emit(
                    key = key,
                    url = url,
                    state = WireCacheTransferState.PAUSED,
                    bytesReceived = meta?.downloadedBytes() ?: 0L,
                    totalBytes = meta?.totalBytes ?: -1L,
                    filePath = null,
                    errorMessage = null,
                    speedBytesPerSecond = 0L,
                    activeThreads = 0L,
                    completedChunks = (meta?.completedChunks() ?: 0).toLong(),
                    totalChunks = (meta?.chunks?.size ?: 0).toLong(),
                    isChunked = (meta?.chunks?.size ?: 0) > 1,
                    isResumed = false,
                )
                throw FlutterError("PAUSED", "Download paused for $key", null)
            }
            if (isCanceled) {
                if (control.deletePartialOnCancel.get()) {
                    storage.deletePartialFiles(key)
                }
                progressEmitter.emit(
                    key = key,
                    url = url,
                    state = WireCacheTransferState.CANCELED,
                    bytesReceived = 0L,
                    totalBytes = -1L,
                    filePath = null,
                    errorMessage = null,
                    speedBytesPerSecond = 0L,
                    activeThreads = 0L,
                    completedChunks = 0L,
                    totalChunks = 0L,
                    isChunked = false,
                    isResumed = false,
                )
                throw FlutterError("CANCELED", "Download canceled for $key", null)
            }
            if (!effectiveEnableResumable) {
                storage.deletePartialFiles(key)
            }
            if (fallbackToCacheOnError && existingRecord != null && File(existingRecord.filePath).exists()) {
                return WireCacheFetchResult(
                    entry = existingRecord.toWire(),
                    source = WireCacheResultSource.STALE_CACHE_FALLBACK,
                    httpStatusCode = null,
                    elapsedMs = System.currentTimeMillis() - startMs,
                    usedChunkedDownload = false,
                    resumedFromPartial = false,
                    chunkCount = 1L,
                    threadsUsed = 1L,
                )
            }
            progressEmitter.emit(
                key = key,
                url = url,
                state = WireCacheTransferState.FAILED,
                bytesReceived = 0L,
                totalBytes = -1L,
                filePath = null,
                errorMessage = t.message,
                speedBytesPerSecond = 0L,
                activeThreads = 0L,
                completedChunks = 0L,
                totalChunks = 0L,
                isChunked = false,
                isResumed = false,
            )
            if (t is FlutterError) throw t
            throw FlutterError("DOWNLOAD_FAILED", t.message ?: "Download failed", null)
        }
    }

    private fun performDownloadAttempt(
        key: String,
        url: String,
        request: WireCacheRequest,
        existing: CacheRecord?,
        control: DownloadControl,
        startMs: Long,
        ttlOverride: Long?,
        checksumAlgorithm: String,
        expectedChecksum: String?,
        enableChunked: Boolean,
        enableResumable: Boolean,
        threads: Int,
        chunkSize: Long,
    ): WireCacheFetchResult {
        // 1. Prioritize valid, non-expired disk checkpoint matching request.url (even when forceRefresh == true,
        //    because If-Range verifies remote file integrity while forceRefresh only bypasses committed cache).
        if (enableChunked && enableResumable) {
            val partialFile = storage.getPartialFile(key)
            val metaFile = storage.getPartialMetaFile(key)
            val savedMeta = storage.readPartialMeta(metaFile)
            val now = System.currentTimeMillis()
            val ttlMs = config.incompleteDownloadTtlSeconds * 1000L
            if (
                savedMeta != null &&
                savedMeta.url == url &&
                partialFile.exists() &&
                partialFile.length() == savedMeta.totalBytes &&
                (savedMeta.expiresAtMs <= 0L || now <= savedMeta.expiresAtMs) &&
                (ttlMs < 0L || (now - savedMeta.updatedAtMs) <= ttlMs)
            ) {
                return executeChunkedDownload(
                    key = key,
                    url = url,
                    request = request,
                    meta = savedMeta,
                    partialFile = partialFile,
                    firstChunkConn = null,
                    control = control,
                    startMs = startMs,
                    ttlOverride = ttlOverride,
                    checksumAlgorithm = checksumAlgorithm,
                    expectedChecksum = expectedChecksum,
                    threads = threads,
                    isResumed = true,
                )
            }
        }

        // 2. If chunked download disabled, run plain single-stream GET
        if (!enableChunked) {
            return executeSingleStreamDownload(
                key = key,
                url = url,
                request = request,
                existing = existing,
                control = control,
                startMs = startMs,
                ttlOverride = ttlOverride,
                checksumAlgorithm = checksumAlgorithm,
                expectedChecksum = expectedChecksum,
            )
        }

        // 3. Zero-extra-RTT First-Chunk Range Probe (GET with Range: bytes=0-(threshold-1))
        val extraHeaders = LinkedHashMap<String, String>()
        extraHeaders["Range"] = "bytes=0-${config.minChunkedDownloadBytes - 1L}"
        extraHeaders["Accept-Encoding"] = "identity"
        if (config.respectHttpCacheHeaders && existing != null) {
            val existingETag = existing.eTag
            val existingLastModified = existing.lastModified
            if (!existingETag.isNullOrBlank()) extraHeaders["If-None-Match"] = existingETag
            if (!existingLastModified.isNullOrBlank()) extraHeaders["If-Modified-Since"] = existingLastModified
        }

        if (!connectionLimiter.acquire(control)) {
            throw FlutterError(if (control.paused.get()) "PAUSED" else "CANCELED", "Stopped", null)
        }
        var permitReleased = false
        val conn = openConfiguredConnection(url, request.headers, extraHeaders)
        control.registerConnection(conn)

        try {
            if (control.isStopped()) {
                throw FlutterError(if (control.paused.get()) "PAUSED" else "CANCELED", "Stopped", null)
            }
            conn.connect()
            val statusCode = conn.responseCode

            if (statusCode == HttpURLConnection.HTTP_NOT_MODIFIED && existing != null) {
                return handle304Revalidated(key, url, request, existing, conn, startMs, ttlOverride)
            }

            if (statusCode == 416) {
                val cr = conn.getHeaderField("Content-Range")
                if (CacheCryptoUtils.isZeroLengthContentRange(cr)) {
                    val cacheDir = storage.getCacheRootDir()
                    val tempFile = File(cacheDir, "$key.${System.nanoTime()}.tmp")
                    tempFile.writeBytes(ByteArray(0))
                    return commitDownloadedFile(
                        key = key,
                        url = url,
                        request = request,
                        tempFile = tempFile,
                        statusCode = 200,
                        contentType = conn.contentType?.substringBefore(';')?.trim(),
                        eTag = conn.getHeaderField("ETag"),
                        lastModified = conn.getHeaderField("Last-Modified"),
                        cacheControl = conn.getHeaderField("Cache-Control"),
                        startMs = startMs,
                        ttlOverride = ttlOverride,
                        checksumAlgorithm = checksumAlgorithm,
                        expectedChecksum = expectedChecksum,
                        usedChunked = false,
                        resumedFromPartial = false,
                        chunkCount = 1,
                        threadsUsed = 1,
                    )
                }
                control.unregisterConnection(conn)
                conn.disconnect()
                connectionLimiter.release()
                permitReleased = true
                return executeSingleStreamDownload(
                    key, url, request, existing, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum,
                )
            }

            if (statusCode == HttpURLConnection.HTTP_OK) {
                return streamSingleConnectionToCache(
                    key, url, request, conn, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum, 200,
                )
            }

            if (statusCode == HttpURLConnection.HTTP_PARTIAL) {
                val rangeInfo = CacheCryptoUtils.parseContentRange(conn.getHeaderField("Content-Range"))
                if (rangeInfo == null || rangeInfo.start != 0L) {
                    control.unregisterConnection(conn)
                    conn.disconnect()
                    connectionLimiter.release()
                    permitReleased = true
                    return executeSingleStreamDownload(
                        key, url, request, existing, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum,
                    )
                }

                if (rangeInfo.end + 1L >= rangeInfo.total) {
                    // Entire file fits within first chunk -> finish in 1 RTT with zero overhead
                    return streamSingleConnectionToCache(
                        key = key,
                        url = url,
                        request = request,
                        conn = conn,
                        control = control,
                        startMs = startMs,
                        ttlOverride = ttlOverride,
                        checksumAlgorithm = checksumAlgorithm,
                        expectedChecksum = expectedChecksum,
                        statusCode = 206,
                        expectedTotalOverride = rangeInfo.total,
                    )
                }

                // Multi-threaded chunked mode: preallocate .partial, write initial .partial.meta,
                // keep streaming Chunk 0 from `conn` while waking worker threads for remaining chunks!
                val partialFile = storage.getPartialFile(key)
                RandomAccessFile(partialFile, "rw").use { raf ->
                    raf.setLength(rangeInfo.total)
                }
                val now = System.currentTimeMillis()
                val chunks = planRemainingChunks(rangeInfo.end, rangeInfo.total, threads, chunkSize)
                val meta = PartialDownloadMeta(
                    key = key,
                    url = url,
                    totalBytes = rangeInfo.total,
                    contentType = conn.contentType?.substringBefore(';')?.trim(),
                    eTag = conn.getHeaderField("ETag"),
                    lastModified = conn.getHeaderField("Last-Modified"),
                    cacheControl = conn.getHeaderField("Cache-Control"),
                    updatedAtMs = now,
                    expiresAtMs = now + config.incompleteDownloadTtlSeconds * 1000L,
                    chunks = chunks,
                )
                storage.writePartialMetaAtomic(meta)

                // Hand off `conn` (and its acquired connection permit) to executeChunkedDownload
                permitReleased = true
                return executeChunkedDownload(
                    key = key,
                    url = url,
                    request = request,
                    meta = meta,
                    partialFile = partialFile,
                    firstChunkConn = conn,
                    control = control,
                    startMs = startMs,
                    ttlOverride = ttlOverride,
                    checksumAlgorithm = checksumAlgorithm,
                    expectedChecksum = expectedChecksum,
                    threads = threads,
                    isResumed = false,
                )
            }

            throw FlutterError("HTTP_ERROR", "HTTP $statusCode for $url", statusCode.toLong())
        } finally {
            if (!permitReleased) {
                control.unregisterConnection(conn)
                try {
                    conn.disconnect()
                } catch (_: Throwable) {
                }
                connectionLimiter.release()
            }
        }
    }

    private fun executeChunkedDownload(
        key: String,
        url: String,
        request: WireCacheRequest,
        meta: PartialDownloadMeta,
        partialFile: File,
        firstChunkConn: HttpURLConnection?,
        control: DownloadControl,
        startMs: Long,
        ttlOverride: Long?,
        checksumAlgorithm: String,
        expectedChecksum: String?,
        threads: Int,
        isResumed: Boolean,
    ): WireCacheFetchResult {
        val totalChunks = meta.chunks.size
        val bytesReceived = AtomicLong(meta.downloadedBytes())
        val completedChunks = AtomicInteger(meta.completedChunks())
        val activeWorkers = AtomicInteger(0)
        val peakWorkers = AtomicInteger(1)
        val lastProgressMs = AtomicLong(0L)
        val speedTracker = SpeedTracker(bytesReceived.get())
        val fatalError = AtomicReference<Throwable?>(null)
        val metaWriteLock = Any()

        fun emitChunkProgress(force: Boolean = false) {
            val now = System.currentTimeMillis()
            val prev = lastProgressMs.get()
            if (!force && now - prev < 50L) return
            if (!force && !lastProgressMs.compareAndSet(prev, now)) return
            val received = bytesReceived.get().coerceAtMost(meta.totalBytes)
            progressEmitter.emit(
                key = key,
                url = url,
                state = WireCacheTransferState.IN_PROGRESS,
                bytesReceived = received,
                totalBytes = meta.totalBytes,
                filePath = null,
                errorMessage = null,
                speedBytesPerSecond = speedTracker.sample(received),
                activeThreads = activeWorkers.get().toLong(),
                completedChunks = completedChunks.get().toLong(),
                totalChunks = totalChunks.toLong(),
                isChunked = totalChunks > 1,
                isResumed = isResumed,
            )
        }

        fun persistMetaThrottled(force: Boolean = false) {
            synchronized(metaWriteLock) {
                val now = System.currentTimeMillis()
                if (!force && now - meta.updatedAtMs < 200L) return
                meta.updatedAtMs = now
                meta.expiresAtMs = now + config.incompleteDownloadTtlSeconds * 1000L
                storage.writePartialMetaAtomic(meta)
            }
        }

        fun updatePeak(current: Int) {
            while (true) {
                val curPeak = peakWorkers.get()
                if (current <= curPeak || peakWorkers.compareAndSet(curPeak, current)) break
            }
        }

        val queue = ConcurrentLinkedQueue<ChunkMeta>()
        for (c in meta.chunks) {
            if (firstChunkConn != null && c.index == 0) continue
            if (!c.isComplete()) queue.add(c)
        }

        val raf = RandomAccessFile(partialFile, "rw")
        val channel = raf.channel
        try {
            val extraWorkerCount = if (firstChunkConn != null) {
                (threads - 1).coerceAtMost(queue.size).coerceAtLeast(0)
            } else {
                threads.coerceAtMost(queue.size).coerceAtLeast(0)
            }
            val latch = CountDownLatch(extraWorkerCount)

            fun runWorkerLoop() {
                while (!control.isStopped() && fatalError.get() == null) {
                    val chunk = queue.poll() ?: break
                    val nowActive = activeWorkers.incrementAndGet()
                    updatePeak(nowActive)
                    try {
                        downloadChunkWithRetry(
                            url = url,
                            request = request,
                            meta = meta,
                            chunk = chunk,
                            channel = channel,
                            control = control,
                            onBytesWritten = { delta ->
                                bytesReceived.addAndGet(delta)
                                emitChunkProgress(false)
                            },
                            onCheckpoint = { force -> persistMetaThrottled(force) },
                        )
                        if (chunk.isComplete()) {
                            completedChunks.incrementAndGet()
                            persistMetaThrottled(force = true)
                            emitChunkProgress(false)
                        }
                    } catch (err: Throwable) {
                        fatalError.compareAndSet(null, err)
                        control.disconnectAll()
                        connectionLimiter.notifyWaiters()
                        return
                    } finally {
                        activeWorkers.decrementAndGet()
                    }
                }
            }

            // Spawn sibling chunk workers immediately
            for (i in 0 until extraWorkerCount) {
                chunkExecutor.execute {
                    try {
                        runWorkerLoop()
                    } finally {
                        latch.countDown()
                    }
                }
            }

            // Current thread streams Chunk 0 directly from the already-open probe connection,
            // falling back to downloadChunkWithRetry if the probe stream drops mid-chunk.
            if (firstChunkConn != null) {
                val chunk0 = meta.chunks[0]
                val nowActive = activeWorkers.incrementAndGet()
                updatePeak(nowActive)
                var probeErr: Throwable? = null
                try {
                    streamConnectionIntoChunk(
                        conn = firstChunkConn,
                        chunk = chunk0,
                        channel = channel,
                        control = control,
                        onBytesWritten = { delta ->
                            bytesReceived.addAndGet(delta)
                            emitChunkProgress(false)
                        },
                        onCheckpoint = { force -> persistMetaThrottled(force) },
                    )
                } catch (err: Throwable) {
                    probeErr = err
                } finally {
                    control.unregisterConnection(firstChunkConn)
                    try {
                        firstChunkConn.disconnect()
                    } catch (_: Throwable) {
                    }
                    connectionLimiter.release()
                }

                try {
                    if (!chunk0.isComplete() && !control.isStopped() && fatalError.get() == null) {
                        if (probeErr is RemoteMutationException || probeErr is FlutterError) {
                            throw probeErr
                        }
                        downloadChunkWithRetry(
                            url = url,
                            request = request,
                            meta = meta,
                            chunk = chunk0,
                            channel = channel,
                            control = control,
                            onBytesWritten = { delta ->
                                bytesReceived.addAndGet(delta)
                                emitChunkProgress(false)
                            },
                            onCheckpoint = { force -> persistMetaThrottled(force) },
                        )
                    }
                    if (chunk0.isComplete()) {
                        completedChunks.incrementAndGet()
                        persistMetaThrottled(force = true)
                        emitChunkProgress(false)
                    }
                } catch (err: Throwable) {
                    fatalError.compareAndSet(null, err)
                    control.disconnectAll()
                    connectionLimiter.notifyWaiters()
                } finally {
                    activeWorkers.decrementAndGet()
                }

                // After Chunk 0 completes, join work-stealing for remaining chunks
                if (!control.isStopped() && fatalError.get() == null) {
                    runWorkerLoop()
                }
            }

            latch.await()
        } finally {
            try {
                channel.force(false)
            } catch (_: Throwable) {
            }
            try {
                raf.close()
            } catch (_: Throwable) {
            }
            persistMetaThrottled(force = true)
        }

        if (control.isStopped()) {
            throw FlutterError(if (control.paused.get()) "PAUSED" else "CANCELED", "Stopped", null)
        }
        val err = fatalError.get()
        if (err != null) {
            throw err
        }
        if (partialFile.length() != meta.totalBytes || meta.chunks.any { !it.isComplete() }) {
            throw FlutterError("DOWNLOAD_INCOMPLETE", "Partial file incomplete for $key", null)
        }

        val result = commitDownloadedFile(
            key = key,
            url = url,
            request = request,
            tempFile = partialFile,
            statusCode = 206,
            contentType = meta.contentType,
            eTag = meta.eTag,
            lastModified = meta.lastModified,
            cacheControl = meta.cacheControl,
            startMs = startMs,
            ttlOverride = ttlOverride,
            checksumAlgorithm = checksumAlgorithm,
            expectedChecksum = expectedChecksum,
            usedChunked = totalChunks > 1,
            resumedFromPartial = isResumed,
            chunkCount = totalChunks,
            threadsUsed = peakWorkers.get().coerceAtLeast(1),
        )
        storage.getPartialMetaFile(key).delete()
        File(storage.getCacheRootDir(), "$key.partial.meta.tmp").delete()
        return result
    }

    private fun downloadChunkWithRetry(
        url: String,
        request: WireCacheRequest,
        meta: PartialDownloadMeta,
        chunk: ChunkMeta,
        channel: FileChannel,
        control: DownloadControl,
        onBytesWritten: (Long) -> Unit,
        onCheckpoint: (Boolean) -> Unit,
    ) {
        var attempt = 0
        while (!chunk.isComplete()) {
            if (control.isStopped()) return
            if (!connectionLimiter.acquire(control)) return
            val rangeStart = chunk.start + chunk.downloaded
            val extraHeaders = LinkedHashMap<String, String>()
            extraHeaders["Range"] = "bytes=$rangeStart-${chunk.end}"
            extraHeaders["Accept-Encoding"] = "identity"
            val metaETag = meta.eTag
            val metaLastModified = meta.lastModified
            if (CacheCryptoUtils.isStrongETag(metaETag) && metaETag != null) {
                extraHeaders["If-Range"] = metaETag
            } else if (!metaLastModified.isNullOrBlank()) {
                extraHeaders["If-Range"] = metaLastModified
            }

            val conn = openConfiguredConnection(url, request.headers, extraHeaders)
            control.registerConnection(conn)
            var permitReleased = false
            try {
                conn.connect()
                val status = conn.responseCode
                if (status == HttpURLConnection.HTTP_OK || status == 412 || status == 416) {
                    throw RemoteMutationException("Chunk ${chunk.index} received HTTP $status")
                }
                if (status == HttpURLConnection.HTTP_PARTIAL) {
                    val cr = CacheCryptoUtils.parseContentRange(conn.getHeaderField("Content-Range"))
                    if (cr != null && cr.total != meta.totalBytes) {
                        throw RemoteMutationException(
                            "Remote totalBytes changed from ${meta.totalBytes} to ${cr.total}",
                        )
                    }
                    val respETag = conn.getHeaderField("ETag")
                    if (
                        CacheCryptoUtils.isStrongETag(metaETag) &&
                        CacheCryptoUtils.isStrongETag(respETag) &&
                        respETag != metaETag
                    ) {
                        throw RemoteMutationException("Remote strong ETag changed")
                    }
                    streamConnectionIntoChunk(conn, chunk, channel, control, onBytesWritten, onCheckpoint)
                    if (chunk.isComplete()) {
                        return
                    }
                    if (control.isStopped()) return
                    throw IllegalStateException("Chunk ${chunk.index} ended prematurely")
                }

                if (CacheCryptoUtils.isRecoverableHttpStatus(status) && attempt < config.maxChunkRetries) {
                    val delay =
                        (config.chunkRetryDelayMs * (1L shl attempt.coerceAtMost(10))).coerceAtMost(10000L)
                    attempt++
                    control.unregisterConnection(conn)
                    conn.disconnect()
                    connectionLimiter.release()
                    permitReleased = true
                    sleepInterruptible(delay, control)
                    continue
                }
                throw FlutterError("HTTP_ERROR", "Chunk ${chunk.index} failed with HTTP $status", status.toLong())
            } catch (m: RemoteMutationException) {
                throw m
            } catch (err: Throwable) {
                if (control.isStopped()) throw err
                if (attempt < config.maxChunkRetries && err !is FlutterError) {
                    val delay =
                        (config.chunkRetryDelayMs * (1L shl attempt.coerceAtMost(10))).coerceAtMost(10000L)
                    attempt++
                    if (!permitReleased) {
                        control.unregisterConnection(conn)
                        try {
                            conn.disconnect()
                        } catch (_: Throwable) {
                        }
                        connectionLimiter.release()
                        permitReleased = true
                    }
                    sleepInterruptible(delay, control)
                    continue
                }
                throw err
            } finally {
                if (!permitReleased) {
                    control.unregisterConnection(conn)
                    try {
                        conn.disconnect()
                    } catch (_: Throwable) {
                    }
                    connectionLimiter.release()
                }
            }
        }
    }

    private fun streamConnectionIntoChunk(
        conn: HttpURLConnection,
        chunk: ChunkMeta,
        channel: FileChannel,
        control: DownloadControl,
        onBytesWritten: (Long) -> Unit,
        onCheckpoint: (Boolean) -> Unit,
    ) {
        val buffer = ByteArray(64 * 1024)
        var sinceLastMetaFlush = 0L
        conn.inputStream.use { input ->
            while (!chunk.isComplete()) {
                if (control.isStopped()) return
                val remaining =
                    (chunk.length - chunk.downloaded).coerceAtMost(buffer.size.toLong()).toInt()
                if (remaining <= 0) break
                val read = input.read(buffer, 0, remaining)
                if (read == -1) break
                if (read > 0) {
                    val writeOffset = chunk.start + chunk.downloaded
                    val bb = ByteBuffer.wrap(buffer, 0, read)
                    var pos = writeOffset
                    while (bb.hasRemaining()) {
                        val written = channel.write(bb, pos)
                        pos += written
                    }
                    chunk.downloaded += read.toLong()
                    sinceLastMetaFlush += read.toLong()
                    onBytesWritten(read.toLong())
                    if (sinceLastMetaFlush >= 512L * 1024L) {
                        sinceLastMetaFlush = 0L
                        onCheckpoint(false)
                    }
                }
            }
        }
    }

    private fun executeSingleStreamDownload(
        key: String,
        url: String,
        request: WireCacheRequest,
        existing: CacheRecord?,
        control: DownloadControl,
        startMs: Long,
        ttlOverride: Long?,
        checksumAlgorithm: String,
        expectedChecksum: String?,
    ): WireCacheFetchResult {
        val extraHeaders = LinkedHashMap<String, String>()
        if (config.respectHttpCacheHeaders && existing != null) {
            val existingETag = existing.eTag
            val existingLastModified = existing.lastModified
            if (!existingETag.isNullOrBlank()) extraHeaders["If-None-Match"] = existingETag
            if (!existingLastModified.isNullOrBlank()) extraHeaders["If-Modified-Since"] = existingLastModified
        }
        if (!connectionLimiter.acquire(control)) {
            throw FlutterError(if (control.paused.get()) "PAUSED" else "CANCELED", "Stopped", null)
        }
        val conn = openConfiguredConnection(url, request.headers, extraHeaders)
        control.registerConnection(conn)
        try {
            if (control.isStopped()) {
                throw FlutterError(if (control.paused.get()) "PAUSED" else "CANCELED", "Stopped", null)
            }
            conn.connect()
            val statusCode = conn.responseCode
            if (statusCode == HttpURLConnection.HTTP_NOT_MODIFIED && existing != null) {
                return handle304Revalidated(key, url, request, existing, conn, startMs, ttlOverride)
            }
            if (statusCode !in 200..299) {
                throw FlutterError("HTTP_ERROR", "HTTP $statusCode for $url", statusCode.toLong())
            }
            return streamSingleConnectionToCache(
                key, url, request, conn, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum, statusCode,
            )
        } finally {
            control.unregisterConnection(conn)
            try {
                conn.disconnect()
            } catch (_: Throwable) {
            }
            connectionLimiter.release()
        }
    }

    private fun streamSingleConnectionToCache(
        key: String,
        url: String,
        request: WireCacheRequest,
        conn: HttpURLConnection,
        control: DownloadControl,
        startMs: Long,
        ttlOverride: Long?,
        checksumAlgorithm: String,
        expectedChecksum: String?,
        statusCode: Int,
        expectedTotalOverride: Long? = null,
    ): WireCacheFetchResult {
        val totalBytes = expectedTotalOverride ?: conn.contentLengthLong
        val contentType = conn.contentType?.substringBefore(';')?.trim()
        val cacheDir = storage.getCacheRootDir()
        val workingTempFile = File(cacheDir, "$key.${System.nanoTime()}.tmp")
        val speedTracker = SpeedTracker(0L)
        var bytesReceived = 0L
        var lastProgressEmitMs = 0L

        try {
            conn.inputStream.use { input ->
                FileOutputStream(workingTempFile).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var read = input.read(buffer)
                    while (read != -1) {
                        if (control.isStopped()) {
                            throw FlutterError(
                                if (control.paused.get()) "PAUSED" else "CANCELED",
                                "Download stopped for $key",
                                null,
                            )
                        }
                        output.write(buffer, 0, read)
                        bytesReceived += read
                        val nowMs = System.currentTimeMillis()
                        if (nowMs - lastProgressEmitMs >= 50L || bytesReceived == totalBytes) {
                            lastProgressEmitMs = nowMs
                            progressEmitter.emit(
                                key = key,
                                url = url,
                                state = WireCacheTransferState.IN_PROGRESS,
                                bytesReceived = bytesReceived,
                                totalBytes = totalBytes,
                                filePath = null,
                                errorMessage = null,
                                speedBytesPerSecond = speedTracker.sample(bytesReceived),
                                activeThreads = 1L,
                                completedChunks = 0L,
                                totalChunks = 1L,
                                isChunked = false,
                                isResumed = false,
                            )
                        }
                        read = input.read(buffer)
                    }
                    output.flush()
                }
            }
            return commitDownloadedFile(
                key = key,
                url = url,
                request = request,
                tempFile = workingTempFile,
                statusCode = statusCode,
                contentType = contentType,
                eTag = conn.getHeaderField("ETag"),
                lastModified = conn.getHeaderField("Last-Modified"),
                cacheControl = conn.getHeaderField("Cache-Control"),
                startMs = startMs,
                ttlOverride = ttlOverride,
                checksumAlgorithm = checksumAlgorithm,
                expectedChecksum = expectedChecksum,
                usedChunked = false,
                resumedFromPartial = false,
                chunkCount = 1,
                threadsUsed = 1,
            )
        } catch (t: Throwable) {
            workingTempFile.delete()
            throw t
        }
    }

    private fun handle304Revalidated(
        key: String,
        url: String,
        request: WireCacheRequest,
        existing: CacheRecord,
        conn: HttpURLConnection,
        startMs: Long,
        ttlOverride: Long?,
    ): WireCacheFetchResult {
        val now = System.currentTimeMillis()
        val ttlSec = ttlOverride
            ?: CacheCryptoUtils.parseMaxAgeSeconds(conn.getHeaderField("Cache-Control"))
            ?: config.defaultTtlSeconds
        val wireEntry = storage.updateAfter304(
            key = key,
            existing = existing,
            now = now,
            ttlSec = ttlSec,
            newETag = conn.getHeaderField("ETag"),
            newLastModified = conn.getHeaderField("Last-Modified"),
            tag = request.tag,
            pinned = request.pinned,
        )
        progressEmitter.emit(
            key = key,
            url = url,
            state = WireCacheTransferState.CACHE_HIT,
            bytesReceived = wireEntry.sizeBytes,
            totalBytes = wireEntry.sizeBytes,
            filePath = wireEntry.filePath,
            errorMessage = null,
            speedBytesPerSecond = 0L,
            activeThreads = 0L,
            completedChunks = 1L,
            totalChunks = 1L,
            isChunked = false,
            isResumed = false,
        )
        return WireCacheFetchResult(
            entry = wireEntry,
            source = WireCacheResultSource.REVALIDATED,
            httpStatusCode = 304L,
            elapsedMs = System.currentTimeMillis() - startMs,
            usedChunkedDownload = false,
            resumedFromPartial = false,
            chunkCount = 1L,
            threadsUsed = 1L,
        )
    }

    private fun commitDownloadedFile(
        key: String,
        url: String,
        request: WireCacheRequest,
        tempFile: File,
        statusCode: Int,
        contentType: String?,
        eTag: String?,
        lastModified: String?,
        cacheControl: String?,
        startMs: Long,
        ttlOverride: Long?,
        checksumAlgorithm: String,
        expectedChecksum: String?,
        usedChunked: Boolean,
        resumedFromPartial: Boolean,
        chunkCount: Int,
        threadsUsed: Int,
    ): WireCacheFetchResult {
        var computedHash: String? = null
        if (checksumAlgorithm != "none") {
            computedHash = CacheCryptoUtils.computeFileHash(tempFile, checksumAlgorithm)
            if (!expectedChecksum.isNullOrEmpty() && computedHash.lowercase() != expectedChecksum) {
                tempFile.delete()
                storage.deletePartialFiles(key)
                throw FlutterError(
                    "CHECKSUM_MISMATCH",
                    "Checksum mismatch: expected $expectedChecksum, got $computedHash",
                    null,
                )
            }
        }

        val resolvedExt = CacheCryptoUtils.inferExtension(url, contentType, request.fileExtension)
        val finalFile = File(storage.getCacheRootDir(), "$key.$resolvedExt")
        if (finalFile.exists()) {
            finalFile.delete()
        }
        if (!tempFile.renameTo(finalFile)) {
            tempFile.copyTo(finalFile, overwrite = true)
            tempFile.delete()
        }

        val now = System.currentTimeMillis()
        val ttlSec = ttlOverride
            ?: (if (config.respectHttpCacheHeaders) CacheCryptoUtils.parseMaxAgeSeconds(cacheControl) else null)
            ?: config.defaultTtlSeconds

        val record = CacheRecord(
            key = key,
            url = url,
            filePath = finalFile.absolutePath,
            sizeBytes = finalFile.length(),
            createdAtMs = now,
            lastAccessedAtMs = now,
            expiresAtMs = now + ttlSec * 1000L,
            hitCount = 1L,
            tag = request.tag,
            mimeType = contentType ?: "application/octet-stream",
            eTag = eTag,
            lastModified = lastModified,
            checksum = computedHash,
            checksumAlgorithm = checksumAlgorithm,
            pinned = request.pinned,
        )

        val wireEntry = storage.putRecord(record, immediatePersist = true)

        progressEmitter.emit(
            key = key,
            url = url,
            state = WireCacheTransferState.COMPLETED,
            bytesReceived = wireEntry.sizeBytes,
            totalBytes = wireEntry.sizeBytes,
            filePath = wireEntry.filePath,
            errorMessage = null,
            speedBytesPerSecond = 0L,
            activeThreads = 0L,
            completedChunks = chunkCount.toLong(),
            totalChunks = chunkCount.toLong(),
            isChunked = usedChunked,
            isResumed = resumedFromPartial,
        )
        return WireCacheFetchResult(
            entry = wireEntry,
            source = WireCacheResultSource.NETWORK_DOWNLOAD,
            httpStatusCode = statusCode.toLong(),
            elapsedMs = System.currentTimeMillis() - startMs,
            usedChunkedDownload = usedChunked,
            resumedFromPartial = resumedFromPartial,
            chunkCount = chunkCount.toLong(),
            threadsUsed = threadsUsed.toLong(),
        )
    }

    companion object {
        /**
         * 基于首片结束偏移与文件总字节数，规划包含 Chunk 0 在内的全部分片区间。
         *
         * Plans all chunk byte ranges (including Chunk 0) given [firstEnd], [totalBytes], [threads],
         * and [targetChunkSize].
         */
        internal fun planRemainingChunks(
            firstEnd: Long,
            totalBytes: Long,
            threads: Int,
            targetChunkSize: Long,
        ): List<ChunkMeta> {
            val chunks = mutableListOf(ChunkMeta(index = 0, start = 0L, end = firstEnd, downloaded = 0L))
            val remStart = firstEnd + 1L
            val remBytes = totalBytes - remStart
            if (remBytes <= 0L) return chunks

            var effectiveChunkSize = targetChunkSize.coerceAtLeast(64L * 1024L)
            val remainingWorkers = (threads - 1).coerceAtLeast(1)
            val chunksAtConfig = (remBytes + effectiveChunkSize - 1L) / effectiveChunkSize
            if (chunksAtConfig < remainingWorkers) {
                effectiveChunkSize = ((remBytes + remainingWorkers - 1L) / remainingWorkers)
                    .coerceAtLeast(64L * 1024L)
            }

            var cursor = remStart
            var idx = 1
            while (cursor < totalBytes) {
                val end = (cursor + effectiveChunkSize - 1L).coerceAtMost(totalBytes - 1L)
                chunks.add(ChunkMeta(index = idx, start = cursor, end = end, downloaded = 0L))
                cursor = end + 1L
                idx++
            }
            return chunks
        }
    }
}
