package com.kurban.xue_hua_navite_cache_manager

import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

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
