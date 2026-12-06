import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:xue_hua_navite_cache_manager/xue_hua_navite_cache_manager.dart';

import '../constants/workbench_presets.dart';
import '../controllers/cache_workbench_controller.dart';

/// Tab 1: Network file download, preset selection, chunked pause/resume
/// controls, checksum validation, and incomplete checkpoint management.
class DownloadTab extends StatelessWidget {
  const DownloadTab({super.key, required this.controller});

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
                  'Preset Network Resources',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: kSampleUrls.map((Map<String, String> preset) {
                    return ActionChip(
                      avatar: const Icon(Icons.link, size: 16),
                      label: Text(preset['label']!),
                      onPressed: () => controller.selectPreset(preset),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller.urlController,
                  decoration: const InputDecoration(
                    labelText: 'Remote File URL',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: controller.customKeyController,
                        decoration: const InputDecoration(
                          labelText: 'Custom Key (Optional)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: controller.tagController,
                        decoration: const InputDecoration(
                          labelText: 'Category Tag (e.g. images)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    SignalBuilder(
                      builder: (BuildContext context) =>
                          DropdownButton<CacheChecksumAlgorithm>(
                            value: controller.checksumAlgorithm.value,
                            onChanged: (CacheChecksumAlgorithm? val) {
                              if (val != null) {
                                controller.checksumAlgorithm.value = val;
                              }
                            },
                            items: CacheChecksumAlgorithm.values
                                .map(
                                  (
                                    CacheChecksumAlgorithm alg,
                                  ) => DropdownMenuItem<CacheChecksumAlgorithm>(
                                    value: alg,
                                    child: Text(
                                      'Hash: ${alg.wireValue.toUpperCase()}',
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: controller.expectedHashController,
                        decoration: const InputDecoration(
                          labelText: 'Expected Checksum Hex (Optional)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  children: <Widget>[
                    SignalBuilder(
                      builder: (BuildContext context) => FilterChip(
                        label: const Text('Force Refresh'),
                        selected: controller.forceRefresh.value,
                        onSelected: (bool v) =>
                            controller.forceRefresh.value = v,
                      ),
                    ),
                    SignalBuilder(
                      builder: (BuildContext context) => FilterChip(
                        label: const Text('Fallback to Stale Cache on Error'),
                        selected: controller.fallbackOnError.value,
                        onSelected: (bool v) =>
                            controller.fallbackOnError.value = v,
                      ),
                    ),
                    SignalBuilder(
                      builder: (BuildContext context) => FilterChip(
                        label: const Text('Pin Entry (Prevent Eviction)'),
                        selected: controller.pinNewEntry.value,
                        onSelected: (bool v) =>
                            controller.pinNewEntry.value = v,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SignalBuilder(
                  builder: (BuildContext context) {
                    final bool busy = controller.isBusy.value;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: <Widget>[
                        FilledButton.icon(
                          onPressed: busy ? null : controller.handleDownload,
                          icon: const Icon(Icons.download),
                          label: const Text('Fetch / Cache File'),
                        ),
                        OutlinedButton.icon(
                          onPressed: controller.handlePauseInFlight,
                          icon: const Icon(Icons.pause_circle_outline),
                          label: const Text('Pause'),
                        ),
                        OutlinedButton.icon(
                          onPressed: busy
                              ? null
                              : () => controller.handleResumeDownload(),
                          icon: const Icon(Icons.play_circle_outline),
                          label: const Text('Resume'),
                        ),
                        OutlinedButton.icon(
                          onPressed: busy
                              ? null
                              : controller.handlePrefetchBatch,
                          icon: const Icon(Icons.playlist_add_check),
                          label: const Text('Batch Prefetch Presets'),
                        ),
                        TextButton.icon(
                          onPressed: controller.handleCancelInFlight,
                          icon: const Icon(Icons.cancel_outlined),
                          label: const Text('Cancel In-Flight'),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        SignalBuilder(
          builder: (BuildContext context) {
            final List<CacheIncompleteDownload> incomplete =
                controller.incompleteDownloads.value;
            if (incomplete.isEmpty) {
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
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              'Incomplete Resumable Downloads (${incomplete.length})',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          TextButton.icon(
                            onPressed:
                                controller.handleClearIncompleteDownloads,
                            icon: const Icon(Icons.delete_sweep_outlined),
                            label: const Text('Clear All'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ...incomplete.map((CacheIncompleteDownload item) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Text(
                                      item.url,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton.tonalIcon(
                                    onPressed: controller.isBusy.value
                                        ? null
                                        : () => controller.handleResumeDownload(
                                            item,
                                          ),
                                    icon: const Icon(
                                      Icons.play_arrow,
                                      size: 16,
                                    ),
                                    label: const Text('Resume'),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              LinearProgressIndicator(value: item.progress),
                              const SizedBox(height: 4),
                              Text(
                                '${formatByteSize(item.downloadedBytes)} / ${formatByteSize(item.totalBytes)} • '
                                'Chunks ${item.completedChunks}/${item.totalChunks}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        SignalBuilder(
          builder: (BuildContext context) {
            final CacheFetchResult? res = controller.lastFetchResult.value;
            final Uint8List? previewBytes = controller.previewBytes.value;
            if (res == null) {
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
                        'Last Fetch Result (${res.source.wireValue})',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text('Key: ${res.entry.key}'),
                      Text('Local Path / URI: ${res.entry.filePath}'),
                      Text(
                        'Size: ${formatByteSize(res.entry.sizeBytes)} • Elapsed: ${res.elapsedMs} ms • HTTP: ${res.httpStatusCode ?? "N/A (Cache Hit)"}',
                      ),
                      Text(
                        'Chunked: ${res.usedChunkedDownload} • Resumed: ${res.resumedFromPartial} • Chunks: ${res.chunkCount} • Threads: ${res.threadsUsed}',
                      ),
                      Text(
                        'MIME: ${res.entry.mimeType ?? "unknown"} • Hits: ${res.entry.hitCount} • Pinned: ${res.entry.pinned}',
                      ),
                      if (res.entry.checksum != null)
                        Text(
                          'Checksum (${res.entry.checksumAlgorithm.wireValue}): ${res.entry.checksum}',
                        ),
                      if (previewBytes != null &&
                          (res.entry.mimeType?.startsWith('image/') ??
                              false)) ...<Widget>[
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.memory(
                            previewBytes,
                            height: 180,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ],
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
