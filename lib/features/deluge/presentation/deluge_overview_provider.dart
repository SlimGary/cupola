/// What the Deluge Overview reads, and the pure functions that shape it.
///
/// Nearly every row is a projection of the one list `delugeTorrentsProvider`
/// holds: what is transferring, what finished today, the fault on a stalled
/// torrent. Beside it the page reads the daemon's counters and its settings,
/// which the rail and the Session tab read too, the Label plugin's list, and
/// the free space of the folder the settings name.
///
/// Every windowing rule lives in a top-level pure function taking an explicit
/// `now`, so it can be tested at its boundaries without a clock or a container.
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cupola/core/providers/provider_retry.dart';
import 'package:cupola/core/status/media_status.dart';
import 'package:cupola/core/utils/arr_activity_display.dart';
import 'package:cupola/core/utils/byte_format.dart';
import 'package:cupola/core/utils/sample_age.dart';
import 'package:cupola/core/utils/session_totals.dart';
import 'package:cupola/features/deluge/domain/deluge_tone.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/deluge/presentation/deluge_provider.dart';
import 'package:cupola/features/qbittorrent/domain/models/parse_utils.dart';
import 'package:cupola/features/services/domain/services_semantics.dart';

/// Rows the Transferring region draws before the Queue tab is the only place
/// the rest are reported.
const int delugeTransferringLimit = 5;

/// Labels the Labels region draws. The header still counts them all.
const int delugeLabelsPreviewLimit = 6;

/// Rows the Finished today region draws.
const int delugeFinishedTodayLimit = 3;

// ─── Transferring ───────────────────────────────────────────────────────────

/// Where a torrent sorts in the Transferring region, lower first: what needs a
/// person, then what is arriving, then what is being given back, then what is
/// at rest. Within a rank the daemon's own queue decides.
int delugeFocusRank(DelugeTorrent torrent) {
  if (torrent.warning != null) return 0;
  if (torrent.isIncoming) return 1;
  if (torrent.uploadRate > 0) return 2;
  return 3;
}

/// The torrents the Overview shows, in the order it shows them.
///
/// Sorted rather than filtered: a daemon with nothing downloading still has
/// something worth showing, and the header's subtitle carries the counts.
List<DelugeTorrent> delugeTransferring(
  List<DelugeTorrent> torrents, {
  int limit = delugeTransferringLimit,
}) {
  final sorted = [...torrents];
  sorted.sort((a, b) {
    final byRank = delugeFocusRank(a).compareTo(delugeFocusRank(b));
    if (byRank != 0) return byRank;
    final byQueue = a.queuePosition.compareTo(b.queuePosition);
    // Name last, so two torrents outside the queue (`-1`, every finished one)
    // do not swap places between two polls and make the region flicker.
    return byQueue != 0 ? byQueue : a.name.compareTo(b.name);
  });
  return List.unmodifiable(sorted.take(limit));
}

/// The Transferring header's second line: `2 downloading · 18 seeding`, or `—`
/// while the list has not been read.
String delugeTransferringSubtitle(List<DelugeTorrent>? torrents) {
  if (torrents == null) return '—';
  final downloading = torrents
      .where((t) => t.status == DelugeStatus.downloading)
      .length;
  final seeding = torrents
      .where((t) => t.status == DelugeStatus.seeding)
      .length;
  return '$downloading downloading\u00A0· $seeding seeding';
}

/// The sample of the queue the Overview draws.
final delugeTransferringProvider =
    FutureProvider.autoDispose<List<DelugeTorrent>>((ref) async {
      return delugeTransferring(await ref.watch(delugeTorrentsProvider.future));
    }, retry: noProviderRetry);

// ─── Labels ─────────────────────────────────────────────────────────────────

/// One label and how many torrents are filed under it.
@immutable
class DelugeLabelTally {
  const DelugeLabelTally({required this.label, required this.count});

  final String label;
  final int count;

  /// The row as a sentence: a word and a bare numeral read aloud in sequence
  /// are a phrase, not a fact.
  String get spoken =>
      joinSpokenParts([label, count == 1 ? '1 torrent' : '$count torrents']);

  @override
  bool operator ==(Object other) =>
      other is DelugeLabelTally && other.label == label && other.count == count;

  @override
  int get hashCode => Object.hash(label, count);
}

/// The Label plugin's labels with their counts, or that the plugin is off.
@immutable
class DelugeLabels {
  const DelugeLabels({required this.pluginOn, this.tallies = const []});

