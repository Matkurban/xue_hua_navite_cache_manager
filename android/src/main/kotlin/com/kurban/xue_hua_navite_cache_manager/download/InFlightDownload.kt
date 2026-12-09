package com.kurban.xue_hua_navite_cache_manager

import java.util.concurrent.CompletableFuture

/**
 * 进行中的合并下载占位对象，供并发请求共享同一个底层下载 Future。
 *
 * Coalesced in-flight download handle shared by concurrent callers for the same cache key.
 */
internal class InFlightDownload(
    val future: CompletableFuture<WireCacheFetchResult>,
    val control: DownloadControl = DownloadControl(),
)
