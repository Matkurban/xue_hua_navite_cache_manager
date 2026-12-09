package com.kurban.xue_hua_navite_cache_manager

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