  final bool pluginOn;
  final List<DelugeLabelTally> tallies;
}

/// Every label, busiest first and then alphabetically, so the order holds
/// between two polls.
///
/// [names] is the plugin's own list: unlike Transmission's, a Deluge label is a
/// record of its own and outlives its last torrent, so an empty one is listed
/// with a zero. A label only a torrent names (made since that list was read) is
/// counted too.
DelugeLabels delugeLabelTallies(
  List<DelugeTorrent> torrents,
  List<String>? names,
) {
  if (names == null) return const DelugeLabels(pluginOn: false);
  final counts = {
    for (final name in names)
      if (name.trim().isNotEmpty) name.trim(): 0,
  };
  for (final torrent in torrents) {
    if (torrent.label.isEmpty) continue;
    counts[torrent.label] = (counts[torrent.label] ?? 0) + 1;
  }
  final tallies = [
    for (final MapEntry(:key, :value) in counts.entries)
      DelugeLabelTally(label: key, count: value),
  ];
  tallies.sort((a, b) {
    final byCount = b.count.compareTo(a.count);
    return byCount != 0 ? byCount : a.label.compareTo(b.label);
  });
  return DelugeLabels(pluginOn: true, tallies: List.unmodifiable(tallies));
}

final delugeLabelsProvider = FutureProvider.autoDispose<DelugeLabels>((
  ref,
) async {
  // Both asked at once, awaited one by one: a failure then reaches the page as
  // the client threw it, with its reason.
  final names = ref.watch(delugeLabelNamesProvider.future);
  final torrents = await ref.watch(delugeTorrentsProvider.future);
  return delugeLabelTallies(torrents, await names);
}, retry: noProviderRetry);

// ─── Session ────────────────────────────────────────────────────────────────

/// One line of the Session region: what the setting is, what it is set to, and
/// why that matters.
@immutable
class DelugeSessionFact {
  const DelugeSessionFact({
    required this.label,
    required this.value,
    this.detail = '',
    required this.icon,
    this.tone = StatusTone.neutral,
  });

  final String label;

  /// Its value, already rendered. `—` when the daemon did not answer.
  final String value;

  /// Why the value is worth a line. Empty when it is self-evident.
  final String detail;

  final IconData icon;

  /// Neutral for every setting at rest: a choice the user made is not a fault.
  final StatusTone tone;

  /// Label and value together, and not in the row's trailing slot, which is
  /// shaped for a figure: these values are prose.
  String get titleLine => '$label\u00A0· $value';

  String get spoken =>
      joinSpokenParts([label, value, spokenFromDotted(detail)]);
}

/// The Session region's rows.
///
/// [freeSpaceBytes] is null when it could not be measured, and renders `—` and
/// not `0 B`: "the disk is full" and "nobody could say" are opposite readings.
List<DelugeSessionFact> delugeSessionFacts(
  DelugeSession session, {
  required DelugeStats stats,
  int? freeSpaceBytes,
}) {
  final down = session.maxDownloadSpeed;
  final up = session.maxUploadSpeed;
  return List.unmodifiable([
    // Leads when it is so, because it explains every other figure on the page:
    // each torrent then reads as stopped, and nobody stopped them.
    if (session.isPaused)
      const DelugeSessionFact(
        label: 'Session',
        value: 'Stopped',
        detail: 'every torrent is held until it starts again',
        icon: Icons.pause_circle_outline_rounded,
        tone: StatusTone.info,
      ),
    DelugeSessionFact(
      label: 'Downloaded this session',
      value: sessionBytesLabel(stats.downloadedBytes),
      icon: Icons.south_rounded,
    ),
    DelugeSessionFact(
      label: 'Uploaded this session',
      value: sessionBytesLabel(stats.uploadedBytes),
      icon: Icons.north_rounded,
    ),
    DelugeSessionFact(
      label: 'Session ratio',
      value: sessionRatioLabel(
        downloaded: stats.downloadedBytes,
        uploaded: stats.uploadedBytes,
      ),
      icon: Icons.balance_rounded,
    ),
    DelugeSessionFact(
      label: 'Download limit',
      value: down == null ? '—' : delugeLimitLabel(down),
      icon: Icons.south_rounded,
    ),
    DelugeSessionFact(
      label: 'Upload limit',
      value: up == null ? '—' : delugeLimitLabel(up),
      icon: Icons.north_rounded,
    ),
    DelugeSessionFact(
      label: 'Incoming connections',
      // Whether a peer has got in from outside, which is a measurement and not
      // a port test: `None yet` on a daemon just started means only that.
      value: switch (stats.hasIncomingConnections) {
        null => '—',
        true => 'Received',
        false => 'None yet',
      },
      icon: Icons.router_outlined,
    ),
    DelugeSessionFact(
      label: 'Free space',
      value: freeSpaceBytes == null ? '—' : formatBytes(freeSpaceBytes),
      // The path is the daemon's: `/downloads` in a container is not the
      // user's `/downloads`.
      detail: session.downloadLocation.isEmpty
          ? 'download folder unknown'
          : session.downloadLocation,
      icon: Icons.sd_storage_outlined,
      // The one fault this region can carry: a volume with nothing left is why
      // the next download will fail.
      tone: freeSpaceBytes == 0 ? StatusTone.warning : StatusTone.neutral,
    ),
  ]);
}

