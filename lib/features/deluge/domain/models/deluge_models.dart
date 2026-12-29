import 'package:cupola/core/status/lexicon.dart';
import 'package:cupola/core/utils/dynamic_map_utils.dart';
import 'package:cupola/core/utils/percent_format.dart';
import 'package:cupola/core/utils/unit_space.dart';
import 'package:cupola/features/qbittorrent/domain/models/parse_utils.dart';

/// Deluge's `state` field.
///
/// A word on the wire, not a code. Two of them hide a second meaning, which is
/// why the direction of a torrent is read from [DelugeTorrent] and not from
/// here: `Queued` is a download waiting its turn **or** a finished torrent
/// waiting to seed, and `Downloading` also covers a magnet still asking its
/// peers for the metadata.
enum DelugeStatus {
  downloading('Downloading', 'Downloading'),
  seeding('Seeding', 'Seeding'),

  /// Deluge's own word is `Paused`. The app says `Stopped` for a download
  /// somebody halted, on every client (`StateWord.stopped`).
  paused('Paused', 'Stopped'),
  checking('Checking', 'Checking'),
  queued('Queued', 'Queued'),
  allocating('Allocating', 'Allocating'),
  moving('Moving', 'Moving files'),
  error('Error', 'Error'),
  unknown('', 'Unknown');

  const DelugeStatus(this.wire, this.label);

  final String wire;
  final String label;

  static DelugeStatus fromWire(String state) {
    for (final value in values) {
      if (value != unknown && value.wire == state) return value;
    }
    return unknown;
  }
}

/// A file's priority, by the values Deluge 2 stores: `0` is a file the torrent
/// does not fetch at all, which is this API's only way to say "not wanted".
enum DelugeFilePriority {
  skip(0, 'Skip'),
  low(1, 'Low'),
  normal(4, 'Normal'),
  high(7, 'High');

  const DelugeFilePriority(this.code, this.label);

  final int code;
  final String label;

  /// The level [code] falls in. libtorrent keeps eight of them and Deluge's
  /// own windows name four, so a value another client wrote in between reads
  /// as the named level at or below it.
  static DelugeFilePriority fromCode(int code) => switch (code) {
    <= 0 => skip,
    < 4 => low,
    < 7 => normal,
    _ => high,
  };
}

/// Where a torrent should move in the queue.
enum DelugeQueueMove {
  top('core.queue_top'),
  up('core.queue_up'),
  down('core.queue_down'),
  bottom('core.queue_bottom');

  const DelugeQueueMove(this.method);

  /// The RPC method name this move maps to.
  final String method;
}

/// The key under which the client keeps [DelugeTorrent.resumedOn] on a
/// torrent's raw fields. Cupola's own, never sent and never on the wire.
const String kDelugeResumedOn = 'cupola.resumed_on';

/// One torrent, as returned by `core.get_torrents_status`.
class DelugeTorrent {
  const DelugeTorrent({
    required this.hash,
    required this.name,
    required this.status,
    required this.progress,
    this.checkProgress = 0,
    required this.totalSize,
    required this.totalWanted,
    required this.totalRemaining,
    required this.downloadRate,
    required this.uploadRate,
    required this.eta,
    required this.ratio,
    required this.uploaded,
    required this.downloaded,
    required this.downloadLocation,
    required this.message,
    this.trackerHost = '',
    this.trackerStatus = '',
    required this.addedDate,
    required this.completedDate,
    this.lastDownloadDate = 0,
    this.startDate = 0,
    this.isStalled = false,
    this.numSeeds = 0,
    this.numPeers = 0,
    this.totalSeeds = -1,
    this.totalPeers = -1,
    required this.queuePosition,
    required this.isFinished,
    this.label = '',
    this.maxDownloadSpeed = -1,
    this.maxUploadSpeed = -1,
    this.missingSortFields = const {},
  });

  /// How long an unfinished download goes with nothing arriving before
  /// [isStalled]. The app-wide thirty minutes behind the word `Stuck`
  /// (`stuckAfter` in `download_client_faults.dart`); a test holds the two
  /// equal, since that file reads this one.
  static const Duration stalledAfter = Duration(minutes: 30);

