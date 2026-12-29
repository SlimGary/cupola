import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:cupola/core/lifecycle/gated_poll.dart';
import 'package:cupola/core/providers/provider_retry.dart';
import 'package:cupola/core/status/read_clock.dart';
import 'package:cupola/features/deluge/data/deluge_client.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/services/presentation/services_provider.dart';
import 'package:cupola/features/settings/data/connection_providers.dart';
import 'package:cupola/features/settings/data/settings_provider.dart';
import 'package:cupola/features/settings/domain/service_key.dart';

/// Deluge client bound to the current settings.
///
/// Throws if Deluge is not configured; widgets must check
/// `settings.isServiceConfigured(ServiceKey.deluge)` before reading.
///
/// Deliberately **one long-lived client per configuration** rather than one per
/// call. Three pieces of state make that load-bearing: the session cookie,
/// which costs a sign-in to relearn, the refused-password flag, which keeps a
/// polling screen from filling the Web UI's log with failures, and the restarts
/// the client has seen, which tell a stuck torrent from one just started.
final delugeClientProvider = _deluge.lens;

final delugeClientForProvider = _deluge.forConnection;

final _deluge = ConnectionProviders<DelugeClient>.transport(
  ServiceKey.deluge,
  create: (ref, transport) => DelugeClient(
    url: transport.url,
    password: transport.secretOrNull,
    certFingerprint: transport.pin,
    accessHeaders: transport.access.headers(),
    onlyAtHome: transport.onlyAtHomeOf(ServiceKey.deluge),
  ),
  close: (client) => client.close(),
);

/// Every torrent the daemon knows about.
///
/// Noted as read (`ReadClock`) right after the answer lands, for the connection
/// this build resolved, so a page that keeps this list under a fault band can
/// say how old it is.
final delugeTorrentsProvider = FutureProvider<List<DelugeTorrent>>((ref) async {
  final client = ref.watch(delugeClientProvider);
  final noteRead = ref.queueReadNoter(ServiceKey.deluge);
  final torrents = await client.torrents();
  noteRead();
  return torrents;
}, retry: noProviderRetry);

/// Aggregate counters: speeds, totals and peers.
final delugeStatsProvider = FutureProvider<DelugeStats>((ref) async {
  return ref.watch(delugeClientProvider).stats();
}, retry: noProviderRetry);

/// Daemon settings: version, limits, plugins, and whether the session is held.
final delugeSessionProvider = FutureProvider<DelugeSession>((ref) async {
  return ref.watch(delugeClientProvider).session();
}, retry: noProviderRetry);

/// The Label plugin's own list, used or not; null when the plugin is off.
///
/// Its own read, off the three-second poll: a label is made by hand and seldom,
/// and the counts beside each come from the torrents.
final delugeLabelNamesProvider = FutureProvider.autoDispose<List<String>?>((
  ref,
) async {
  return ref.watch(delugeClientProvider).labels();
}, retry: noProviderRetry);

/// The Deluge queue's poll interval, the other torrent clients' own.
const delugePollInterval = Duration(seconds: 3);

/// The clock id of the Deluge queue's poll (`PollClock`).
const delugePollId = 'deluge.queue';

/// The queue's live refresh, for as long as the queue is the page on screen
/// (`watchWhileLive`), and never over a read still in flight, which a
/// black-holed host would otherwise keep restarting before it could fail.
final delugePollingProvider = Provider.autoDispose<void>((ref) {
  ref.gatedPoll(
    id: delugePollId,
    interval: delugePollInterval,
    onTick: () {
      ref.readAgainUnlessInFlight([
        delugeTorrentsProvider,
        delugeStatsProvider,
        delugeSessionProvider,
      ]);
      // The page's band reads the probe: asked on its own, so a list stuck
      // in flight does not hold back the word that the server went quiet.
      readProbeAgainUnlessInFlight(ref, ServiceKey.deluge);
    },
  );
});

/// The one torrent the detail page shows, out of the list the queue already
/// holds: its summary takes no read of its own.
///
/// Null when the daemon no longer holds it (removed from elsewhere), which the
/// page reads as "gone" rather than as a failure. The hash is matched without
/// regard to case: a deep link is written by hand or copied out of another
/// client.
final delugeTorrentProvider = FutureProvider.family<DelugeTorrent?, String>((
  ref,
  hash,
) async {
  final torrents = await ref.watch(delugeTorrentsProvider.future);
  final wanted = hash.trim().toLowerCase();
  for (final torrent in torrents) {
    if (torrent.hash == wanted) return torrent;
  }
  return null;
}, retry: noProviderRetry);

/// One torrent's files, read only by its page's Files tab and never by the
/// list poll.
final delugeTorrentFilesProvider =
    FutureProvider.family<List<DelugeTorrentFile>, String>((ref, hash) async {
      return ref.watch(delugeClientProvider).torrentFiles(hash);
    }, retry: noProviderRetry);

/// One torrent's trackers, read only by its page's Trackers tab.
final delugeTorrentTrackersProvider =
    FutureProvider.family<DelugeTrackers, String>((ref, hash) async {
      return ref.watch(delugeClientProvider).torrentTrackers(hash);
    }, retry: noProviderRetry);

/// One torrent's own live refresh, while its page is the page on screen.
///
/// The list's poll is gated off under a pushed page, so without this the detail
/// would be frozen at the answer it opened with. It reads the list again, and
/// the files and trackers only this page shows, never over a request still in
/// flight.
final delugeDetailPollingProvider = Provider.autoDispose.family<void, String>((
  ref,
  hash,
) {
  ref.gatedPoll(
    id: 'deluge.detail.$hash',
    interval: delugePollInterval,
    onTick: () => ref.readAgainUnlessInFlight([
      delugeTorrentsProvider,
      delugeTorrentFilesProvider(hash),
      delugeTorrentTrackersProvider(hash),
    ]),
  );
});

/// The torrents a person has selected on the queue, by hash.
///
/// Auto-disposed with the queue page: a selection belongs to the list it was
/// made in. Keyed by the active instance id, so a selection made on one daemon
/// never reads as a selection on another when the lens moves in place.
final selectedDelugeHashesProvider = StateProvider.autoDispose
    .family<Set<String>, String>((ref, instanceId) => {});
