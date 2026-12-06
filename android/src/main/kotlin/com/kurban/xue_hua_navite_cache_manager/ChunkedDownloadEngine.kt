package com.kurban.xue_hua_navite_cache_manager

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URI
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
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
 * `If-Range` 远端变更检测自动重启、安全跨协议重定向以及无锁毫秒级暂停/取消。
 *
 * Supports request coalescing, interruptible global connection limiting via [ConnectionPermitLimiter],
 * zero-copy positional writes via `FileChannel`, automatic Chunk 0 mid-stream retry,
 * `If-Range` remote mutation recovery, safe cross-scheme redirects, and lock-free pause/cancel.
 */
internal class ChunkedDownloadEngine(
    private val config: CacheConfig,
    private val storage: CacheStorageIndex,
    private val progressEmitter: ProgressEmitter,
) {
    private val poolLock = Any()

    /** 文件级下载调度线程池（受 `maxConcurrentDownloads` 限制）/ File-level download scheduler pool. */
    @Volatile
    private var downloadExecutor: ThreadPoolExecutor = newDownloadExecutor(config.maxConcurrentDownloads)

    /** 独立分片工作线程池，避免与父任务共用 `downloadExecutor` 导致饥饿死锁 / Dedicated chunk worker pool. */
    @Volatile
    private var chunkExecutor: ExecutorService = newChunkExecutor()

    /** 支持平滑调优与暂停/取消唤醒的全局连接许可控制器 / Global interruptible connection permit limiter. */
    internal val connectionLimiter = ConnectionPermitLimiter(config.maxTotalDownloadConnections)

    private val inFlightDownloads = ConcurrentHashMap<String, InFlightDownload>()

    /**
     * 确保下载与分片工作线程池处于运行状态（支持引擎分离后重新绑定）。
     *
     * Ensures download and chunk worker pools are active (supporting FlutterEngine re-attachment).
     */
    fun ensureStarted() {
        synchronized(poolLock) {
            if (downloadExecutor.isShutdown) {
                downloadExecutor = newDownloadExecutor(config.maxConcurrentDownloads)
            }
            if (chunkExecutor.isShutdown) {
                chunkExecutor = newChunkExecutor()
            }
        }
    }

    /** 判断指定缓存键或磁盘文件名主干当前是否处于活跃下载状态 / Returns whether [key] or stem is active. */
    fun isKeyActive(key: String): Boolean {
        if (inFlightDownloads.containsKey(key)) return true
        return inFlightDownloads.keys.any { CacheCryptoUtils.safeFileStem(it) == key }
    }

    /**
     * 动态调整文件级下载线程池大小（加锁同步防止并发 resize 触发异常）。
     *
     * Dynamically resizes the file-level download thread pool under [poolLock].
     */
    fun resizeDownloadPool(newConcurrency: Int) {
        val size = newConcurrency.coerceAtLeast(1)
        synchronized(poolLock) {
            if (downloadExecutor.isShutdown) return
            if (size > downloadExecutor.maximumPoolSize) {
                downloadExecutor.maximumPoolSize = size
                downloadExecutor.corePoolSize = size
            } else {
                downloadExecutor.corePoolSize = size
                downloadExecutor.maximumPoolSize = size
            }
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
        val direct = inFlightDownloads[keyOrUrl]?.control
        if (direct != null) {
            direct.deletePartialOnCancel.set(deletePartial)
            direct.canceled.set(true)
            direct.paused.set(false)
            direct.disconnectAll()
            connectionLimiter.notifyWaiters()
            return true
        }
        val shaKey = CacheCryptoUtils.computeSha256String(keyOrUrl.toByteArray(Charsets.UTF_8))
        val bySha = inFlightDownloads[shaKey]?.control
        if (bySha != null) {
            bySha.deletePartialOnCancel.set(deletePartial)
            bySha.canceled.set(true)
            bySha.paused.set(false)
            bySha.disconnectAll()
            connectionLimiter.notifyWaiters()
            return true
        }
        if (deletePartial && storage.getCacheRootPathOrEmpty().isNotEmpty()) {
            val executor = chunkExecutor
            if (!executor.isShutdown) {
                try {
                    executor.execute {
                        if (!isKeyActive(keyOrUrl)) {
                            storage.deletePartialFiles(keyOrUrl)
                        }
                        if (!isKeyActive(shaKey)) {
                            storage.deletePartialFiles(shaKey)
                        }
                    }
                } catch (_: RejectedExecutionException) {
                }
            }
        }
        return false
    }

    /**
     * 同步触发暂停指定下载任务并立即断开活跃连接、唤醒等待许可的线程（已取消任务将被忽略）。
     *
     * Synchronously pauses an active download, disconnects active sockets, and wakes waiting permit acquirers.
     *
     * @param keyOrUrl 缓存键或原始 URL / Cache key or original URL.
     * @return 若找到活跃任务则返回 `true` / `true` if an active download was found.
     */
    fun pauseDownload(keyOrUrl: String): Boolean {
        val direct = inFlightDownloads[keyOrUrl]?.control
        if (direct != null) {
            if (direct.canceled.get()) return false
            direct.paused.set(true)
            direct.disconnectAll()
            connectionLimiter.notifyWaiters()
            return true
        }
        val shaKey = CacheCryptoUtils.computeSha256String(keyOrUrl.toByteArray(Charsets.UTF_8))
        val bySha = inFlightDownloads[shaKey]?.control
        if (bySha != null) {
            if (bySha.canceled.get()) return false
            bySha.paused.set(true)
            bySha.disconnectAll()
            connectionLimiter.notifyWaiters()
            return true
        }
        return false
    }

    /**
     * 提交合并下载请求：相同缓存键的并发请求共享同一底层下载任务；若已有任务正在停止则等待其结束后重启。
     *
     * Submits a coalesced download request so concurrent callers for the same key share one transfer,
     * while awaiting completion of any stopping task before launching a fresh download.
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
            if (!existing.control.isStopped()) {
                return existing.future
            }
            return existing.future.handle { _, _ -> Unit }.thenCompose {
                downloadCoalesced(request)
            }
        }
        ensureStarted()
        try {
            downloadExecutor.execute {
                var value: WireCacheFetchResult? = null
                var error: Throwable? = null
                try {
                    if (created.control.canceled.get()) {
                        if (created.control.deletePartialOnCancel.get()) {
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
                    if (created.control.paused.get()) {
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
                    value = executeDownloadRequest(request, created.control)
                } catch (t: Throwable) {
                    error = t
                } finally {
                    inFlightDownloads.remove(key, created)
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
            created.future.completeExceptionally(e)
        }
        return created.future
    }

    /** 关闭所有下载与分片工作线程池 / Shuts down download and chunk worker thread pools. */
    fun shutdown() {
        for (flight in inFlightDownloads.values) {
            flight.control.canceled.set(true)
            flight.control.paused.set(false)
            flight.control.disconnectAll()
        }
        connectionLimiter.notifyWaiters()
        synchronized(poolLock) {
            downloadExecutor.shutdownNow()
            chunkExecutor.shutdownNow()
        }
    }

    private fun openConfiguredConnectionWithRedirects(
        initialUrl: String,
        requestHeaders: Map<String, String>,
        extraHeaders: Map<String, String>,
        control: DownloadControl,
    ): HttpURLConnection {
        var currentUrl = initialUrl
        var stripAuth = false
        val originUri = try {
            URI.create(initialUrl)
        } catch (_: Exception) {
            null
        }

        for (hop in 0..MAX_REDIRECT_HOPS) {
            if (control.isStopped()) {
                throw FlutterError(if (control.canceled.get()) "CANCELED" else "PAUSED", "Stopped", null)
            }
            val currentUri = URI.create(currentUrl)
            val conn = (currentUri.toURL().openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = config.connectTimeoutMs
                readTimeout = config.readTimeoutMs
                instanceFollowRedirects = false
            }

            val merged = LinkedHashMap<String, String>()
            fun putCaseInsensitive(k: String, v: String, force: Boolean) {
                val existingKey = merged.keys.firstOrNull { it.equals(k, ignoreCase = true) }
                if (existingKey != null) {
                    if (force) {
                        merged.remove(existingKey)
                        merged[k] = v
                    }
                } else {
                    merged[k] = v
                }
            }

            for ((k, v) in config.defaultHeaders) {
                putCaseInsensitive(k, v, force = true)
            }
            for ((k, v) in requestHeaders) {
                putCaseInsensitive(k, v, force = true)
            }
            for ((k, v) in extraHeaders) {
                val isForced = k.equals("Range", ignoreCase = true) ||
                    k.equals("If-Range", ignoreCase = true) ||
                    k.equals("Accept-Encoding", ignoreCase = true)
                putCaseInsensitive(k, v, force = isForced)
            }
            if (stripAuth) {
                val authKeys = merged.keys.filter {
                    it.equals("Authorization", ignoreCase = true) || it.equals("Cookie", ignoreCase = true)
                }
                for (ak in authKeys) merged.remove(ak)
            }
            for ((k, v) in merged) {
                conn.setRequestProperty(k, v)
            }

            control.registerConnection(conn)
            try {
                conn.connect()
                val status = conn.responseCode
                if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
                    val location = conn.getHeaderField("Location")
                    if (location.isNullOrBlank()) {
                        return conn
                    }
                    if (hop >= MAX_REDIRECT_HOPS) {
                        control.unregisterConnection(conn)
                        conn.disconnect()
                        throw FlutterError("HTTP_ERROR", "Too many redirects for $initialUrl", status.toLong())
                    }
                    val nextUri = currentUri.resolve(location.trim())
                    val nextScheme = nextUri.scheme?.lowercase()
                    if (nextScheme != "http" && nextScheme != "https") {
                        control.unregisterConnection(conn)
                        conn.disconnect()
                        throw FlutterError("HTTP_ERROR", "Unsupported redirect scheme: $nextScheme", status.toLong())
                    }
                    if (
                        originUri != null &&
                        (
                            !originUri.scheme.equals(nextUri.scheme, ignoreCase = true) ||
                                !originUri.host.equals(nextUri.host, ignoreCase = true) ||
                                originUri.port != nextUri.port
                            )
                    ) {
                        stripAuth = true
                    }
                    control.unregisterConnection(conn)
                    conn.disconnect()
                    currentUrl = nextUri.toString()
                    continue
                }
                return conn
            } catch (t: Throwable) {
                control.unregisterConnection(conn)
                try {
                    conn.disconnect()
                } catch (_: Throwable) {
                }
                throw t
            }
        }
        throw FlutterError("HTTP_ERROR", "Too many redirects for $initialUrl", null)
    }

    private fun sleepInterruptible(
        delayMs: Long,
        control: DownloadControl,
        shouldStop: () -> Boolean = { control.isStopped() },
    ) {
        if (delayMs <= 0L) return
        var remaining = delayMs
        while (remaining > 0L && !control.isStopped() && !shouldStop()) {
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
            val isCanceled = control.canceled.get() || (t is FlutterError && t.code == "CANCELED")
            val isPaused = !isCanceled && (control.paused.get() || (t is FlutterError && t.code == "PAUSED"))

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
            if (!effectiveEnableResumable) {
                storage.deletePartialFiles(key)
            }
            val isChecksumMismatch = t is FlutterError && t.code == "CHECKSUM_MISMATCH"
            if (
                !isChecksumMismatch &&
                fallbackToCacheOnError &&
                existingRecord != null &&
                File(existingRecord.filePath).exists()
            ) {
                val fallbackWire = existingRecord.toWire()
                progressEmitter.emit(
                    key = key,
                    url = url,
                    state = WireCacheTransferState.CACHE_HIT,
                    bytesReceived = fallbackWire.sizeBytes,
                    totalBytes = fallbackWire.sizeBytes,
                    filePath = fallbackWire.filePath,
                    errorMessage = null,
                    speedBytesPerSecond = 0L,
                    activeThreads = 0L,
                    completedChunks = 1L,
                    totalChunks = 1L,
                    isChunked = false,
                    isResumed = false,
                )
                return WireCacheFetchResult(
                    entry = fallbackWire,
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
            throw FlutterError(if (control.canceled.get()) "CANCELED" else "PAUSED", "Stopped", null)
        }
        var permitReleased = false
        var conn: HttpURLConnection? = null
        try {
            conn = openConfiguredConnectionWithRedirects(url, request.headers, extraHeaders, control)
            val activeConn = conn
            val statusCode = activeConn.responseCode

            if (statusCode == HttpURLConnection.HTTP_NOT_MODIFIED && existing != null) {
                val revalidated = handle304Revalidated(key, url, request, existing, activeConn, startMs, ttlOverride)
                if (revalidated != null) {
                    return revalidated
                }
                control.unregisterConnection(activeConn)
                activeConn.disconnect()
                conn = null
                connectionLimiter.release()
                permitReleased = true
                return executeSingleStreamDownload(
                    key, url, request, null, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum,
                )
            }

            if (statusCode == 416) {
                val cr = activeConn.getHeaderField("Content-Range")
                if (CacheCryptoUtils.isZeroLengthContentRange(cr)) {
                    val stem = CacheCryptoUtils.safeFileStem(key)
                    val tempFile = File(storage.getCacheRootDir(), "$stem.${System.nanoTime()}.tmp")
                    tempFile.writeBytes(ByteArray(0))
                    return commitDownloadedFile(
                        key = key,
                        url = url,
                        request = request,
                        tempFile = tempFile,
                        statusCode = 200,
                        contentType = activeConn.contentType?.substringBefore(';')?.trim(),
                        eTag = activeConn.getHeaderField("ETag"),
                        lastModified = activeConn.getHeaderField("Last-Modified"),
                        cacheControl = activeConn.getHeaderField("Cache-Control"),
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
                control.unregisterConnection(activeConn)
                activeConn.disconnect()
                conn = null
                connectionLimiter.release()
                permitReleased = true
                return executeSingleStreamDownload(
                    key, url, request, existing, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum,
                )
            }

            if (statusCode == HttpURLConnection.HTTP_OK) {
                return streamSingleConnectionToCache(
                    key, url, request, activeConn, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum, 200,
                )
            }

            if (statusCode == HttpURLConnection.HTTP_PARTIAL) {
                val contentEncoding = activeConn.getHeaderField("Content-Encoding")
                val rangeInfo = CacheCryptoUtils.parseContentRange(activeConn.getHeaderField("Content-Range"))
                if (
                    rangeInfo == null ||
                    rangeInfo.start != 0L ||
                    (!contentEncoding.isNullOrBlank() && !contentEncoding.equals("identity", ignoreCase = true))
                ) {
                    control.unregisterConnection(activeConn)
                    activeConn.disconnect()
                    conn = null
                    connectionLimiter.release()
                    permitReleased = true
                    return executeSingleStreamDownload(
                        key, url, request, existing, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum,
                    )
                }

                if (rangeInfo.end + 1L >= rangeInfo.total) {
                    return streamSingleConnectionToCache(
                        key = key,
                        url = url,
                        request = request,
                        conn = activeConn,
                        control = control,
                        startMs = startMs,
                        ttlOverride = ttlOverride,
                        checksumAlgorithm = checksumAlgorithm,
                        expectedChecksum = expectedChecksum,
                        statusCode = 206,
                        expectedTotalOverride = rangeInfo.total,
                    )
                }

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
                    contentType = activeConn.contentType?.substringBefore(';')?.trim(),
                    eTag = activeConn.getHeaderField("ETag"),
                    lastModified = activeConn.getHeaderField("Last-Modified"),
                    cacheControl = activeConn.getHeaderField("Cache-Control"),
                    updatedAtMs = now,
                    expiresAtMs = now + config.incompleteDownloadTtlSeconds * 1000L,
                    chunks = chunks,
                )
                storage.writePartialMetaAtomic(meta)

                // Hand off `activeConn` and its connection permit to executeChunkedDownload
                permitReleased = true
                conn = null
                return executeChunkedDownload(
                    key = key,
                    url = url,
                    request = request,
                    meta = meta,
                    partialFile = partialFile,
                    firstChunkConn = activeConn,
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
                conn?.let {
                    control.unregisterConnection(it)
                    try {
                        it.disconnect()
                    } catch (_: Throwable) {
                    }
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
        var firstConnHandled = firstChunkConn == null
        fun cleanupFirstConnIfNeeded() {
            if (!firstConnHandled && firstChunkConn != null) {
                firstConnHandled = true
                control.unregisterConnection(firstChunkConn)
                try {
                    firstChunkConn.disconnect()
                } catch (_: Throwable) {
                }
                connectionLimiter.release()
            }
        }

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

        try {
            val raf = RandomAccessFile(partialFile, "rw")
            val channel = raf.channel
            val workerFutures = mutableListOf<Future<*>>()
            try {
                val extraWorkerCount = if (firstChunkConn != null) {
                    (threads - 1).coerceAtMost(queue.size).coerceAtLeast(0)
                } else {
                    threads.coerceAtMost(queue.size).coerceAtLeast(0)
                }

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
                                shouldStop = { control.isStopped() || fatalError.get() != null },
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

                for (i in 0 until extraWorkerCount) {
                    try {
                        workerFutures.add(chunkExecutor.submit { runWorkerLoop() })
                    } catch (e: RejectedExecutionException) {
                        fatalError.compareAndSet(null, e)
                        control.disconnectAll()
                        connectionLimiter.notifyWaiters()
                        break
                    }
                }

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
                            shouldStop = { control.isStopped() || fatalError.get() != null },
                            onBytesWritten = { delta ->
                                bytesReceived.addAndGet(delta)
                                emitChunkProgress(false)
                            },
                            onCheckpoint = { force -> persistMetaThrottled(force) },
                        )
                    } catch (err: Throwable) {
                        probeErr = err
                    } finally {
                        cleanupFirstConnIfNeeded()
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
                                shouldStop = { control.isStopped() || fatalError.get() != null },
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

                    if (!control.isStopped() && fatalError.get() == null) {
                        runWorkerLoop()
                    }
                }
            } finally {
                cleanupFirstConnIfNeeded()
                for (f in workerFutures) {
                    try {
                        f.get()
                    } catch (_: Throwable) {
                    }
                }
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
        } finally {
            cleanupFirstConnIfNeeded()
        }

        if (control.isStopped()) {
            throw FlutterError(if (control.canceled.get()) "CANCELED" else "PAUSED", "Stopped", null)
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
        storage.deletePartialFiles(key)
        return result
    }

    private fun downloadChunkWithRetry(
        url: String,
        request: WireCacheRequest,
        meta: PartialDownloadMeta,
        chunk: ChunkMeta,
        channel: FileChannel,
        control: DownloadControl,
        shouldStop: () -> Boolean,
        onBytesWritten: (Long) -> Unit,
        onCheckpoint: (Boolean) -> Unit,
    ) {
        var attempt = 0
        while (!chunk.isComplete()) {
            if (control.isStopped() || shouldStop()) return
            if (!connectionLimiter.acquire(control, shouldStop)) return
            var permitReleased = false
            var conn: HttpURLConnection? = null
            try {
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

                conn = openConfiguredConnectionWithRedirects(url, request.headers, extraHeaders, control)
                val activeConn = conn
                val status = activeConn.responseCode
                if (status == HttpURLConnection.HTTP_OK || status == 412 || status == 416) {
                    throw RemoteMutationException("Chunk ${chunk.index} received HTTP $status")
                }
                if (status == HttpURLConnection.HTTP_PARTIAL) {
                    val contentEncoding = activeConn.getHeaderField("Content-Encoding")
                    if (!contentEncoding.isNullOrBlank() && !contentEncoding.equals("identity", ignoreCase = true)) {
                        throw RemoteMutationException("Unexpected Content-Encoding on 206: $contentEncoding")
                    }
                    val cr = CacheCryptoUtils.parseContentRange(activeConn.getHeaderField("Content-Range"))
                    if (cr == null || cr.start != rangeStart || cr.end < rangeStart || cr.total != meta.totalBytes) {
                        throw RemoteMutationException(
                            "Content-Range mismatch for chunk ${chunk.index}: expected start=$rangeStart total=${meta.totalBytes}",
                        )
                    }
                    val respETag = activeConn.getHeaderField("ETag")
                    if (!metaETag.isNullOrBlank() && !respETag.isNullOrBlank() && respETag != metaETag) {
                        throw RemoteMutationException("Remote ETag changed")
                    }
                    val respLastModified = activeConn.getHeaderField("Last-Modified")
                    if (
                        !metaLastModified.isNullOrBlank() &&
                        !respLastModified.isNullOrBlank() &&
                        respLastModified != metaLastModified
                    ) {
                        throw RemoteMutationException("Remote Last-Modified changed")
                    }
                    streamConnectionIntoChunk(activeConn, chunk, channel, control, shouldStop, onBytesWritten, onCheckpoint)
                    if (chunk.isComplete()) {
                        return
                    }
                    if (control.isStopped() || shouldStop()) return
                    throw IllegalStateException("Chunk ${chunk.index} ended prematurely")
                }

                if (CacheCryptoUtils.isRecoverableHttpStatus(status) && attempt < config.maxChunkRetries) {
                    val delay =
                        (config.chunkRetryDelayMs * (1L shl attempt.coerceAtMost(10))).coerceAtMost(10000L)
                    attempt++
                    control.unregisterConnection(activeConn)
                    activeConn.disconnect()
                    conn = null
                    connectionLimiter.release()
                    permitReleased = true
                    sleepInterruptible(delay, control, shouldStop)
                    continue
                }
                throw FlutterError("HTTP_ERROR", "Chunk ${chunk.index} failed with HTTP $status", status.toLong())
            } catch (m: RemoteMutationException) {
                throw m
            } catch (err: Throwable) {
                if (control.isStopped() || shouldStop()) throw err
                if (attempt < config.maxChunkRetries && err !is FlutterError) {
                    val delay =
                        (config.chunkRetryDelayMs * (1L shl attempt.coerceAtMost(10))).coerceAtMost(10000L)
                    attempt++
                    if (!permitReleased) {
                        conn?.let {
                            control.unregisterConnection(it)
                            try {
                                it.disconnect()
                            } catch (_: Throwable) {
                            }
                        }
                        conn = null
                        connectionLimiter.release()
                        permitReleased = true
                    }
                    sleepInterruptible(delay, control, shouldStop)
                    continue
                }
                throw err
            } finally {
                if (!permitReleased) {
                    conn?.let {
                        control.unregisterConnection(it)
                        try {
                            it.disconnect()
                        } catch (_: Throwable) {
                        }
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
        shouldStop: () -> Boolean,
        onBytesWritten: (Long) -> Unit,
        onCheckpoint: (Boolean) -> Unit,
    ) {
        val buffer = ByteArray(64 * 1024)
        var sinceLastMetaFlush = 0L
        conn.inputStream.use { input ->
            while (!chunk.isComplete()) {
                if (control.isStopped() || shouldStop()) return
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
            throw FlutterError(if (control.canceled.get()) "CANCELED" else "PAUSED", "Stopped", null)
        }
        var permitReleased = false
        var conn: HttpURLConnection? = null
        try {
            conn = openConfiguredConnectionWithRedirects(url, request.headers, extraHeaders, control)
            val activeConn = conn
            val statusCode = activeConn.responseCode
            if (statusCode == HttpURLConnection.HTTP_NOT_MODIFIED && existing != null) {
                val revalidated = handle304Revalidated(key, url, request, existing, activeConn, startMs, ttlOverride)
                if (revalidated != null) {
                    return revalidated
                }
                control.unregisterConnection(activeConn)
                activeConn.disconnect()
                conn = null
                connectionLimiter.release()
                permitReleased = true
                return executeSingleStreamDownload(
                    key, url, request, null, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum,
                )
            }
            if (statusCode !in 200..299) {
                throw FlutterError("HTTP_ERROR", "HTTP $statusCode for $url", statusCode.toLong())
            }
            return streamSingleConnectionToCache(
                key, url, request, activeConn, control, startMs, ttlOverride, checksumAlgorithm, expectedChecksum, statusCode,
            )
        } finally {
            if (!permitReleased) {
                conn?.let {
                    control.unregisterConnection(it)
                    try {
                        it.disconnect()
                    } catch (_: Throwable) {
                    }
                }
                connectionLimiter.release()
            }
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
        val stem = CacheCryptoUtils.safeFileStem(key)
        val workingTempFile = File(cacheDir, "$stem.${System.nanoTime()}.tmp")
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
                                if (control.canceled.get()) "CANCELED" else "PAUSED",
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
            if (totalBytes >= 0L && bytesReceived != totalBytes) {
                throw IOException("Truncated response for $url: expected $totalBytes bytes, got $bytesReceived")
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
    ): WireCacheFetchResult? {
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
        ) ?: return null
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
        val stem = CacheCryptoUtils.safeFileStem(key)
        val finalFile = File(storage.getCacheRootDir(), "$stem.$resolvedExt")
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
        private const val MAX_REDIRECT_HOPS = 5

        private fun newDownloadExecutor(concurrency: Int): ThreadPoolExecutor {
            val size = concurrency.coerceAtLeast(1)
            return ThreadPoolExecutor(
                size,
                size,
                30L,
                TimeUnit.SECONDS,
                LinkedBlockingQueue<Runnable>(),
                ThreadFactory { r -> Thread(r, "xuehua-cache-dl").apply { isDaemon = true } },
            )
        }

        private fun newChunkExecutor(): ExecutorService {
            return Executors.newCachedThreadPool { r ->
                Thread(r, "xuehua-cache-chunk").apply { isDaemon = true }
            }
        }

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
