package com.kurban.xue_hua_navite_cache_manager

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Android 磁盘缓存索引、配额淘汰、防抖持久化与 `.partial` 断点文件存储管理器。
 *
 * Manages the Android disk cache index, quota eviction, debounced persistence, and
 * `.partial`/`.partial.meta` checkpoint file lifecycle.
 */
internal class CacheStorageIndex(
    private val config: CacheConfig,
    private val baseCacheDirProvider: () -> File?,
    private val isKeyActive: (String) -> Boolean,
) {
    private val indexLock = Any()
    private val persistScheduler = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "xuehua-cache-index").apply { isDaemon = true }
    }
    private var pendingPersistFuture: ScheduledFuture<*>? = null

    private val entries = LinkedHashMap<String, CacheRecord>(256, 0.75f, false)
    private var totalCachedBytes: Long = 0L
    private var hitCount: Long = 0L
    private var missCount: Long = 0L
    private var evictionCount: Long = 0L
    private var indexLoaded: Boolean = false

    /**
     * 获取当前配置子目录对应的磁盘缓存根目录（不存在时自动创建）。
     *
     * Returns the disk cache root directory for the configured subdirectory, creating it if needed.
     */
    fun getCacheRootDir(): File {
        val baseDir = baseCacheDirProvider()
            ?: throw IllegalStateException("Application context not initialized")
        val dir = File(baseDir, config.cacheSubdirectory)
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    /** 返回当前默认缓存根目录绝对路径（未初始化时返回空串）/ Returns the cache root path or empty string. */
    fun getCacheRootPathOrEmpty(): String {
        val baseDir = baseCacheDirProvider() ?: return ""
        return File(baseDir, config.cacheSubdirectory).absolutePath
    }

    /** 返回索引文件路径 / Returns the JSON index file handle. */
    fun getIndexFile(): File = File(getCacheRootDir(), "cache_index_v1.json")

    /** 返回指定键的 `.partial` 临时数据文件 / Returns the `.partial` data file for [key]. */
    fun getPartialFile(key: String): File = File(getCacheRootDir(), "$key.partial")

    /** 返回指定键的 `.partial.meta` 断点元数据文件 / Returns the `.partial.meta` file for [key]. */
    fun getPartialMetaFile(key: String): File = File(getCacheRootDir(), "$key.partial.meta")

    /**
     * 原子写入 `<key>.partial.meta` 断点元数据（先写 `.tmp` 再重命名）。
     *
     * Atomically writes `<key>.partial.meta` using a temporary file and rename.
     */
    fun writePartialMetaAtomic(meta: PartialDownloadMeta) {
        try {
            val metaFile = getPartialMetaFile(meta.key)
            val tmpFile = File(metaFile.parentFile, "${meta.key}.partial.meta.tmp")
            val jsonText = meta.toJson().toString()
            tmpFile.writeText(jsonText, Charsets.UTF_8)
            if (!tmpFile.renameTo(metaFile)) {
                metaFile.writeText(jsonText, Charsets.UTF_8)
                tmpFile.delete()
            }
        } catch (_: Exception) {
        }
    }

    /**
     * 读取并解析磁盘上的 `.partial.meta` 文件。
     *
     * Reads and parses a `.partial.meta` file from disk.
     */
    fun readPartialMeta(metaFile: File): PartialDownloadMeta? {
        if (!metaFile.exists() || !metaFile.isFile) return null
        return try {
            PartialDownloadMeta.fromJson(JSONObject(metaFile.readText(Charsets.UTF_8)))
        } catch (_: Exception) {
            null
        }
    }

    /**
     * 删除指定缓存键关联的所有临时断点文件（`.partial`、`.partial.meta`、`.partial.meta.tmp`）。
     *
     * Deletes all partial checkpoint files (`.partial`, `.partial.meta`, `.partial.meta.tmp`) for [key].
     */
    fun deletePartialFiles(key: String) {
        try {
            getPartialFile(key).delete()
            getPartialMetaFile(key).delete()
            File(getCacheRootDir(), "$key.partial.meta.tmp").delete()
        } catch (_: Exception) {
        }
    }

    /**
     * 清理过期断点文件以及无对应 `.partial.meta` 的非活跃孤立 `.partial` 与 `.partial.meta.tmp` 文件。
     *
     * Cleans up expired checkpoints as well as orphaned non-active `.partial` and `.partial.meta.tmp` files.
     *
     * @return 被清理的断点/孤立文件数量 / Number of removed checkpoints or orphan files.
     */
    fun cleanupExpiredPartialFiles(): Int {
        val dir = getCacheRootDir()
        val files = dir.listFiles() ?: return 0
        val now = System.currentTimeMillis()
        val ttlMs = config.incompleteDownloadTtlSeconds * 1000L
        var removed = 0
        val validMetaKeys = HashSet<String>()

        for (file in files) {
            if (!file.isFile || !file.name.endsWith(".partial.meta")) continue
            val key = file.name.removeSuffix(".partial.meta")
            if (isKeyActive(key)) {
                validMetaKeys.add(key)
                continue
            }
            val meta = readPartialMeta(file)
            val partialFile = getPartialFile(key)
            val expired = meta == null ||
                !partialFile.exists() ||
                partialFile.length() != meta.totalBytes ||
                (meta.expiresAtMs > 0L && now > meta.expiresAtMs) ||
                (ttlMs >= 0L && (now - meta.updatedAtMs) > ttlMs)
            if (expired) {
                deletePartialFiles(key)
                removed++
            } else {
                validMetaKeys.add(key)
            }
        }

        // Clean orphan .partial and .partial.meta.tmp files that have no valid .partial.meta
        for (file in files) {
            if (!file.isFile) continue
            val name = file.name
            when {
                name.endsWith(".partial") -> {
                    val key = name.removeSuffix(".partial")
                    if (!isKeyActive(key) && !validMetaKeys.contains(key)) {
                        if (file.delete()) removed++
                    }
                }
                name.endsWith(".partial.meta.tmp") -> {
                    val key = name.removeSuffix(".partial.meta.tmp")
                    if (!isKeyActive(key)) {
                        if (file.delete()) removed++
                    }
                }
            }
        }
        return removed
    }

    /**
     * 列出磁盘上所有有效未完成断点记录，按 `updatedAtMs` 倒序排列。
     *
     * Lists all valid incomplete download checkpoints sorted by `updatedAtMs` descending.
     */
    fun listIncompleteDownloads(): List<WireCacheIncompleteDownload> {
        ensureIndexLoaded()
        cleanupExpiredPartialFiles()
        val dir = getCacheRootDir()
        val files = dir.listFiles() ?: return emptyList()
        val results = mutableListOf<WireCacheIncompleteDownload>()
        for (file in files) {
            if (!file.isFile || !file.name.endsWith(".partial.meta")) continue
            val meta = readPartialMeta(file) ?: continue
            val partialFile = getPartialFile(meta.key)
            if (!partialFile.exists() || partialFile.length() != meta.totalBytes) continue
            results.add(meta.toWire())
        }
        results.sortByDescending { it.updatedAtMs }
        return results
    }

    /**
     * 清理所有非进行中的未完成断点文件（含孤立 `.partial` 与 `.partial.meta.tmp`）。
     *
     * Clears all non-active incomplete download checkpoints and orphan `.partial`/`.partial.meta.tmp` files.
     *
     * @return 被清理的断点键数量 / Number of removed checkpoint keys.
     */
    fun clearIncompleteDownloads(): Long {
        ensureIndexLoaded()
        val dir = getCacheRootDir()
        val files = dir.listFiles() ?: return 0L
        val keysToClean = LinkedHashSet<String>()
        for (file in files) {
            if (!file.isFile) continue
            val name = file.name
            val key = when {
                name.endsWith(".partial.meta") -> name.removeSuffix(".partial.meta")
                name.endsWith(".partial.meta.tmp") -> name.removeSuffix(".partial.meta.tmp")
                name.endsWith(".partial") -> name.removeSuffix(".partial")
                else -> null
            } ?: continue
            if (!isKeyActive(key)) {
                keysToClean.add(key)
            }
        }
        var removed = 0L
        for (key in keysToClean) {
            deletePartialFiles(key)
            removed++
        }
        return removed
    }

    /**
     * 确保磁盘索引已加载到内存，并恢复磁盘上的孤立缓存文件及清理过期断点。
     *
     * Ensures the disk index is loaded into memory, recovers orphaned cache files, and prunes expired partials.
     */
    fun ensureIndexLoaded() {
        synchronized(indexLock) {
            if (indexLoaded) return
            indexLoaded = true
            entries.clear()
            totalCachedBytes = 0L
            val indexFile = getIndexFile()
            if (indexFile.exists()) {
                try {
                    val raw = indexFile.readText(Charsets.UTF_8)
                    val root = JSONObject(raw)
                    hitCount = root.optLong("hitCount", 0L)
                    missCount = root.optLong("missCount", 0L)
                    evictionCount = root.optLong("evictionCount", 0L)
                    val arr = root.optJSONArray("entries") ?: JSONArray()
                    for (i in 0 until arr.length()) {
                        val item = arr.optJSONObject(i) ?: continue
                        val record = CacheRecord.fromJson(item)
                        val resolvedFile = resolveExistingFile(record)
                        if (record.key.isNotEmpty() && resolvedFile != null) {
                            val updatedRecord = if (resolvedFile.absolutePath != record.filePath) {
                                record.copy(filePath = resolvedFile.absolutePath)
                            } else {
                                record
                            }
                            entries[updatedRecord.key] = updatedRecord
                            totalCachedBytes += updatedRecord.sizeBytes
                        }
                    }
                } catch (_: Exception) {
                }
            }
            recoverOrphanedFilesOnDiskLocked()
        }
        cleanupExpiredPartialFiles()
    }

    /**
     * 在缓存子目录切换后强制重载索引。
     *
     * Flushes the current index and reloads from the new configured subdirectory.
     */
    fun reloadIndexForDirectoryChange() {
        flushIndexNow()
        synchronized(indexLock) {
            indexLoaded = false
        }
        ensureIndexLoaded()
    }

    private fun resolveExistingFile(record: CacheRecord): File? {
        val direct = File(record.filePath)
        if (direct.exists()) return direct
        val fileName = direct.name
        if (fileName.isNotEmpty()) {
            val candidate = File(getCacheRootDir(), fileName)
            if (candidate.exists()) return candidate
        }
        return null
    }

    private fun recoverOrphanedFilesOnDiskLocked() {
        val dir = getCacheRootDir()
        val files = dir.listFiles() ?: return
        var recoveredAny = false
        for (file in files) {
            if (!file.isFile) continue
            val name = file.name
            if (
                name == "cache_index_v1.json" ||
                name.endsWith(".partial") ||
                name.endsWith(".part") ||
                name.endsWith(".meta") ||
                name.endsWith(".tmp") ||
                name.endsWith(".hdr") ||
                name.endsWith(".json")
            ) {
                continue
            }
            val key = file.nameWithoutExtension
            if (key.isEmpty() || entries.containsKey(key)) continue
            val size = file.length()
            if (size <= 0L) continue
            val modifiedMs = file.lastModified().takeIf { it > 0L } ?: System.currentTimeMillis()
            val record = CacheRecord(
                key = key,
                url = "cached://$key",
                filePath = file.absolutePath,
                sizeBytes = size,
                createdAtMs = modifiedMs,
                lastAccessedAtMs = modifiedMs,
                expiresAtMs = modifiedMs + config.defaultTtlSeconds * 1000L,
                hitCount = 1L,
                tag = "recovered",
                mimeType = "application/octet-stream",
                eTag = null,
                lastModified = null,
                checksum = null,
                checksumAlgorithm = "none",
                pinned = false,
            )
            entries[key] = record
            totalCachedBytes += size
            recoveredAny = true
        }
        if (recoveredAny) {
            schedulePersistIndexLocked(immediate = true)
        }
    }

    private fun schedulePersistIndexLocked(immediate: Boolean = false) {
        pendingPersistFuture?.cancel(false)
        val delayMs = if (immediate) 0L else 120L
        if (!persistScheduler.isShutdown) {
            pendingPersistFuture = persistScheduler.schedule(
                { flushIndexNow() },
                delayMs,
                TimeUnit.MILLISECONDS,
            )
        }
    }

    /**
     * 立即将当前内存索引原子持久化到磁盘。
     *
     * Immediately flushes the in-memory cache index atomically to disk.
     */
    fun flushIndexNow() {
        if (baseCacheDirProvider() == null) return
        val snapshotEntries: List<CacheRecord>
        val snapshotHit: Long
        val snapshotMiss: Long
        val snapshotEviction: Long
        val indexFile: File
        synchronized(indexLock) {
            snapshotEntries = entries.values.map { it.copy() }
            snapshotHit = hitCount
            snapshotMiss = missCount
            snapshotEviction = evictionCount
            indexFile = getIndexFile()
        }
        try {
            val root = JSONObject()
            root.put("hitCount", snapshotHit)
            root.put("missCount", snapshotMiss)
            root.put("evictionCount", snapshotEviction)
            val arr = JSONArray()
            for (record in snapshotEntries) {
                arr.put(record.toJson())
            }
            root.put("entries", arr)
            val tmpFile = File(indexFile.parentFile, "cache_index_v1.json.tmp")
            val jsonText = root.toString()
            tmpFile.writeText(jsonText, Charsets.UTF_8)
            if (!tmpFile.renameTo(indexFile)) {
                indexFile.writeText(jsonText, Charsets.UTF_8)
                tmpFile.delete()
            }
        } catch (_: Exception) {
        }
    }

    /**
     * 将自定义键、已有键或 URL 解析为规范缓存键。
     *
     * Resolves a custom key, existing cache key, or URL into a canonical cache key.
     */
    fun resolveKey(keyOrUrl: String, customKey: String? = null): String {
        if (!customKey.isNullOrBlank()) {
            return customKey.trim()
        }
        synchronized(indexLock) {
            if (entries.containsKey(keyOrUrl)) {
                return keyOrUrl
            }
        }
        return CacheCryptoUtils.computeSha256String(keyOrUrl.toByteArray(Charsets.UTF_8))
    }

    /**
     * 尝试命中未过期的本地缓存，命中时更新访问计数与时间戳。
     *
     * Attempts a fresh cache hit and updates hit count and last-accessed timestamp when matched.
     */
    fun tryFreshHit(
        key: String,
        tag: String?,
        pinned: Boolean,
        startMs: Long,
    ): WireCacheFetchResult? {
        return synchronized(indexLock) {
            val found = entries[key] ?: return@synchronized null
            if (!File(found.filePath).exists() || found.isExpired(startMs)) {
                return@synchronized null
            }
            found.lastAccessedAtMs = startMs
            found.hitCount += 1L
            if (tag != null) found.tag = tag
            if (pinned) found.pinned = true
            hitCount += 1L
            schedulePersistIndexLocked()
            WireCacheFetchResult(
                entry = found.toWire(),
                source = WireCacheResultSource.CACHE_HIT,
                httpStatusCode = null,
                elapsedMs = System.currentTimeMillis() - startMs,
                usedChunkedDownload = false,
                resumedFromPartial = false,
                chunkCount = 1L,
                threadsUsed = 1L,
            )
        }
    }

    /**
     * 检查缓存命中或记录一次缓存未命中，并返回已有记录（供 304 重校验或错误回退使用）。
     *
     * Checks for a fresh hit or records a cache miss, returning any existing on-disk record.
     */
    fun lookupOrRecordMiss(
        key: String,
        forceRefresh: Boolean,
        tag: String?,
        pinned: Boolean,
        startMs: Long,
    ): Pair<WireCacheFetchResult?, CacheRecord?> {
        synchronized(indexLock) {
            val found = entries[key]
            var existingRecord: CacheRecord? = null
            if (found != null && File(found.filePath).exists()) {
                existingRecord = found
                if (!forceRefresh && !found.isExpired(startMs)) {
                    found.lastAccessedAtMs = startMs
                    found.hitCount += 1L
                    if (tag != null) found.tag = tag
                    if (pinned) found.pinned = true
                    hitCount += 1L
                    schedulePersistIndexLocked()
                    val hit = WireCacheFetchResult(
                        entry = found.toWire(),
                        source = WireCacheResultSource.CACHE_HIT,
                        httpStatusCode = null,
                        elapsedMs = System.currentTimeMillis() - startMs,
                        usedChunkedDownload = false,
                        resumedFromPartial = false,
                        chunkCount = 1L,
                        threadsUsed = 1L,
                    )
                    return Pair(hit, existingRecord)
                }
            }
            missCount += 1L
            return Pair(null, existingRecord)
        }
    }

    /**
     * 更新 304 Not Modified 重校验后的缓存元数据并返回传输对象。
     *
     * Updates cache metadata after a 304 Not Modified response and returns the updated wire entry.
     */
    fun updateAfter304(
        key: String,
        existing: CacheRecord,
        now: Long,
        ttlSec: Long,
        newETag: String?,
        newLastModified: String?,
        tag: String?,
        pinned: Boolean,
    ): WireCacheEntry {
        return synchronized(indexLock) {
            existing.lastAccessedAtMs = now
            existing.expiresAtMs = now + ttlSec * 1000L
            existing.hitCount += 1L
            existing.eTag = newETag ?: existing.eTag
            existing.lastModified = newLastModified ?: existing.lastModified
            if (tag != null) existing.tag = tag
            if (pinned) existing.pinned = true
            entries[key] = existing
            schedulePersistIndexLocked()
            existing.toWire()
        }
    }

    /**
     * 写入或更新一条缓存记录，并在启用 `autoTrimOnWrite` 时执行配额淘汰。
     *
     * Inserts or updates a cache record and enforces disk quotas when `autoTrimOnWrite` is enabled.
     */
    fun putRecord(record: CacheRecord, immediatePersist: Boolean): WireCacheEntry {
        val oldPathToDelete: String?
        val wireEntry = synchronized(indexLock) {
            val old = entries[record.key]
            var stalePath: String? = null
            if (old != null) {
                totalCachedBytes -= old.sizeBytes
                if (old.filePath != record.filePath) {
                    stalePath = old.filePath
                }
            }
            oldPathToDelete = stalePath
            entries[record.key] = record
            totalCachedBytes += record.sizeBytes
            if (config.autoTrimOnWrite) {
                enforceQuotaLocked(config.maxDiskCacheBytes, record.key, checkOnlyFastPath = true)
            }
            schedulePersistIndexLocked(immediate = immediatePersist)
            record.toWire()
        }
        if (oldPathToDelete != null) {
            File(oldPathToDelete).delete()
        }
        return wireEntry
    }

    /**
     * 查询单条缓存记录（供 `getFileFromCache` 使用）。
     *
     * Queries a single cache entry for `getFileFromCache`.
     */
    fun getFileEntry(key: String, ignoreExpired: Boolean): WireCacheEntry? {
        return synchronized(indexLock) {
            val record = entries[key]
            if (record == null) {
                missCount += 1L
                return@synchronized null
            }
            val file = File(record.filePath)
            if (!file.exists()) {
                entries.remove(key)
                totalCachedBytes = (totalCachedBytes - record.sizeBytes).coerceAtLeast(0L)
                missCount += 1L
                schedulePersistIndexLocked()
                return@synchronized null
            }
            if (ignoreExpired && record.isExpired()) {
                missCount += 1L
                return@synchronized null
            }
            record.lastAccessedAtMs = System.currentTimeMillis()
            record.hitCount += 1L
            hitCount += 1L
            schedulePersistIndexLocked()
            record.toWire()
        }
    }

    /**
     * 查询并更新命中统计，返回可供读取字节的文件路径。
     *
     * Resolves a readable cached file path while updating hit/miss statistics.
     */
    fun getReadablePath(key: String, ignoreExpired: Boolean): String? {
        return synchronized(indexLock) {
            val record = entries[key]
            if (record != null && (!ignoreExpired || !record.isExpired())) {
                val file = File(record.filePath)
                if (file.exists()) {
                    record.lastAccessedAtMs = System.currentTimeMillis()
                    record.hitCount += 1L
                    hitCount += 1L
                    schedulePersistIndexLocked()
                    record.filePath
                } else {
                    missCount += 1L
                    null
                }
            } else {
                missCount += 1L
                null
            }
        }
    }

    /** 判断指定键是否存在有效缓存文件 / Returns whether [key] exists and is valid on disk. */
    fun containsKey(key: String, ignoreExpired: Boolean): Boolean {
        return synchronized(indexLock) {
            val record = entries[key] ?: return@synchronized false
            if (!File(record.filePath).exists()) return@synchronized false
            if (ignoreExpired && record.isExpired()) return@synchronized false
            true
        }
    }

    /** 更新缓存条目的固定状态 / Sets the pinned flag on [key]. */
    fun setPinned(key: String, pinned: Boolean): Boolean {
        return synchronized(indexLock) {
            val record = entries[key] ?: return@synchronized false
            record.pinned = pinned
            schedulePersistIndexLocked()
            true
        }
    }

    /** 删除单条缓存记录及对应磁盘文件 / Removes a single cache record and deletes its disk file. */
    fun removeFile(key: String): Boolean {
        val removed = synchronized(indexLock) {
            val existing = entries.remove(key) ?: return@synchronized null
            totalCachedBytes = (totalCachedBytes - existing.sizeBytes).coerceAtLeast(0L)
            schedulePersistIndexLocked()
            existing
        } ?: return false
        File(removed.filePath).delete()
        return true
    }

    /** 按标签批量删除缓存条目 / Removes all cache entries matching [tag]. */
    fun removeByTag(tag: String): Long {
        val paths = mutableListOf<String>()
        val count = synchronized(indexLock) {
            val keys = entries.values.filter { it.tag == tag }.map { it.key }
            for (k in keys) {
                val removed = entries.remove(k)
                if (removed != null) {
                    totalCachedBytes = (totalCachedBytes - removed.sizeBytes).coerceAtLeast(0L)
                    paths.add(removed.filePath)
                }
            }
            if (keys.isNotEmpty()) schedulePersistIndexLocked()
            keys.size.toLong()
        }
        for (path in paths) File(path).delete()
        return count
    }

    /** 清理全部过期缓存条目与过期断点 / Removes all expired cache entries and expired partials. */
    fun removeExpired(): Long {
        cleanupExpiredPartialFiles()
        val paths = mutableListOf<String>()
        val removedCount = synchronized(indexLock) {
            val removed = removeExpiredLocked(paths)
            if (removed > 0) schedulePersistIndexLocked()
            removed.toLong()
        }
        for (path in paths) File(path).delete()
        return removedCount
    }

    private fun removeExpiredLocked(deletedPathsOut: MutableList<String>? = null): Int {
        val now = System.currentTimeMillis()
        val expiredKeys = entries.values.filter { !it.pinned && it.isExpired(now) }.map { it.key }
        for (k in expiredKeys) {
            val removed = entries.remove(k)
            if (removed != null) {
                totalCachedBytes = (totalCachedBytes - removed.sizeBytes).coerceAtLeast(0L)
                if (deletedPathsOut != null) {
                    deletedPathsOut.add(removed.filePath)
                } else {
                    File(removed.filePath).delete()
                }
            }
        }
        evictionCount += expiredKeys.size
        return expiredKeys.size
    }

    /** 将磁盘缓存裁剪至指定字节上限以内 / Trims the cache to at most [maxBytes]. */
    fun trimToSize(maxBytes: Long): Long {
        val paths = mutableListOf<String>()
        val evicted = synchronized(indexLock) {
            val count = enforceQuotaLocked(maxBytes, null, checkOnlyFastPath = false, paths)
            if (count > 0) schedulePersistIndexLocked()
            count.toLong()
        }
        for (path in paths) File(path).delete()
        return evicted
    }

    /** 按当前配置的全局磁盘上限执行配额清理 / Enforces the configured global disk quota. */
    fun enforceConfiguredQuota() {
        val paths = mutableListOf<String>()
        synchronized(indexLock) {
            enforceQuotaLocked(config.maxDiskCacheBytes, null, checkOnlyFastPath = false, paths)
            schedulePersistIndexLocked()
        }
        for (path in paths) File(path).delete()
    }

    private fun enforceQuotaLocked(
        targetMaxBytes: Long,
        protectedKey: String?,
        checkOnlyFastPath: Boolean,
        deletedPathsOut: MutableList<String>? = null,
    ): Int {
        if (checkOnlyFastPath && totalCachedBytes <= targetMaxBytes && entries.size <= config.maxEntries) {
            return 0
        }

        var evicted = removeExpiredLocked(deletedPathsOut)
        if (config.evictionPolicy == "ttlOnly") return evicted
        if (totalCachedBytes <= targetMaxBytes && entries.size <= config.maxEntries) return evicted

        val candidates = entries.values
            .filter { !it.pinned && it.key != protectedKey }
            .sortedWith { a, b ->
                when (config.evictionPolicy) {
                    "lfu" -> {
                        val cmp = a.hitCount.compareTo(b.hitCount)
                        if (cmp != 0) cmp else a.lastAccessedAtMs.compareTo(b.lastAccessedAtMs)
                    }
                    "fifo" -> a.createdAtMs.compareTo(b.createdAtMs)
                    else -> a.lastAccessedAtMs.compareTo(b.lastAccessedAtMs)
                }
            }

        for (candidate in candidates) {
            if (totalCachedBytes <= targetMaxBytes && entries.size <= config.maxEntries) break
            val removed = entries.remove(candidate.key)
            if (removed != null) {
                if (deletedPathsOut != null) {
                    deletedPathsOut.add(removed.filePath)
                } else {
                    File(removed.filePath).delete()
                }
                totalCachedBytes = (totalCachedBytes - removed.sizeBytes).coerceAtLeast(0L)
                evicted += 1
                evictionCount += 1L
            }
        }
        return evicted
    }

    /** 清空缓存条目（可选择是否包含已固定条目）/ Clears cache entries, optionally including pinned items. */
    fun clearAll(includePinned: Boolean): Long {
        val paths = mutableListOf<String>()
        val removedCount = synchronized(indexLock) {
            val keys = entries.values.filter { includePinned || !it.pinned }.map { it.key }
            for (k in keys) {
                val removed = entries.remove(k)
                if (removed != null) {
                    totalCachedBytes = (totalCachedBytes - removed.sizeBytes).coerceAtLeast(0L)
                    paths.add(removed.filePath)
                }
            }
            schedulePersistIndexLocked(immediate = true)
            keys.size.toLong()
        }
        for (path in paths) File(path).delete()
        return removedCount
    }

    /** 列出匹配条件的缓存条目（按最近访问时间倒序）/ Lists matching cache entries sorted by recency. */
    fun listEntries(tag: String?, includeExpired: Boolean): List<WireCacheEntry> {
        val now = System.currentTimeMillis()
        return synchronized(indexLock) {
            entries.values
                .filter { record ->
                    (tag == null || record.tag == tag) && (includeExpired || !record.isExpired(now))
                }
                .sortedByDescending { it.lastAccessedAtMs }
                .map { it.toWire() }
        }
    }

    /** 汇总并返回当前磁盘缓存统计信息 / Aggregates and returns current cache statistics. */
    fun getStats(): WireCacheStats {
        val now = System.currentTimeMillis()
        return synchronized(indexLock) {
            var totalBytes = 0L
            var expiredCount = 0L
            var pinnedCount = 0L
            val bytesByTag = mutableMapOf<String, Long>()

            for (record in entries.values) {
                totalBytes += record.sizeBytes
                if (record.isExpired(now)) expiredCount++
                if (record.pinned) pinnedCount++
                val tag = record.tag
                val tagKey = if (tag.isNullOrBlank()) "untagged" else tag
                bytesByTag[tagKey] = (bytesByTag[tagKey] ?: 0L) + record.sizeBytes
            }
            totalCachedBytes = totalBytes

            WireCacheStats(
                totalEntries = entries.size.toLong(),
                totalBytes = totalBytes,
                expiredEntries = expiredCount,
                pinnedEntries = pinnedCount,
                maxDiskCacheBytes = config.maxDiskCacheBytes,
                cacheDirectoryPath = getCacheRootDir().absolutePath,
                hitCount = hitCount,
                missCount = missCount,
                evictionCount = evictionCount,
                bytesByTag = bytesByTag,
            )
        }
    }

    /** 在插件卸载时刷盘并关闭索引调度线程 / Flushes pending writes and shuts down the scheduler. */
    fun shutdown() {
        flushIndexNow()
        persistScheduler.shutdown()
    }
}
