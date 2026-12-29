/// Deluge's states in the app's five tones, in one place: the queue plate, the
/// Overview's Finished region and the torrent page draw the same torrent and
/// cannot disagree about it.
library;

import 'package:cupola/core/status/media_status.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';

/// How a torrent's current state reads on the five-arm tone rule.
///
///  * **amber** for anything [DelugeTorrent.warning] names: an error the daemon
///    reported, or a download that stopped receiving. The daemon answered, so
///    never red.
///  * **green** for seeding, the one state that means "this one is done".
///  * **blue** for work in flight and for a torrent waiting its turn.
///  * **neutral** for a deliberate stop, and for a state this app has no name
///    for: an unknown word is not evidence of anything.
StatusTone delugeTorrentTone(
  DelugeTorrent torrent, {
  bool includeWarning = true,
}) {
  if (includeWarning && torrent.warning != null) return StatusTone.warning;
  return switch (torrent.status) {
    DelugeStatus.seeding => StatusTone.success,
    DelugeStatus.downloading ||
    DelugeStatus.checking ||
    DelugeStatus.queued ||
    DelugeStatus.allocating ||
    DelugeStatus.moving => StatusTone.info,
    DelugeStatus.error => StatusTone.warning,
    DelugeStatus.paused || DelugeStatus.unknown => StatusTone.neutral,
  };
}

/// How the torrent's last announce reads: green once a tracker answered, amber
/// when it failed, neutral while nothing has been heard either way.
StatusTone delugeTrackersTone(DelugeTrackers trackers) {
  if (trackers.isWorking) return StatusTone.success;
  return trackers.hasFailed ? StatusTone.warning : StatusTone.neutral;
}
