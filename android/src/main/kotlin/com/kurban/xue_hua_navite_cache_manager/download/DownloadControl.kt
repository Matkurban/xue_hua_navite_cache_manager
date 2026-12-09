package com.kurban.xue_hua_navite_cache_manager

import java.net.HttpURLConnection
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean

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
