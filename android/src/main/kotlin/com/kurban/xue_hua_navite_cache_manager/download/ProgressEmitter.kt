package com.kurban.xue_hua_navite_cache_manager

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
