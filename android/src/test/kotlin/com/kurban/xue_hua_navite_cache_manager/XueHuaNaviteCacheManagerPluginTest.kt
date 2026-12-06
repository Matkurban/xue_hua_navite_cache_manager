package com.kurban.xue_hua_navite_cache_manager

import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class XueHuaNaviteCacheManagerPluginTest {
    @Test
    fun cancelDownload_unknownKey_returnsFalse() {
        val plugin = XueHuaNaviteCacheManagerPlugin()
        assertFalse(plugin.cancelDownload("https://example.com/missing.bin", true))
    }

    @Test
    fun pauseDownload_unknownKey_returnsFalse() {
        val plugin = XueHuaNaviteCacheManagerPlugin()
        assertFalse(plugin.pauseDownload("https://example.com/missing.bin"))
    }

    @Test
    fun parseContentRange_handlesValidAndInvalidHeaders() {
        val valid = CacheCryptoUtils.parseContentRange("bytes 0-1023/4096")
        assertNotNull(valid)
        assertEquals(0L, valid.start)
        assertEquals(1023L, valid.end)
        assertEquals(4096L, valid.total)

        assertNull(CacheCryptoUtils.parseContentRange("bytes 0-1023/*"))
        assertNull(CacheCryptoUtils.parseContentRange("bytes 1023-100/4096"))
        assertNull(CacheCryptoUtils.parseContentRange(""))
        assertNull(CacheCryptoUtils.parseContentRange(null))
    }

    @Test
    fun isZeroLengthContentRange_detectsZeroOnly() {
        assertTrue(CacheCryptoUtils.isZeroLengthContentRange("bytes */0"))
        assertFalse(CacheCryptoUtils.isZeroLengthContentRange("bytes */1024"))
        assertFalse(CacheCryptoUtils.isZeroLengthContentRange(null))
    }

    @Test
    fun isStrongETag_distinguishesStrongAndWeak() {
        assertTrue(CacheCryptoUtils.isStrongETag("\"abc\""))
        assertFalse(CacheCryptoUtils.isStrongETag("W/\"abc\""))
        assertFalse(CacheCryptoUtils.isStrongETag("w/\"abc\""))
        assertFalse(CacheCryptoUtils.isStrongETag(null))
        assertFalse(CacheCryptoUtils.isStrongETag(""))
    }

    @Test
    fun isRecoverableHttpStatus_classifiesStatusCodes() {
        for (code in listOf(408, 429, 500, 502, 503, 504)) {
            assertTrue(CacheCryptoUtils.isRecoverableHttpStatus(code))
        }
        for (code in listOf(400, 404, 416)) {
            assertFalse(CacheCryptoUtils.isRecoverableHttpStatus(code))
        }
    }

    @Test
    fun computeFileHash_matchesSha256AndProducesMd5Length32() {
        val tmp = File.createTempFile("xuehua_hash_test", ".bin")
        try {
            val payload = "xue_hua_navite_cache_manager_v140".toByteArray(Charsets.UTF_8)
            tmp.writeBytes(payload)
            val fileSha256 = CacheCryptoUtils.computeFileHash(tmp, "sha256")
            val memSha256 = CacheCryptoUtils.computeSha256String(payload)
            assertEquals(memSha256, fileSha256)

            val fileMd5 = CacheCryptoUtils.computeFileHash(tmp, "md5")
            assertEquals(32, fileMd5.length)
        } finally {
            tmp.delete()
        }
    }

    @Test
    fun planRemainingChunks_coversFullRangeAndSingleChunkCase() {
        val total = 1024L * 1024L
        val firstEnd = 128L * 1024L - 1L
        val chunks = ChunkedDownloadEngine.planRemainingChunks(
            firstEnd = firstEnd,
            totalBytes = total,
            threads = 3,
            targetChunkSize = 256L * 1024L,
        )
        assertTrue(chunks.size >= 2)
        assertEquals(0L, chunks.first().start)
        assertEquals(firstEnd, chunks.first().end)
        assertEquals(total - 1L, chunks.last().end)
        var covered = 0L
        for (i in chunks.indices) {
            if (i > 0) {
                assertEquals(chunks[i - 1].end + 1L, chunks[i].start)
            }
            covered += chunks[i].length
        }
        assertEquals(total, covered)

        val single = ChunkedDownloadEngine.planRemainingChunks(
            firstEnd = total - 1L,
            totalBytes = total,
            threads = 3,
            targetChunkSize = 256L * 1024L,
        )
        assertEquals(1, single.size)
        assertEquals(0L, single[0].start)
        assertEquals(total - 1L, single[0].end)
    }

    @Test
    fun connectionPermitLimiter_supportsDynamicLimitAndInterruptiblePause() {
        val limiter = ConnectionPermitLimiter(1)
        val control1 = DownloadControl()
        assertTrue(limiter.acquire(control1))
        assertEquals(1, limiter.activeCount())

        val control2 = DownloadControl()
        val acquired2 = AtomicBoolean(true)
        val doneLatch = CountDownLatch(1)
        val waiter = Thread {
            acquired2.set(limiter.acquire(control2))
            doneLatch.countDown()
        }
        waiter.start()
        Thread.sleep(25L)
        control2.paused.set(true)
        limiter.notifyWaiters()
        assertTrue(doneLatch.await(1L, TimeUnit.SECONDS))
        assertFalse(acquired2.get())
        assertEquals(1, limiter.activeCount())

        limiter.updateLimit(2)
        val control3 = DownloadControl()
        assertTrue(limiter.acquire(control3))
        assertEquals(2, limiter.activeCount())

        limiter.release()
        limiter.release()
        assertEquals(0, limiter.activeCount())
    }

    @Test
    fun partialDownloadMetaAndChunkMeta_summarizeProgressAndConvertToWire() {
        val c0 = ChunkMeta(index = 0, start = 0L, end = 999L, downloaded = 1000L)
        val c1 = ChunkMeta(index = 1, start = 1000L, end = 1999L, downloaded = 400L)
        assertEquals(1000L, c0.length)
        assertTrue(c0.isComplete())
        assertEquals(1000L, c1.length)
        assertFalse(c1.isComplete())

        val meta = PartialDownloadMeta(
            key = "k_partial",
            url = "https://example.com/file.bin",
            totalBytes = 2000L,
            contentType = "application/octet-stream",
            eTag = "\"etag-1\"",
            lastModified = "Mon, 01 Jan 2025 00:00:00 GMT",
            cacheControl = "max-age=60",
            updatedAtMs = 1000L,
            expiresAtMs = 9000L,
            chunks = listOf(c0, c1),
        )
        assertEquals(1400L, meta.downloadedBytes())
        assertEquals(1, meta.completedChunks())

        val wire = meta.toWire()
        assertEquals("k_partial", wire.key)
        assertEquals("https://example.com/file.bin", wire.url)
        assertEquals(2000L, wire.totalBytes)
        assertEquals(1400L, wire.downloadedBytes)
        assertEquals(2L, wire.totalChunks)
        assertEquals(1L, wire.completedChunks)
        assertEquals("\"etag-1\"", wire.eTag)
        assertEquals("Mon, 01 Jan 2025 00:00:00 GMT", wire.lastModified)
        assertEquals(1000L, wire.updatedAtMs)
        assertEquals(9000L, wire.expiresAtMs)
    }

    @Test
    fun safeFileStem_preservesSafeKeysAndHashesUnsafeOrReservedNames() {
        assertEquals("avatar_123-ok", CacheCryptoUtils.safeFileStem("avatar_123-ok"))

        val traversal = CacheCryptoUtils.safeFileStem("../../etc/passwd")
        assertTrue(traversal.startsWith("k_"))
        assertEquals(66, traversal.length)

        for (reserved in listOf("cache_index_v1", "CON", "prn", "Aux", "nul", "COM1", "lpt9")) {
            val hashed = CacheCryptoUtils.safeFileStem(reserved)
            assertTrue(hashed.startsWith("k_"), "Expected $reserved to be hashed")
            assertEquals(66, hashed.length)
        }
    }

    @Test
    fun sanitizeCacheSubdirectory_rejectsTraversalAndControlChars() {
        assertEquals("custom_cache_dir", CacheCryptoUtils.sanitizeCacheSubdirectory("custom_cache_dir"))
        for (invalid in listOf("", " ", ".", "..", "../escape", "a/b", "a\\b", "C:drive", "bad\u0000name")) {
            assertEquals("xue_hua_network_cache", CacheCryptoUtils.sanitizeCacheSubdirectory(invalid))
        }
    }

    @Test
    fun inferExtension_validatesExplicitExtensionAndFallsBackOnInvalid() {
        assertEquals("webp", CacheCryptoUtils.inferExtension("https://example.com/a", "image/png", ".WEBP"))
        assertEquals("png", CacheCryptoUtils.inferExtension("https://example.com/a.png", "image/jpeg", "../sh"))
        assertEquals("bin", CacheCryptoUtils.inferExtension("https://example.com/noext", null, "bad/ext"))
    }

    @Test
    fun parseContentRange_rejectsEndAtOrBeyondTotal() {
        assertNull(CacheCryptoUtils.parseContentRange("bytes 0-100/100"))
        assertNull(CacheCryptoUtils.parseContentRange("bytes 0-105/100"))
    }

    @Test
    fun parseMaxAgeSeconds_ignoresSMaxAgeAndParsesBoundaryMaxAge() {
        assertNull(CacheCryptoUtils.parseMaxAgeSeconds("public, s-maxage=999"))
        assertEquals(60L, CacheCryptoUtils.parseMaxAgeSeconds("public, s-maxage=999, max-age=60"))
        assertEquals(120L, CacheCryptoUtils.parseMaxAgeSeconds("max-age = 120"))
    }

    @Test
    fun connectionPermitLimiter_wakesImmediatelyOnSiblingStopPredicate() {
        val limiter = ConnectionPermitLimiter(1)
        val holder = DownloadControl()
        assertTrue(limiter.acquire(holder))

        val waiterControl = DownloadControl()
        val siblingFailed = AtomicBoolean(false)
        val acquired = AtomicBoolean(true)
        val latch = CountDownLatch(1)
        Thread {
            acquired.set(limiter.acquire(waiterControl) { siblingFailed.get() })
            latch.countDown()
        }.start()

        Thread.sleep(25L)
        siblingFailed.set(true)
        limiter.notifyWaiters()
        assertTrue(latch.await(1L, TimeUnit.SECONDS))
        assertFalse(acquired.get())
        limiter.release()
        assertEquals(0, limiter.activeCount())
    }
}
