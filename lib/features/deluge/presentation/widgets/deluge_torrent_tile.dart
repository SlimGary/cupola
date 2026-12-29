import 'package:material_ui/material_ui.dart';

import 'package:cupola/core/utils/dot_separator.dart';
import 'package:cupola/core/utils/duration_format.dart';
import 'package:cupola/core/utils/percent_format.dart';
import 'package:cupola/core/widgets/download_queue_tile.dart';
import 'package:cupola/core/widgets/status_badge.dart';
import 'package:cupola/features/settings/domain/service_key.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/deluge/domain/deluge_tone.dart';

/// A Deluge torrent, on the app's one queue plate ([DownloadQueueTile]).
///
/// What is Deluge's is below: its status vocabulary, the error it reports, the
/// two rates and the ratio. The command menu is the screen's.
class DelugeTorrentTile extends StatelessWidget {
  const DelugeTorrentTile({
    super.key,
    required this.torrent,
    this.actions,
    this.sampleAge,
    this.selected = false,
    this.onTap,
    this.onLongPress,
  }) : _inGroup = false,
       sortDetail = null,
       highlightWarning = true,
       showStatusMarker = true;

  const DelugeTorrentTile.preview({
    super.key,
    required this.torrent,
    this.sampleAge,
  }) : _inGroup = true,
       actions = null,
       sortDetail = null,
       highlightWarning = true,
       showStatusMarker = true,
       selected = false,
       onTap = null,
       onLongPress = null;

  const DelugeTorrentTile.inGroup({
    super.key,
    required this.torrent,
    this.actions,
    this.sampleAge,
    this.sortDetail,
    required this.highlightWarning,
    required this.showStatusMarker,
    this.selected = false,
    this.onTap,
    this.onLongPress,
  }) : _inGroup = true;

  final String? sortDetail;
  final bool highlightWarning;
  final bool showStatusMarker;

  final bool _inGroup;

  final DelugeTorrent torrent;

  /// How old this row's figures are, when the page is showing the last list it
  /// read under a fault band; null when they are current. The plate trades its
  /// second line for it (see [DownloadQueueTile.sampleAge]).
  final Duration? sampleAge;

  /// The row's trailing ⋯.
  ///
  /// A slot rather than a menu built here, for the reason the plate takes one:
  /// the commands dispatch through the screen's `ref`, and a tile that reached
  /// for a provider would be a screen again. The commands sit behind a 44pt
  /// trailing target rather than a long-press: a menu reachable only by
  /// long-press is a menu a pointer user and a switch user cannot reach at all.
  final Widget? actions;

  /// Whether this row is part of a multi-select; the plate draws the fill and
  /// the border.
  final bool selected;

  /// A tap opens the torrent's own page, or adds the row to a selection already
  /// being made; a long press starts one.
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    // The reason when there is one, the plain status otherwise.
    final warning = highlightWarning ? torrent.warning : null;
    final incoming = torrent.isIncoming;

    final tile = _inGroup ? DownloadQueueTile.inGroup : DownloadQueueTile.new;
    return tile(
      title: torrent.name,
      // One figure, chosen by direction: what is left while bytes are coming
      // in, the ratio once there is nothing left to arrive.
      // While it moves, how long the rest will take beside what is left, as
      // the other clients' rows say it; no estimate, no clause.
      subtitleLead: sortDetail,
      subtitle: incoming
          ? [
              torrent.remainingLabel,
              if (torrent.eta > 0 && torrent.downloadRate > 0)
                formatTimeSpan(Duration(seconds: torrent.eta)),
            ].join(dotSeparator)
          : torrent.ratio < 0
          ? torrent.sizeLabel
          : 'Ratio ${torrent.ratioLabel}',
      progress: _drawsBar ? _progress : null,
      percentage: wholePercent(_progress * 100),
      accent: ServiceKey.deluge.accent,
      statusLabel: warning ?? torrent.statusLabel,
      showStatusMarker: showStatusMarker,
      statusTone: _tone,
      metrics: [
        if (torrent.downloadRate > 0)
          DownloadQueueMetric(
            label: '↓ ${torrent.downloadSpeedLabel}',
            accented: true,
            // The arrow carries the whole meaning and screen readers disagree
            // about it: some skip it, some name the character. Spelt out, it
            // is a sentence.
            spoken: 'downloading at ${torrent.downloadSpeedLabel}',
          ),
        if (torrent.uploadRate > 0)
          DownloadQueueMetric(
            label: '↑ ${torrent.uploadSpeedLabel}',
            spoken: 'uploading at ${torrent.uploadSpeedLabel}',
          ),
      ],
      actions: actions,
      sampleAge: sampleAge,
      selected: selected,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }

  /// How far the row's work has got: the check itself while one runs, the
  /// download otherwise.
  double get _progress => torrent.status == DelugeStatus.checking
      ? torrent.checkProgress
      : torrent.progress;

  /// Whether this torrent has a transfer worth drawing a bar for.
  ///
  /// A finished torrent has none: a full bar under a seeding row reads as
  /// "finishing" about something that finished. Nor does one that is only
  /// queued, or one the daemon has stopped with an error: a 0% bar under either
  /// says "stuck" about a transfer that has not begun. A *stopped* torrent
  /// keeps its bar, because where it got to is the thing the user stopped it
  /// at.
  bool get _drawsBar =>
      _progress < 1 &&
      torrent.status != DelugeStatus.error &&
      torrent.status != DelugeStatus.queued;

  StatusTone get _tone =>
      delugeTorrentTone(torrent, includeWarning: highlightWarning);
}
