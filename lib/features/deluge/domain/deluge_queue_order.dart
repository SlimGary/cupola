import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/services/domain/download_client_faults.dart';
import 'package:cupola/features/services/domain/download_queue_sort.dart';

/// The Queue tab's sections, the same six and in the same order as the other
/// torrent clients'.
enum DelugeQueueGroup {
  attention('Needs you'),
  downloading('Downloading'),
  waiting('Waiting'),
  seeding('Seeding'),
  stopped('Stopped'),
  other('Other');

  const DelugeQueueGroup(this.label);
  final String label;

  static DelugeQueueGroup of(DelugeTorrent torrent, DateTime now) {
    if (delugeInFlight(torrent, now: now)?.fault != null) return attention;
    return switch (torrent.status) {
      DelugeStatus.downloading => downloading,
      DelugeStatus.queued ||
      DelugeStatus.checking ||
      DelugeStatus.allocating ||
      DelugeStatus.moving => waiting,
      DelugeStatus.seeding => seeding,
      DelugeStatus.paused => stopped,
      DelugeStatus.error => attention,
      DelugeStatus.unknown => other,
    };
  }
}

typedef DelugeQueueSort = DownloadQueueSort;

extension DelugeQueueOrdering on DownloadQueueSort {
  /// The figure a row sorts on, or null when Deluge did not give one: a
  /// finished torrent has no place in the queue (`-1`), and no estimate is
  /// written `0`.
  num? numberOf(DelugeTorrent torrent, {required bool stale}) {
    final (field, value) = switch (this) {
      DownloadQueueSort.queue => ('queue', torrent.queuePosition),
      DownloadQueueSort.progress => ('progress', torrent.progress),
      DownloadQueueSort.eta => (
        'eta',
        stale || torrent.eta <= 0 ? -1 : torrent.eta,
      ),
      DownloadQueueSort.download => (
        'download_payload_rate',
        stale ? -1 : torrent.downloadRate,
      ),
      DownloadQueueSort.upload => (
        'upload_payload_rate',
        stale ? -1 : torrent.uploadRate,
      ),
      DownloadQueueSort.size => ('total_size', torrent.totalSize),
      DownloadQueueSort.added => (
        'time_added',
        torrent.addedDate > 0 ? torrent.addedDate : -1,
      ),
      DownloadQueueSort.name => ('', -1),
    };
    return !value.isFinite ||
            value < 0 ||
            torrent.missingSortFields.contains(field)
        ? null
        : value;
  }

  /// Null means a key is unavailable. Unknown values always follow known
  /// values. Ties retain the order from the daemon's most recent sample.
  List<DelugeTorrent> order(
    List<DelugeTorrent> torrents, {
    required bool reverse,
    required bool stale,
  }) => orderRows(
    torrents,
    (torrent) => this == DownloadQueueSort.name
        ? (torrent.name.isEmpty ? null : torrent.name)
        : numberOf(torrent, stale: stale),
    reverse: reverse,
  );
}
