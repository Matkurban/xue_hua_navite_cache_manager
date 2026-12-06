import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:xue_hua_navite_cache_manager/xue_hua_navite_cache_manager.dart';

import '../constants/workbench_presets.dart';
import '../controllers/cache_workbench_controller.dart';

/// Tab 5: Global cache configuration, chunked/resumable download settings,
/// host platform capabilities, and live cache telemetry.
class ConfigCapabilitiesTab extends StatelessWidget {
  const ConfigCapabilitiesTab({super.key, required this.controller});

  final CacheWorkbenchController controller;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Global Cache Configuration',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    const Text('Eviction Policy: '),
                    const SizedBox(width: 12),
                    SignalBuilder(
                      builder: (BuildContext context) =>
                          DropdownButton<CacheEvictionPolicy>(
                            value: controller.evictionPolicy.value,
                            onChanged: (CacheEvictionPolicy? policy) {
                              if (policy != null) {
                                controller.evictionPolicy.value = policy;
                              }
                            },
                            items: CacheEvictionPolicy.values
                                .map(
                                  (CacheEvictionPolicy p) =>
                                      DropdownMenuItem<CacheEvictionPolicy>(
                                        value: p,
                                        child: Text(p.wireValue.toUpperCase()),
                                      ),
                                )
                                .toList(),
                          ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SignalBuilder(
                  builder: (BuildContext context) {
                    final int quotaMb = controller.maxQuotaMb.value;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('Max Disk Quota: $quotaMb MB'),
                        Slider(
                          value: quotaMb.toDouble(),
                          min: 5,
                          max: 500,
                          divisions: 99,
                          label: '$quotaMb MB',
                          onChanged: (double v) =>
                              controller.maxQuotaMb.value = v.round(),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 8),
                SignalBuilder(
                  builder: (BuildContext context) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Enable Multi-Threaded Chunked Download'),
                    subtitle: const Text(
                      'Zero-extra-RTT range probe with parallel chunk workers',
                    ),
                    value: controller.enableChunkedDownload.value,
                    onChanged: (bool v) =>
                        controller.enableChunkedDownload.value = v,
                  ),
                ),
                SignalBuilder(
                  builder: (BuildContext context) {
                    final int threads = controller.chunkDownloadThreads.value;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('Chunk Download Threads per File: $threads'),
                        Slider(
                          value: threads.toDouble(),
                          min: 1,
                          max: 8,
                          divisions: 7,
                          label: '$threads threads',
                          onChanged: (double v) =>
                              controller.chunkDownloadThreads.value = v.round(),
                        ),
                      ],
                    );
                  },
                ),
                SignalBuilder(
                  builder: (BuildContext context) {
                    final int minKb = controller.minChunkedDownloadKb.value;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Min Chunked Threshold: ${formatByteSize(minKb * 1024)}',
                        ),
                        Slider(
                          value: minKb.toDouble(),
                          min: 64,
                          max: 4096,
                          divisions: 63,
                          label: formatByteSize(minKb * 1024),
                          onChanged: (double v) =>
                              controller.minChunkedDownloadKb.value = v.round(),
                        ),
                      ],
                    );
                  },
                ),
                SignalBuilder(
                  builder: (BuildContext context) {
                    final int chunkKb = controller.chunkSizeKb.value;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Target Chunk Size: ${formatByteSize(chunkKb * 1024)}',
                        ),
                        Slider(
                          value: chunkKb.toDouble(),
                          min: 64,
                          max: 8192,
                          divisions: 127,
                          label: formatByteSize(chunkKb * 1024),
                          onChanged: (double v) =>
                              controller.chunkSizeKb.value = v.round(),
                        ),
                      ],
                    );
                  },
                ),
                SignalBuilder(
                  builder: (BuildContext context) {
                    final int retries = controller.maxChunkRetries.value;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('Max Chunk Retries: $retries'),
                        Slider(
                          value: retries.toDouble(),
                          min: 0,
                          max: 8,
                          divisions: 8,
                          label: '$retries retries',
                          onChanged: (double v) =>
                              controller.maxChunkRetries.value = v.round(),
                        ),
                      ],
                    );
                  },
                ),
                SignalBuilder(
                  builder: (BuildContext context) {
                    final int maxConns =
                        controller.maxTotalDownloadConnections.value;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('Max Total Download Connections: $maxConns'),
                        Slider(
                          value: maxConns.toDouble(),
                          min: 2,
                          max: 24,
                          divisions: 22,
                          label: '$maxConns conns',
                          onChanged: (double v) =>
                              controller.maxTotalDownloadConnections.value = v
                                  .round(),
                        ),
                      ],
                    );
                  },
                ),
                SignalBuilder(
                  builder: (BuildContext context) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Enable Resumable Disk Checkpoints'),
                    subtitle: const Text(
                      'Preserve partial files across pauses and network drops',
                    ),
                    value: controller.enableResumableDownload.value,
                    onChanged: (bool v) =>
                        controller.enableResumableDownload.value = v,
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: () => controller.applyConfiguration(),
                  icon: const Icon(Icons.check),
                  label: const Text('Apply Configuration'),
                ),
              ],
            ),
          ),
        ),
        SignalBuilder(
          builder: (BuildContext context) {
            final CachePlatformCapabilities? caps =
                controller.capabilities.value;
            if (caps == null) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Host Platform Capabilities (${caps.platformName.toUpperCase()})',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Text('Storage Engine: ${caps.storageMechanism}'),
                      Text('Default Cache Root: ${caps.defaultCacheRootPath}'),
                      Text(
                        'Supports Native OS File Paths: ${caps.supportsFileSystemPaths}',
                      ),
                      Text(
                        'Supports HTTP 304 Revalidation: ${caps.supportsConditionalHttpRevalidation}',
                      ),
                      Text(
                        'Supports Native Crypto Hashing: ${caps.supportsNativeCryptoHash}',
                      ),
                      Text(
                        'OS Low-Disk-Space Auto-Purge: ${caps.supportsLowDiskSpaceNotifications}',
                      ),
                      Text(
                        'Supports Multi-Threaded Chunked Download: ${caps.supportsChunkedDownload}',
                      ),
                      Text(
                        'Supports Resumable Download: ${caps.supportsResumableDownload}',
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        SignalBuilder(
          builder: (BuildContext context) {
            final CacheStats? stats = controller.stats.value;
            if (stats == null) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Live Cache Telemetry',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Text('Total Entries: ${stats.totalEntries}'),
                      Text('Total Size: ${formatByteSize(stats.totalBytes)}'),
                      Text(
                        'Quota Usage: ${(stats.quotaUsageRatio * 100).toStringAsFixed(1)}%',
                      ),
                      Text(
                        'Hits / Misses / Evictions: ${stats.hitCount} / ${stats.missCount} / ${stats.evictionCount}',
                      ),
                      Text('Pinned Entries: ${stats.pinnedEntries}'),
                      Text('Expired Entries: ${stats.expiredEntries}'),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