  /// The info hash, lower case: Deluge's one identifier, durable across a
  /// daemon restart, and what every write takes.
  final String hash;
  final String name;
  final DelugeStatus status;

  /// 0..1, of the **download**.
  ///
  /// Not the wire's `progress`, which is the progress of the torrent's current
  /// task: Deluge answers `100` for any torrent in `Error`, however little it
  /// holds, and the share of files already copied while it is `Moving`. Taken
  /// literally, a download broken at 3% would draw a full bar. So it is worked
  /// out from `total_wanted` and `total_remaining`, which mean one thing in
  /// every state.
  final double progress;

  /// 0..1 while [DelugeStatus.checking] is running: there the wire's own
  /// figure is the one worth showing.
  final double checkProgress;

  final int totalSize;

  /// What this torrent weighs with its skipped files left out;
  /// [totalRemaining] is measured against it.
  final int totalWanted;
  final int totalRemaining;

  /// Bytes per second. (Every *limit* in this API is KiB per second instead;
  /// see `DelugeClient.setSpeedLimits`.)
  final int downloadRate;
  final int uploadRate;

  /// Seconds remaining, `0` when Deluge has no estimate.
  final int eta;

  /// Ratio, or `-1` when nothing has been downloaded to divide by.
  final double ratio;

  final int uploaded;
  final int downloaded;

  /// The download folder **on the daemon's filesystem**, which in a container
  /// is not the user's.
  final String downloadLocation;

  /// The reason for [DelugeStatus.error], in the daemon's words. `OK` at rest.
  final String message;

  final String trackerHost;

  /// The last announce, in Deluge's words: `Announce OK`, `Error: timed out`.
  /// Never a fault on its own: a torrent finds its peers through DHT and peer
  /// exchange with every tracker silent.
  final String trackerStatus;

  /// Epoch seconds. [completedDate] is `0` when it never finished.
  final int addedDate;
  final int completedDate;

  /// When the last byte arrived, epoch seconds; `0` when none ever did.
  ///
  /// Worked out: Deluge answers how long ago that was (`time_since_download`),
  /// not when.
  final int lastDownloadDate;

  /// The earliest moment this torrent can have begun waiting, epoch seconds.
  ///
  /// Deluge does not say when a torrent was last started. It does say how long
  /// it has been active in all (`active_time`), and a torrent active for two
  /// minutes has not waited longer than two minutes, whenever it was added.
  /// The client narrows it further with the restarts it saw itself
  /// ([kDelugeResumedOn]), so a download stopped for a week is not called
  /// stuck the moment it is started again.
  final int startDate;

  /// Downloading, receiving nothing, for [stalledAfter] or more.
  ///
  /// Derived, because Deluge has no such flag: it reports `Downloading` for a
  /// torrent that has not moved in a month.
  final bool isStalled;

  /// Peers this torrent is connected to that have the whole file, and the
  /// others.
  final int numSeeds;
  final int numPeers;

  /// The same two in the whole swarm, from the trackers; `-1` when no tracker
  /// has said.
  final int totalSeeds;
  final int totalPeers;

  /// `-1` for a torrent outside the queue, which every finished one is.
  final int queuePosition;

  final bool isFinished;

  /// The one label the Label plugin files this torrent under, or empty: no
  /// label, or no plugin.
  final String label;

  /// This torrent's own limits, in KiB per second; zero or less is no limit.
  final int maxDownloadSpeed;
  final int maxUploadSpeed;

  /// Wire fields absent or unreadable in this response. A zero on the wire
  /// can sort as zero, while a value defaulted by the parser sorts last.
  final Set<String> missingSortFields;

  /// Whether every wanted byte is here. `is_finished` is Deluge's own word for
  /// it, and it goes false during a re-check, when nothing is missing yet
  /// either.
  bool get isDone => isFinished || (totalWanted > 0 && totalRemaining <= 0);

