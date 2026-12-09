package com.kurban.xue_hua_navite_cache_manager

/**
 * 配置更新结果摘要。
 *
 * Summary of structural changes produced by [CacheConfig.applyWireConfig].
 */
internal data class ConfigApplyResult(
    val subdirectoryChanged: Boolean,
    val previousSubdirectory: String,
    val nextSubdirectory: String,
    val concurrencyChanged: Boolean,
    val maxConnectionsChanged: Boolean,
)
