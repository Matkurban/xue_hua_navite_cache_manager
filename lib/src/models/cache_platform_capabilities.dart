/// 描述当前宿主平台的运行时缓存能力与底层存储特性。
///
/// Describes the runtime caching capabilities and storage characteristics of the host platform.
class CachePlatformCapabilities {
  /// 构造一个 [CachePlatformCapabilities] 实例。
  ///
  /// Constructs a [CachePlatformCapabilities].
  ///
  /// 参数 / Parameters:
  /// - [platformName]: 宿主操作系统或运行时名称 / Host OS or runtime name.
  /// - [supportsFileSystemPaths]: 是否支持真实本地文件系统路径 / Whether native filesystem paths are supported.
  /// - [supportsConditionalHttpRevalidation]: 是否支持 HTTP 304 条件重校验 / Whether HTTP 304 conditional revalidation is supported.
  /// - [supportsNativeCryptoHash]: 是否支持原生加密哈希加速 / Whether native crypto hashing is supported.
  /// - [supportsLowDiskSpaceNotifications]: 宿主系统是否在低存储空间时自动清理非置顶缓存 / Whether OS purges unpinned caches under low disk space.
  /// - [storageMechanism]: 底层存储引擎说明 / Description of underlying storage mechanism.
  /// - [defaultCacheRootPath]: 默认缓存根目录路径或存储命名空间 / Default cache root path or storage namespace.
  /// - [supportsChunkedDownload]: 是否支持多线程分片下载，默认 `false` / Whether multi-threaded chunked download is supported (default `false`).
  /// - [supportsResumableDownload]: 是否支持断点续传与暂停恢复，默认 `false` / Whether resumable download and pause/resume are supported (default `false`).
  const CachePlatformCapabilities({
    required this.platformName,
    required this.supportsFileSystemPaths,
    required this.supportsConditionalHttpRevalidation,
    required this.supportsNativeCryptoHash,
    required this.supportsLowDiskSpaceNotifications,
    required this.storageMechanism,
    required this.defaultCacheRootPath,
    this.supportsChunkedDownload = false,
    this.supportsResumableDownload = false,
  });

  /// 从平台通道映射反序列化 [CachePlatformCapabilities]。
  ///
  /// Deserializes [CachePlatformCapabilities] from a platform channel map.
  ///
  /// 参数 / Parameters:
  /// - [map]: 序列化平台能力映射 / Serialized capabilities map.
  ///
  /// 返回 / Returns:
  /// 反序列化得到的 [CachePlatformCapabilities] 实例 / The deserialized [CachePlatformCapabilities] instance.
  factory CachePlatformCapabilities.fromMap(Map<Object?, Object?> map) {
    return CachePlatformCapabilities(
      platformName: (map['platformName'] as String?) ?? 'unknown',
      supportsFileSystemPaths:
          (map['supportsFileSystemPaths'] as bool?) ?? true,
      supportsConditionalHttpRevalidation:
          (map['supportsConditionalHttpRevalidation'] as bool?) ?? true,
      supportsNativeCryptoHash:
          (map['supportsNativeCryptoHash'] as bool?) ?? true,
      supportsLowDiskSpaceNotifications:
          (map['supportsLowDiskSpaceNotifications'] as bool?) ?? false,
      storageMechanism: (map['storageMechanism'] as String?) ?? '',
      defaultCacheRootPath: (map['defaultCacheRootPath'] as String?) ?? '',
      supportsChunkedDownload:
          (map['supportsChunkedDownload'] as bool?) ?? false,
      supportsResumableDownload:
          (map['supportsResumableDownload'] as bool?) ?? false,
    );
  }

  /// 宿主操作系统或运行时名称（`'android'`、`'ios'`、`'macos'`、`'windows'`、`'linux'`、`'web'`）。
  ///
  /// Host operating system or runtime name (`'android'`, `'ios'`, `'macos'`, `'windows'`, `'linux'`, `'web'`).
  final String platformName;

  /// 在原生平台（Android/iOS/macOS/Windows/Linux）为 `true`；在 Web 端（基于 CacheStorage/Blob URL）为 `false`。
  ///
  /// `true` on Android, iOS, macOS, Windows, and Linux where cached entries reside as native OS files;
  /// `false` on Web where entries are stored in browser `CacheStorage` / Blob URLs.
  final bool supportsFileSystemPaths;

  /// 是否支持基于 `ETag`（`If-None-Match`）与 `Last-Modified`（`If-Modified-Since`）的 HTTP 304 条件重校验。
  ///
  /// Whether `ETag` (`If-None-Match`) and `Last-Modified` (`If-Modified-Since`) HTTP 304 revalidation is supported.
  final bool supportsConditionalHttpRevalidation;

  /// 是否支持硬件/操作系统加速的 MD5 与 SHA-256 哈希校验。
  ///
  /// Whether hardware/OS-accelerated MD5 and SHA-256 hashing is available.
  final bool supportsNativeCryptoHash;

  /// 系统在极端存储压力下是否会自动回收非置顶缓存目录。
  ///
  /// Whether the OS automatically purges unpinned cache files under extreme system storage pressure.
  final bool supportsLowDiskSpaceNotifications;

  /// 底层存储与网络实现引擎说明（例如 `'NSCachesDirectory + URLSession'`、`'CacheStorage API + Blob URL'`）。
  ///
  /// Description of the underlying storage engine (e.g. `'NSCachesDirectory + URLSession'`, `'CacheStorage API + Blob URL'`).
  final String storageMechanism;

  /// 当前平台默认使用的缓存根目录路径或存储命名空间。
  ///
  /// Default root directory path or storage namespace used by the platform.
  final String defaultCacheRootPath;

  /// 当前平台是否支持 HTTP Range 多线程分片并发下载。
  ///
  /// Whether the current platform supports multi-threaded HTTP Range chunked downloading.
  final bool supportsChunkedDownload;

  /// 当前平台是否支持磁盘/持久化的断点续传与暂停/恢复控制。
  ///
  /// Whether the current platform supports persistent resumable downloads and pause/resume controls.
  final bool supportsResumableDownload;

  /// 将当前平台能力对象序列化为键值映射。
  ///
  /// Serializes this [CachePlatformCapabilities] to a map.
  ///
  /// 返回 / Returns:
  /// 包含所有能力字段的映射 / A map containing all platform capability fields.
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'platformName': platformName,
      'supportsFileSystemPaths': supportsFileSystemPaths,
      'supportsConditionalHttpRevalidation':
          supportsConditionalHttpRevalidation,
      'supportsNativeCryptoHash': supportsNativeCryptoHash,
      'supportsLowDiskSpaceNotifications': supportsLowDiskSpaceNotifications,
      'storageMechanism': storageMechanism,
      'defaultCacheRootPath': defaultCacheRootPath,
      'supportsChunkedDownload': supportsChunkedDownload,
      'supportsResumableDownload': supportsResumableDownload,
    };
  }
}