  /// Whether bytes are (meant to be) coming in: the set Home's in-flight rail
  /// shows. Seeding is left out on purpose, and so is a finished torrent
  /// waiting to seed, whose `Queued` is the same word as a download's.
  bool get isIncoming =>
      !isDone &&
      switch (status) {
        DelugeStatus.downloading ||
        DelugeStatus.queued ||
        DelugeStatus.checking ||
        DelugeStatus.allocating ||
        DelugeStatus.moving => true,
        DelugeStatus.seeding ||
        DelugeStatus.paused ||
        DelugeStatus.error ||
        DelugeStatus.unknown => false,
      };

  /// What the torrent is doing, in one word or two.
  String get statusLabel => switch (status) {
    DelugeStatus.queued when isDone => 'Queued to seed',
    _ => status.label,
  };

  String get remainingLabel => formatSize(totalRemaining);

  String get sizeLabel => formatSize(totalSize);

  String get downloadedLabel => formatSize(downloaded);

  String get uploadedLabel => formatSize(uploaded);

  String get progressPercentLabel => formatPercent(progress * 100, decimals: 1);

  String get downloadLimitLabel => delugeLimitLabel(maxDownloadSpeed);

  String get uploadLimitLabel => delugeLimitLabel(maxUploadSpeed);

  String get downloadSpeedLabel => formatSpeed(downloadRate);

  String get uploadSpeedLabel => formatSpeed(uploadRate);

  String get etaLabel => eta <= 0 ? 'Unknown' : formatDuration(eta);

  String get ratioLabel => ratio < 0 ? '—' : ratio.toStringAsFixed(2);

  /// Why this torrent is not progressing, or null when nothing is wrong.
  String? get warning {
    if (status == DelugeStatus.error) {
      final said = message.trim();
      return said.isEmpty || said == 'OK' ? 'Error' : said;
    }
    return isStalled ? StateWord.stuck.label : null;
  }

  /// Reads one torrent of an answer that arrived at [readAt] (epoch seconds):
  /// Deluge dates a transfer by its age, so a date needs the moment it was
  /// read.
  factory DelugeTorrent.fromJson(
    Map<String, dynamic> json, {
    required int readAt,
  }) {
    final status = DelugeStatus.fromWire(json['state']?.toString() ?? '');
    final wanted = parseInt(json['total_wanted']);
    final remaining = parseInt(json['total_remaining']);
    final reported = (parseDouble(json['progress']) / 100)
        .clamp(0, 1)
        .toDouble();
    final added = parseInt(json['time_added']);
    final rate = parseInt(json['download_payload_rate']);
    final finished = parseBool(json['is_finished']);

    final sinceDownload = intOrNull(json['time_since_download']) ?? -1;
    final lastDownload = sinceDownload < 0 ? 0 : readAt - sinceDownload;
    final active = intOrNull(json['active_time']);
    final resumed = parseInt(json[kDelugeResumedOn]);
    final activeSince = active == null ? 0 : readAt - active;
    final started = resumed > activeSince ? resumed : activeSince;

    final waitingSince = [
      lastDownload,
      added,
      started,
    ].reduce((a, b) => a > b ? a : b);

    return DelugeTorrent(
      hash: (json['hash']?.toString() ?? '').toLowerCase(),
      name: json['name']?.toString() ?? '',
      status: status,
      progress: wanted > 0
          ? ((wanted - remaining) / wanted).clamp(0, 1).toDouble()
          // No size yet: a magnet without its metadata. Its own figure stands,
          // but for the two states where that figure is about something else.
          : status == DelugeStatus.error || status == DelugeStatus.moving
          ? 0
          : reported,
      checkProgress: status == DelugeStatus.checking ? reported : 0,
      totalSize: parseInt(json['total_size']),
      totalWanted: wanted,
      totalRemaining: remaining,
      downloadRate: rate,
      uploadRate: parseInt(json['upload_payload_rate']),
      eta: parseInt(json['eta']),
      // Defaults to -1 rather than 0: a field left out is no ratio, not a bad
      // one.
      ratio: doubleOrNull(json['ratio']) ?? -1,
      uploaded: parseInt(json['total_uploaded']),
      downloaded: parseInt(json['all_time_download']),
      downloadLocation: json['download_location']?.toString() ?? '',
      message: json['message']?.toString() ?? '',
      trackerHost: json['tracker_host']?.toString() ?? '',
      trackerStatus: json['tracker_status']?.toString() ?? '',
      addedDate: added,
      completedDate: parseInt(json['completed_time']),
      lastDownloadDate: lastDownload,
      startDate: started,
      isStalled:
          status == DelugeStatus.downloading &&
          !finished &&
          rate <= 0 &&
          waitingSince > 0 &&
          readAt - waitingSince >= stalledAfter.inSeconds,
      numSeeds: parseInt(json['num_seeds']),
      numPeers: parseInt(json['num_peers']),
      totalSeeds: intOrNull(json['total_seeds']) ?? -1,
      totalPeers: intOrNull(json['total_peers']) ?? -1,
      queuePosition: intOrNull(json['queue']) ?? -1,
      isFinished: finished,
      label: json['label']?.toString().trim() ?? '',
      maxDownloadSpeed: intOrNull(json['max_download_speed']) ?? -1,
      maxUploadSpeed: intOrNull(json['max_upload_speed']) ?? -1,
      missingSortFields: Set.unmodifiable({
        for (final field in _sortFields)
          if (num.tryParse(json[field]?.toString() ?? '')?.isFinite != true)
            field,
      }),
    );
  }