/// Free bytes on the volume downloads are written to, or null.
///
/// Null rather than a throw: a daemon that cannot measure its folder has still
/// told us everything else in the region.
final delugeFreeSpaceProvider = FutureProvider.autoDispose<int?>((ref) async {
  final session = await ref.watch(delugeSessionProvider.future);
  if (session.downloadLocation.isEmpty) return null;
  try {
    return await ref
        .watch(delugeClientProvider)
        .freeSpace(session.downloadLocation);
  } catch (_) {
    return null;
  }
}, retry: noProviderRetry);

final delugeSessionFactsProvider =
    FutureProvider.autoDispose<List<DelugeSessionFact>>((ref) async {
      final session = await ref.watch(delugeSessionProvider.future);
      final stats = await ref.watch(delugeStatsProvider.future);
      final free = await ref.watch(delugeFreeSpaceProvider.future);
      return delugeSessionFacts(session, stats: stats, freeSpaceBytes: free);
    }, retry: noProviderRetry);

// ─── Finished today ─────────────────────────────────────────────────────────

/// One torrent that finished downloading today.
@immutable
class DelugeFinishedItem {
  const DelugeFinishedItem({
    required this.name,
    required this.detail,
    required this.ratioLabel,
    required this.tone,
    required this.doneAt,
  });

  final String name;

  /// Size, how long ago, and what it is doing now.
  final String detail;

  /// `ratio 2.60`, or `—` when there is none.
  final String ratioLabel;

  final StatusTone tone;

  final DateTime doneAt;

  String get spoken =>
      joinSpokenParts([name, spokenFromDotted(detail), ratioLabel]);
}

/// The torrents whose download completed on the local calendar day of [now],
/// newest first, capped at [limit].
///
/// A calendar day rather than a rolling twenty-four hours: the region is headed
/// `today`. A `completed_time` of `0` is "never", not 1970.
List<DelugeFinishedItem> delugeFinishedToday(
  List<DelugeTorrent> torrents, {
  required DateTime now,
  int limit = delugeFinishedTodayLimit,
}) {
  final local = now.toLocal();
  final items = <DelugeFinishedItem>[];

  for (final torrent in torrents) {
    if (torrent.completedDate <= 0) continue;
    final doneAt = DateTime.fromMillisecondsSinceEpoch(
      torrent.completedDate * 1000,
    ).toLocal();
    if (doneAt.year != local.year ||
        doneAt.month != local.month ||
        doneAt.day != local.day) {
      continue;
    }
    items.add(
      DelugeFinishedItem(
        name: torrent.name,
        detail: joinDisplayParts([
          formatSize(torrent.totalSize),
          formatSampleAge(doneAt, now: now),
          (torrent.warning ?? torrent.statusLabel).toLowerCase(),
        ]),
        ratioLabel: torrent.ratio < 0 ? '—' : 'ratio ${torrent.ratioLabel}',
        tone: delugeTorrentTone(torrent),
        doneAt: doneAt,
      ),
    );
  }

  items.sort((a, b) => b.doneAt.compareTo(a.doneAt));
  return List.unmodifiable(items.take(limit));
}

/// What finished today.
final delugeFinishedTodayProvider =
    FutureProvider.autoDispose<List<DelugeFinishedItem>>((ref) async {
      final torrents = await ref.watch(delugeTorrentsProvider.future);
      return delugeFinishedToday(torrents, now: DateTime.now());
    }, retry: noProviderRetry);
