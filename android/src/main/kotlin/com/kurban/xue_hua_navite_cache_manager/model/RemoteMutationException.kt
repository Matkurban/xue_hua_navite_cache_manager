package com.kurban.xue_hua_navite_cache_manager

/**
 * 服务端文件变更异常，用于触发自动丢弃旧断点并重启下载。
 *
 * Exception signaling that the remote resource mutated mid-download, triggering a clean restart.
 */
internal class RemoteMutationException(message: String) : Exception(message)