  static const _sortFields = [
    'queue',
    'progress',
    'eta',
    'download_payload_rate',
    'upload_payload_rate',
    'total_size',
    'time_added',
  ];
}

/// A limit as it applies: Deluge writes `-1` for none, and hands libtorrent a
/// zero that means the same.
String delugeLimitLabel(num kibPerSec) =>
    kibPerSec > 0 ? withUnit(kibPerSec.round(), 'KB/s') : 'No limit';

/// One file of a torrent.
class DelugeTorrentFile {
  const DelugeTorrentFile({
    required this.index,
    required this.name,
    required this.size,
    required this.progress,
    required this.priority,
  });

  /// The file's position in the torrent, which is the position its priority
  /// has in the list a write sends.
  final int index;

  /// The path inside the torrent's folder.
  final String name;
  final int size;

  /// 0..1.
  final double progress;
  final DelugeFilePriority priority;

  String get sizeFormatted => formatSize(size);

  String get progressFormatted => formatPercent(progress * 100, decimals: 1);

  /// Joins `files` with the two flat arrays that answer beside it, by
  /// position. A magnet that has no metadata yet has no files.
  static List<DelugeTorrentFile> listFromJson(Map<String, dynamic> json) {
    final files = json['files'];
    if (files is! List) return const [];
    final progress = json['file_progress'];
    final priorities = json['file_priorities'];
    Object? at(Object? list, int index) =>
        list is List && index < list.length ? list[index] : null;
    return [
      for (final (position, file) in files.indexed)
        if (file is Map)
          () {
            final index = intOrNull(file['index']) ?? position;
            return DelugeTorrentFile(
              index: index,
              name: file['path']?.toString() ?? '',
              size: parseInt(file['size']),
              progress: parseDouble(at(progress, index)).clamp(0, 1).toDouble(),
              priority: DelugeFilePriority.fromCode(
                intOrNull(at(priorities, index)) ??
                    DelugeFilePriority.normal.code,
              ),
            );
          }(),
    ];
  }
}

/// One tracker of a torrent.
class DelugeTracker {
  const DelugeTracker({
    required this.url,
    required this.tier,
    required this.isCurrent,
    this.message = '',
  });

  final String url;
  final int tier;

  /// Whether this is the tracker the torrent's last announce went to, and so
  /// the one [DelugeTrackers.status] is about.
  final bool isCurrent;

  /// The tracker's own words to this torrent, when it sent any.
  final String message;
}

