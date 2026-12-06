package com.kurban.xue_hua_navite_cache_manager

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * `xue_hua_navite_cache_manager` 的 Android 原生 Pigeon JNI 入口插件。
 *
 * Native Android Pigeon JNI entry-point plugin for `xue_hua_navite_cache_manager`.
 *
 * 负责 Flutter 引擎生命周期管理、Pigeon `CacheHostApi` 路由以及进度事件分发，
 * 将核心配置、索引存储与多线程分片下载分别委托给 [CacheConfig]、[CacheStorageIndex] 与 [ChunkedDownloadEngine]。
 *
 * Manages Flutter engine lifecycle, Pigeon `CacheHostApi` routing, and progress dispatch while
 * delegating configuration, disk indexing, and chunked downloading to [CacheConfig],
 * [CacheStorageIndex], and [ChunkedDownloadEngine].
 */
class XueHuaNaviteCacheManagerPlugin :
    FlutterPlugin,
    CacheHostApi {

    private lateinit var applicationContext: Context

    @Volatile
    private var pluginBinding: FlutterPlugin.FlutterPluginBinding? = null

    private val config = CacheConfig()

    private var progressExecutor: ExecutorService = newProgressExecutor()

    @Volatile
    private var progressScope: CoroutineScope =
        CoroutineScope(SupervisorJob() + progressExecutor.asCoroutineDispatcher())

    private var activeKeyChecker: ((String) -> Boolean)? = null

    private val storage: CacheStorageIndex = CacheStorageIndex(
        config = config,
        baseCacheDirProvider = {
            if (::applicationContext.isInitialized) applicationContext.cacheDir else null
        },
        isKeyActive = { key ->
            activeKeyChecker?.invoke(key) == true
        },
    )

    private val downloadEngine: ChunkedDownloadEngine = ChunkedDownloadEngine(
        config = config,
        storage = storage,
        progressEmitter = ProgressEmitter {
                key,
                url,
                state,
                bytesReceived,
                totalBytes,
                filePath,
                errorMessage,
                speedBytesPerSecond,
                activeThreads,
                completedChunks,
                totalChunks,
                isChunked,
                isResumed,
            ->
            emitProgress(
                key = key,
                url = url,
                state = state,
                bytesReceived = bytesReceived,
                totalBytes = totalBytes,
                filePath = filePath,
                errorMessage = errorMessage,
                speedBytesPerSecond = speedBytesPerSecond,
                activeThreads = activeThreads,
                completedChunks = completedChunks,
                totalChunks = totalChunks,
                isChunked = isChunked,
                isResumed = isResumed,
            )
        },
    ).also { engine ->
        activeKeyChecker = engine::isKeyActive
    }

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = flutterPluginBinding.applicationContext
        pluginBinding = flutterPluginBinding
        if (progressExecutor.isShutdown) {
            progressExecutor = newProgressExecutor()
            progressScope = CoroutineScope(SupervisorJob() + progressExecutor.asCoroutineDispatcher())
        }
        storage.ensureStarted()
        downloadEngine.ensureStarted()
        CacheHostApiRegistrar().register(this, flutterPluginBinding)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        CacheHostApiRegistrar().unregister(this, binding)
        pluginBinding = null
        downloadEngine.shutdown()
        storage.shutdown()
        progressScope.cancel()
        progressExecutor.shutdown()
    }

    private fun emitProgress(
        key: String,
        url: String,
        state: WireCacheTransferState,
        bytesReceived: Long,
        totalBytes: Long,
        filePath: String? = null,
        errorMessage: String? = null,
        speedBytesPerSecond: Long = 0L,
        activeThreads: Long = 0L,
        completedChunks: Long = 0L,
        totalChunks: Long = 0L,
        isChunked: Boolean = false,
        isResumed: Boolean = false,
    ) {
        val binding = pluginBinding ?: return
        val flutterApi = CacheProgressFlutterApiRegistrar().getInstance(binding) ?: return
        val event = WireCacheProgressEvent(
            key = key,
            url = url,
            state = state,
            bytesReceived = bytesReceived,
            totalBytes = totalBytes,
            filePath = filePath,
            errorMessage = errorMessage,
            speedBytesPerSecond = speedBytesPerSecond,
            activeThreads = activeThreads,
            completedChunks = completedChunks,
            totalChunks = totalChunks,
            isChunked = isChunked,
            isResumed = isResumed,
        )
        progressScope.launch {
            try {
                flutterApi.onProgress(event)
            } catch (_: Throwable) {
            }
        }
    }

    /**
     * 应用全局缓存与分片下载配置。
     *
     * Applies global cache, chunked download, and resumable checkpoint configuration.
     */
    override suspend fun configure(config: WireCacheManagerConfig) = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        val changes = this@XueHuaNaviteCacheManagerPlugin.config.applyWireConfig(config)
        if (changes.concurrencyChanged) {
            downloadEngine.resizeDownloadPool(this@XueHuaNaviteCacheManagerPlugin.config.maxConcurrentDownloads)
        }
        if (changes.maxConnectionsChanged) {
            downloadEngine.updateConnectionLimit(
                this@XueHuaNaviteCacheManagerPlugin.config.maxTotalDownloadConnections,
            )
        }
        if (changes.subdirectoryChanged) {
            storage.switchSubdirectory(changes.previousSubdirectory, changes.nextSubdirectory)
        }
        if (this@XueHuaNaviteCacheManagerPlugin.config.autoTrimOnWrite) {
            storage.enforceConfiguredQuota()
        }
    }

    override suspend fun downloadFile(request: WireCacheRequest): WireCacheFetchResult =
        withContext(Dispatchers.IO) {
            storage.ensureIndexLoaded()
            downloadEngine.downloadCoalesced(request).awaitResult()
        }

    override suspend fun prefetchAll(requests: List<WireCacheRequest>): List<WireCacheEntry> =
        withContext(Dispatchers.IO) {
            storage.ensureIndexLoaded()
            if (requests.isEmpty()) return@withContext emptyList()
            val futures = requests.map { downloadEngine.downloadCoalesced(it) }
            val out = mutableListOf<WireCacheEntry>()
            for (future in futures) {
                try {
                    future.awaitResult().entry?.let { out.add(it) }
                } catch (_: Throwable) {
                }
            }
            out
        }

    /**
     * 同步触发取消指定下载任务（无锁，不阻塞主线程），并按需清理临时断点文件。
     *
     * Synchronously cancels an active download without lock contention and optionally removes partials.
     */
    override fun cancelDownload(keyOrUrl: String, deletePartial: Boolean): Boolean {
        return downloadEngine.cancelDownload(keyOrUrl, deletePartial)
    }

    /**
     * 同步触发暂停指定下载任务并保留磁盘断点信息。
     *
     * Synchronously pauses an active download while preserving disk checkpoints.
     */
    override fun pauseDownload(keyOrUrl: String): Boolean {
        return downloadEngine.pauseDownload(keyOrUrl)
    }

    /**
     * 列出当前磁盘上所有有效（未过期）的未完成断点下载记录。
     *
     * Lists all valid (non-expired) incomplete download checkpoints on disk.
     */
    override suspend fun listIncompleteDownloads(): List<WireCacheIncompleteDownload> =
        withContext(Dispatchers.IO) {
            storage.listIncompleteDownloads()
        }

    /**
     * 清理所有非进行中的未完成断点临时文件与元数据。
     *
     * Clears all non-active incomplete download `.partial` and `.partial.meta` files.
     */
    override suspend fun clearIncompleteDownloads(): Long = withContext(Dispatchers.IO) {
        storage.clearIncompleteDownloads()
    }

    override suspend fun getFileFromCache(
        keyOrUrl: String,
        ignoreExpired: Boolean,
    ): WireCacheEntry? = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        val key = storage.resolveKey(keyOrUrl)
        val resultEntry = storage.getFileEntry(key, ignoreExpired) ?: return@withContext null
        emitProgress(
            key = key,
            url = resultEntry.url,
            state = WireCacheTransferState.CACHE_HIT,
            bytesReceived = resultEntry.sizeBytes,
            totalBytes = resultEntry.sizeBytes,
            filePath = resultEntry.filePath,
            completedChunks = 1L,
            totalChunks = 1L,
        )
        resultEntry
    }

    override suspend fun readCacheBytes(
        keyOrUrl: String,
        ignoreExpired: Boolean,
    ): ByteArray? = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        val key = storage.resolveKey(keyOrUrl)
        val targetPath = storage.getReadablePath(key, ignoreExpired) ?: return@withContext null
        try {
            File(targetPath).readBytes()
        } catch (_: Exception) {
            null
        }
    }

    override suspend fun containsKey(keyOrUrl: String, ignoreExpired: Boolean): Boolean =
        withContext(Dispatchers.IO) {
            storage.ensureIndexLoaded()
            val key = storage.resolveKey(keyOrUrl)
            storage.containsKey(key, ignoreExpired)
        }

    override suspend fun putBytes(
        key: String,
        bytes: ByteArray,
        url: String?,
        fileExtension: String?,
        mimeType: String?,
        tag: String?,
        ttlSeconds: Long?,
        pinned: Boolean,
    ): WireCacheEntry = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        val cleanKey = key.trim()
        if (cleanKey.isEmpty()) {
            throw FlutterError("INVALID_ARGS", "key and bytes are required", null)
        }
        val effectiveUrl = url ?: "local://$cleanKey"
        val effectiveMime = mimeType ?: "application/octet-stream"
        val effectiveTtl = ttlSeconds ?: config.defaultTtlSeconds
        val stem = CacheCryptoUtils.safeFileStem(cleanKey)

        var tmpFile: File? = null
        try {
            val ext = CacheCryptoUtils.inferExtension(effectiveUrl, effectiveMime, fileExtension)
            val rootDir = storage.getCacheRootDir()
            val destFile = File(rootDir, "$stem.$ext")
            val candidateTmp = File(rootDir, "$stem.${System.nanoTime()}.tmp")
            tmpFile = candidateTmp
            candidateTmp.writeBytes(bytes)
            if (!candidateTmp.renameTo(destFile)) {
                candidateTmp.copyTo(destFile, overwrite = true)
                candidateTmp.delete()
            }
            tmpFile = null
            val checksum = CacheCryptoUtils.computeSha256String(bytes)
            val now = System.currentTimeMillis()
            val record = CacheRecord(
                key = cleanKey,
                url = effectiveUrl,
                filePath = destFile.absolutePath,
                sizeBytes = bytes.size.toLong(),
                createdAtMs = now,
                lastAccessedAtMs = now,
                expiresAtMs = now + effectiveTtl * 1000L,
                hitCount = 1L,
                tag = tag,
                mimeType = effectiveMime,
                eTag = null,
                lastModified = null,
                checksum = checksum,
                checksumAlgorithm = "sha256",
                pinned = pinned,
            )
            storage.putRecord(record, immediatePersist = false)
        } catch (e: FlutterError) {
            tmpFile?.delete()
            throw e
        } catch (e: Exception) {
            tmpFile?.delete()
            throw FlutterError("PUT_BYTES_FAILED", e.message, null)
        }
    }

    override suspend fun putFile(
        key: String,
        sourceFilePath: String,
        url: String?,
        fileExtension: String?,
        mimeType: String?,
        tag: String?,
        ttlSeconds: Long?,
        pinned: Boolean,
    ): WireCacheEntry = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        val cleanKey = key.trim()
        val cleanSource = sourceFilePath.trim()
        val sourceFile = File(cleanSource)
        if (cleanKey.isEmpty() || !sourceFile.exists() || !sourceFile.isFile) {
            throw FlutterError("INVALID_SOURCE", "Source file does not exist: $cleanSource", null)
        }
        val effectiveUrl = url ?: "file://$cleanSource"
        val effectiveExt = fileExtension ?: sourceFile.extension.takeIf { it.isNotEmpty() }
        val effectiveMime = mimeType ?: "application/octet-stream"
        val effectiveTtl = ttlSeconds ?: config.defaultTtlSeconds
        val stem = CacheCryptoUtils.safeFileStem(cleanKey)

        var tmpFile: File? = null
        try {
            val ext = CacheCryptoUtils.inferExtension(effectiveUrl, effectiveMime, effectiveExt)
            val rootDir = storage.getCacheRootDir()
            val destFile = File(rootDir, "$stem.$ext")
            val samePath = try {
                sourceFile.canonicalFile == destFile.canonicalFile
            } catch (_: Exception) {
                false
            }
            val checksum = if (samePath) {
                CacheCryptoUtils.computeFileHash(destFile, "sha256")
            } else {
                val candidateTmp = File(rootDir, "$stem.${System.nanoTime()}.tmp")
                tmpFile = candidateTmp
                sourceFile.copyTo(candidateTmp, overwrite = true)
                val digest = CacheCryptoUtils.computeFileHash(candidateTmp, "sha256")
                if (!candidateTmp.renameTo(destFile)) {
                    candidateTmp.copyTo(destFile, overwrite = true)
                    candidateTmp.delete()
                }
                tmpFile = null
                digest
            }
            val now = System.currentTimeMillis()
            val record = CacheRecord(
                key = cleanKey,
                url = effectiveUrl,
                filePath = destFile.absolutePath,
                sizeBytes = destFile.length(),
                createdAtMs = now,
                lastAccessedAtMs = now,
                expiresAtMs = now + effectiveTtl * 1000L,
                hitCount = 1L,
                tag = tag,
                mimeType = effectiveMime,
                eTag = null,
                lastModified = null,
                checksum = checksum,
                checksumAlgorithm = "sha256",
                pinned = pinned,
            )
            storage.putRecord(record, immediatePersist = false)
        } catch (e: FlutterError) {
            tmpFile?.delete()
            throw e
        } catch (e: Exception) {
            tmpFile?.delete()
            throw FlutterError("PUT_FILE_FAILED", e.message, null)
        }
    }

    override suspend fun setPinned(keyOrUrl: String, pinned: Boolean): Boolean =
        withContext(Dispatchers.IO) {
            storage.ensureIndexLoaded()
            storage.setPinned(storage.resolveKey(keyOrUrl), pinned)
        }

    override suspend fun removeFile(keyOrUrl: String): Boolean = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        storage.removeFile(storage.resolveKey(keyOrUrl))
    }

    override suspend fun removeByTag(tag: String): Long = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        storage.removeByTag(tag)
    }

    override suspend fun removeExpired(): Long = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        storage.removeExpired()
    }

    override suspend fun trimToSize(maxBytes: Long): Long = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        storage.trimToSize(maxBytes)
    }

    override suspend fun clearAll(includePinned: Boolean): Long = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        try {
            storage.clearAll(includePinned)
        } catch (e: Exception) {
            throw FlutterError("CLEAR_ALL_FAILED", e.message, null)
        }
    }

    override suspend fun listEntries(tag: String?, includeExpired: Boolean): List<WireCacheEntry> =
        withContext(Dispatchers.IO) {
            storage.ensureIndexLoaded()
            storage.listEntries(tag, includeExpired)
        }

    override suspend fun getStats(): WireCacheStats = withContext(Dispatchers.IO) {
        storage.ensureIndexLoaded()
        storage.getStats()
    }

    /**
     * 查询 Android 宿主平台的缓存与分片/断点续传能力。
     *
     * Queries Android host caching, chunked downloading, and resumable checkpoint capabilities.
     */
    override fun getCapabilities(): WireCachePlatformCapabilities {
        return WireCachePlatformCapabilities(
            platformName = "android",
            supportsFileSystemPaths = true,
            supportsConditionalHttpRevalidation = true,
            supportsNativeCryptoHash = true,
            supportsLowDiskSpaceNotifications = true,
            storageMechanism =
                "Context.getCacheDir() + HttpURLConnection + FileChannel Chunked Engine + Debounced Index",
            defaultCacheRootPath = storage.getCacheRootPathOrEmpty(),
            supportsChunkedDownload = true,
            supportsResumableDownload = true,
        )
    }

    private fun unwrapDownloadError(error: Throwable?): Throwable? {
        var current = error
        while (current is CompletionException && current.cause != null) {
            current = current.cause
        }
        return current
    }

    private suspend fun CompletableFuture<WireCacheFetchResult>.awaitResult(): WireCacheFetchResult =
        suspendCancellableCoroutine { continuation ->
            whenComplete { value, error ->
                if (!continuation.isActive) return@whenComplete
                if (error != null) {
                    val failure = unwrapDownloadError(error)
                    when (failure) {
                        is FlutterError -> continuation.resumeWithException(failure)
                        else -> continuation.resumeWithException(
                            FlutterError(
                                "DOWNLOAD_FAILED",
                                failure?.message ?: "Download failed",
                                null,
                            ),
                        )
                    }
                } else if (value != null) {
                    continuation.resume(value)
                } else {
                    continuation.resumeWithException(
                        FlutterError("DOWNLOAD_FAILED", "Download failed", null),
                    )
                }
            }
        }

    companion object {
        private fun newProgressExecutor(): ExecutorService {
            return Executors.newSingleThreadExecutor { r ->
                Thread(r, "xuehua-cache-progress").apply { isDaemon = true }
            }
        }
    }
}