/// A torrent's trackers, with the one announce result Deluge reports.
///
/// The result belongs to the torrent and not to a row. Each entry of the
/// wire's `trackers` has fields for its own (`verified`, `fails`, the scrape
/// counts), and Deluge fills them in only while an announce is under way: a
/// tracker that has just answered reads `verified: false` with zero seeds.
/// Printed per row, that is a healthy tracker reported as silent, so they are
/// not read.
class DelugeTrackers {
  const DelugeTrackers({
    required this.trackers,
    required this.status,
    required this.nextAnnounceSeconds,
    required this.totalSeeds,
    required this.totalPeers,
  });

  final List<DelugeTracker> trackers;

  /// `Announce OK`, `Announce Sent`, `Error: timed out`, or empty.
  final String status;
  final int nextAnnounceSeconds;

  /// The swarm as the trackers count it, `-1` when none has said.
  final int totalSeeds;
  final int totalPeers;

  /// Deluge translates none of these on the wire: `Error:` and `Warning:` are
  /// the prefixes its alert handlers write.
  bool get hasFailed => status.startsWith('Error');

  bool get isWorking => status == 'Announce OK';

  String get statusLabel {
    if (isWorking) return 'Working';
    if (hasFailed) return 'Last announce failed';
    if (status == 'Announce Sent') return 'Announcing';
    return status.isEmpty ? 'Not announced yet' : status;
  }

  /// What the tracker, or the network, said about a failure: `timed out`.
  String get failureReason {
    if (!hasFailed) return '';
    final colon = status.indexOf(':');
    return colon < 0 ? '' : status.substring(colon + 1).trim();
  }

  static String countLabel(int count) => count < 0 ? '—' : '$count';

  String get nextAnnounceLabel =>
      nextAnnounceSeconds <= 0 ? '—' : formatDuration(nextAnnounceSeconds);

  factory DelugeTrackers.fromJson(Map<String, dynamic> json) {
    final raw = json['trackers'];
    final host = json['tracker_host']?.toString().toLowerCase() ?? '';
    final entries = [
      if (raw is List)
        for (final entry in raw)
          if (entry is Map) entry,
    ];
    // `tracker_host` is the domain without its subdomain, so several trackers
    // of one site can match it: the first is the one a tier starts at.
    var current = -1;
    if (host.isNotEmpty) {
      current = entries.indexWhere((entry) {
        final at = Uri.tryParse(entry['url']?.toString() ?? '')?.host ?? '';
        final name = at.toLowerCase();
        return name == host || name.endsWith('.$host');
      });
    }
    return DelugeTrackers(
      trackers: [
        for (final (index, entry) in entries.indexed)
          DelugeTracker(
            url: entry['url']?.toString() ?? '',
            tier: parseInt(entry['tier']),
            isCurrent: index == current,
            message: entry['message']?.toString() ?? '',
          ),
      ],
      status: json['tracker_status']?.toString() ?? '',
      nextAnnounceSeconds: parseInt(json['next_announce']),
      totalSeeds: intOrNull(json['total_seeds']) ?? -1,
      totalPeers: intOrNull(json['total_peers']) ?? -1,
    );
  }
}

/// How Deluge treats encrypted peer connections, by `enc_in_policy` and
/// `enc_out_policy`.
enum DelugeEncryption {
  forced(0, 'Required'),
  enabled(1, 'Preferred'),
  disabled(2, 'Off');

  const DelugeEncryption(this.code, this.label);

  final int code;
  final String label;

  static DelugeEncryption? tryFromCode(int? code) {
    for (final value in values) {
      if (value.code == code) return value;
    }
    return null;
  }
}

/// The daemon's version, its plugins and the part of its settings this app
/// reads.
///
/// **The figures are nullable on purpose.** `core.get_config_values` answers
/// null for a key the daemon does not have, and null has to reach the page as
/// an em dash: `0` is a value several of these can hold.
class DelugeSession {
  const DelugeSession({
    required this.version,
    this.isPaused = false,
    this.plugins = const {},
    this.downloadLocation = '',
    this.moveCompleted = false,
    this.moveCompletedPath = '',
    this.maxDownloadSpeed,
    this.maxUploadSpeed,
    this.listenPorts = const [],
    this.randomPort = false,
    this.dht = false,
    this.upnp = false,
    this.natPmp = false,
    this.peerExchange = false,
    this.localPeerDiscovery = false,
    this.encryptionIn,
    this.encryptionOut,
    this.maxConnectionsGlobal,
    this.maxConnectionsPerTorrent,
    this.maxUploadSlotsGlobal,
    this.stopSeedAtRatio = false,
    this.stopSeedRatio,
    this.removeSeedAtRatio = false,
    this.maxActiveDownloading,
    this.maxActiveSeeding,
    this.maxActiveLimit,
    this.dontCountSlowTorrents = false,
    this.queueNewToTop = false,
    this.addPaused = false,
    this.prioritizeFirstLastPieces = false,
    this.preAllocateStorage = false,
  });

  final String version;

  /// Whether the whole session is held (`core.pause_session`). Every torrent
  /// then reads `Paused`, which on its own would look like someone had stopped
  /// each of them.
  final bool isPaused;

  /// The enabled plugins, by name.
  final Set<String> plugins;

  /// Labels are not part of Deluge itself: they come with the Label plugin,
  /// which ships with the daemon and starts switched off.
  bool get hasLabels => plugins.contains('Label');

  /// Where a download is written.
  final String downloadLocation;

  /// Whether a finished download is moved to [moveCompletedPath].
  final bool moveCompleted;
  final String moveCompletedPath;

  /// KiB per second, fractions allowed; zero or less is no limit.
  final double? maxDownloadSpeed;
  final double? maxUploadSpeed;

  /// The first and the last port of the range Deluge listens on.
  final List<int> listenPorts;
  final bool randomPort;

  final bool dht;
  final bool upnp;
  final bool natPmp;
  final bool peerExchange;
  final bool localPeerDiscovery;

  final DelugeEncryption? encryptionIn;
  final DelugeEncryption? encryptionOut;

  /// `-1` is no limit, for these and the queue's three below.
  final int? maxConnectionsGlobal;
  final int? maxConnectionsPerTorrent;
  final int? maxUploadSlotsGlobal;

  final bool stopSeedAtRatio;
  final double? stopSeedRatio;
  final bool removeSeedAtRatio;

  final int? maxActiveDownloading;
  final int? maxActiveSeeding;
  final int? maxActiveLimit;
  final bool dontCountSlowTorrents;
  final bool queueNewToTop;

  final bool addPaused;
  final bool prioritizeFirstLastPieces;
  final bool preAllocateStorage;

  /// The settings [DelugeSession.fromAnswers] reads, asked for by name.
  ///
  /// Never `core.get_config`, which answers all of them: that includes the
  /// password of the user's proxy, and a secret this app has no use for is one
  /// it does not ask for.
  static const configKeys = [
    'download_location',
    'move_completed',
    'move_completed_path',
    'max_download_speed',
    'max_upload_speed',
    'listen_ports',
    'random_port',
    'dht',
    'upnp',
    'natpmp',
    'utpex',
    'lsd',
    'enc_in_policy',
    'enc_out_policy',
    'max_connections_global',
    'max_connections_per_torrent',
    'max_upload_slots_global',
    'stop_seed_at_ratio',
    'stop_seed_ratio',
    'remove_seed_at_ratio',
    'max_active_downloading',
    'max_active_seeding',
    'max_active_limit',
    'dont_count_slow_torrents',
    'queue_new_to_top',
    'add_paused',
    'prioritize_first_last_pieces',
    'pre_allocate_storage',
  ];

  factory DelugeSession.fromAnswers({
    required String version,
    required bool isPaused,
    required Iterable<String> plugins,
    required Map<String, dynamic> config,
  }) {
    final ports = config['listen_ports'];
    return DelugeSession(
      version: version,
      isPaused: isPaused,
      plugins: Set.unmodifiable(plugins),
      downloadLocation: config['download_location']?.toString() ?? '',
      moveCompleted: parseBool(config['move_completed']),
      moveCompletedPath: config['move_completed_path']?.toString() ?? '',
      maxDownloadSpeed: doubleOrNull(config['max_download_speed']),
      maxUploadSpeed: doubleOrNull(config['max_upload_speed']),
      listenPorts: [
        if (ports is List)
          for (final port in ports) ?intOrNull(port),
      ],
      randomPort: parseBool(config['random_port']),
      dht: parseBool(config['dht']),
      upnp: parseBool(config['upnp']),
      natPmp: parseBool(config['natpmp']),
      peerExchange: parseBool(config['utpex']),
      localPeerDiscovery: parseBool(config['lsd']),
      encryptionIn: DelugeEncryption.tryFromCode(
        intOrNull(config['enc_in_policy']),
      ),
      encryptionOut: DelugeEncryption.tryFromCode(
        intOrNull(config['enc_out_policy']),
      ),
      maxConnectionsGlobal: intOrNull(config['max_connections_global']),
      maxConnectionsPerTorrent: intOrNull(
        config['max_connections_per_torrent'],
      ),
      maxUploadSlotsGlobal: intOrNull(config['max_upload_slots_global']),
      stopSeedAtRatio: parseBool(config['stop_seed_at_ratio']),
      stopSeedRatio: doubleOrNull(config['stop_seed_ratio']),
      removeSeedAtRatio: parseBool(config['remove_seed_at_ratio']),
      maxActiveDownloading: intOrNull(config['max_active_downloading']),
      maxActiveSeeding: intOrNull(config['max_active_seeding']),
      maxActiveLimit: intOrNull(config['max_active_limit']),
      dontCountSlowTorrents: parseBool(config['dont_count_slow_torrents']),
      queueNewToTop: parseBool(config['queue_new_to_top']),
      addPaused: parseBool(config['add_paused']),
      prioritizeFirstLastPieces: parseBool(
        config['prioritize_first_last_pieces'],
      ),
      preAllocateStorage: parseBool(config['pre_allocate_storage']),
    );
  }
}

/// `core.get_session_status`: the daemon's own counters, without listing any
/// torrent.
class DelugeStats {
  const DelugeStats({
    required this.downloadSpeed,
    required this.uploadSpeed,
    required this.downloadedBytes,
    required this.uploadedBytes,
    this.peers = 0,
    this.dhtNodes = 0,
    this.hasIncomingConnections,
  });

  /// Bytes per second.
  final int downloadSpeed;
  final int uploadSpeed;

  /// Totals since the daemon started.
  final int downloadedBytes;
  final int uploadedBytes;

  final int peers;
  final int dhtNodes;

  /// Whether a peer has reached the daemon from outside since it started: the
  /// nearest thing Deluge has to an open-port test. Null when it did not say.
  final bool? hasIncomingConnections;

  String get downloadSpeedLabel => formatSpeed(downloadSpeed);

  String get uploadSpeedLabel => formatSpeed(uploadSpeed);

  static const keys = [
    'payload_download_rate',
    'payload_upload_rate',
    'total_payload_download',
    'total_payload_upload',
    'peer.num_peers_connected',
    'dht.dht_nodes',
    'net.has_incoming_connections',
  ];

  factory DelugeStats.fromJson(Map<String, dynamic> json) {
    final incoming = json['net.has_incoming_connections'];
    return DelugeStats(
      downloadSpeed: parseInt(json['payload_download_rate']),
      uploadSpeed: parseInt(json['payload_upload_rate']),
      downloadedBytes: parseInt(json['total_payload_download']),
      uploadedBytes: parseInt(json['total_payload_upload']),
      peers: parseInt(json['peer.num_peers_connected']),
      dhtNodes: parseInt(json['dht.dht_nodes']),
      hasIncomingConnections: incoming == null ? null : parseBool(incoming),
    );
  }
}
