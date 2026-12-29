import 'dart:convert';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter/foundation.dart'
    show SynchronousFuture, compute, visibleForTesting;

import 'package:cupola/core/network/connection_failure.dart';
import 'package:cupola/core/network/write_outcome.dart';
import 'package:cupola/core/network/redirect_guard.dart';
import 'package:cupola/core/utils/url_utils.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/settings/domain/service_key.dart';

/// Error thrown by [DelugeClient]. Carries the [reason] so a caller verifying
/// the connection can tell an unreachable host from a rejected password.
///
/// [message] is always either a static sentence written here or the last line
/// of an error Deluge itself returned ([DelugeClient.describeDaemonError]),
/// never an interpolated `DioException`, request or credential: `AppErrorState`
/// renders `toString()` verbatim.
class DelugeException
    implements
        Exception,
        HasFailureReason,
        HasFailureCause,
        HasFailureDetail,
        HasServiceRefusal {
  const DelugeException(
    this.message, {
    this.reason = ServiceFailureReason.unknown,
    this.rejectedByDaemon = false,
    this.isUnknownMethod = false,
    this.cause,
  });

  /// The failure this wraps, when it wraps one: what it knew (which gateway
  /// answered, for one) survives the wrapping.
  final Object? cause;

  @override
  Object? get failureCause => cause;

  final String message;

  @override
  final ServiceFailureReason reason;

  /// The daemon read the request and answered it with an error. The request
  /// arrived and was refused, which is a different fact from one that never
  /// arrived or whose answer never came back.
  final bool rejectedByDaemon;

  @override
  bool get refusedByService => rejectedByDaemon;

  /// The daemon's own words when it refused, which no reason can stand in for;
  /// otherwise what [cause] knew, such as where a redirect pointed.
  @override
  String get failureDetail =>
      rejectedByDaemon ? message : connectionFailureDetail(cause) ?? '';

  /// The daemon has no such method: a release older than it, or a plugin that
  /// is switched off.
  final bool isUnknownMethod;

  @override
  String toString() => 'DelugeException: $message';
}

/// The Web UI answered and accepted the password, and has no daemon behind it.
///
/// Its own type for its sentence: the vocabulary has no word for a service in
/// two halves of which one is up, and "server error" would send the user to
/// restart the half that works.
class DelugeDaemonNotConnected extends DelugeException {
  const DelugeDaemonNotConnected(super.message)
    : super(reason: ServiceFailureReason.serverError);

  /// Not a server error that may have carried the command out: there was no
  /// daemon to carry it.
  @override
  bool get refusedByService => true;

  @override
  String get failureDetail => message;
}

/// What an add came to: the new torrent's hash, or that it was there already.
typedef DelugeAddOutcome = ({String? hash, bool isDuplicate, bool labelFailed});

/// Client for Deluge's Web UI, over its JSON-RPC endpoint (`/json`).
///
/// Deluge is two programs. The **daemon** (`deluged`) holds the torrents and
/// speaks a binary protocol on port 58846; the **Web UI** (`deluge-web`, port
/// 8112) is a client of it that forwards calls as JSON. This client talks to
/// the second, the one every Deluge container publishes and the one the \*arr
/// apps use too. Four things follow.
///
/// **1. Every answer is HTTP 200.** A refusal, a missing session and a crash
/// inside the daemon are all an `error` object beside a null `result`. [_call]
/// is the single place that is read.
///
/// **2. The password is the whole credential.** The Web UI has no usernames.
/// `auth.login` answers `true` and sets a cookie good for an hour, or `false`
/// with no error at all. An expired session is error 1, which is signed in
/// again once and replayed: the call was refused before it ran, so replaying a
/// write is safe.
///
/// **3. Signing in is not being connected.** The Web UI can be up with no
/// daemon behind it: after a restart it waits for somebody to pick one in its
/// Connection Manager. Until then every `core.*` method is *unknown* to it
/// (error 2), as if Deluge were some other program. A daemon it *had* and lost
/// is worse: once `deluged` has restarted, the Web UI stays apart from it and
/// leaves every `core.*` call without an answer, for ever. So a call that has
/// not heard the daemon lately asks `web.connected` first ([_daemonTrust]), and
/// [_connectToDaemon] picks the daemon when there is only one to pick, which is
/// what the dialog's button does.
///
/// **4. A null list of torrents means all of them.** `core.pause_torrents` and
/// `core.resume_torrents` default their argument to the whole session. Every
/// write goes through [_hashes], which refuses an empty selection and always
/// sends the list.
///
/// Written against Deluge 2.x. The 1.3 line, last released in 2017, has other
/// methods for pausing and none for the session.
class DelugeClient {
  /// [certFingerprint], when non-empty, is a self-signed certificate the user
  /// explicitly trusted for this origin (trust-on-first-use, ADR-6). Ignored
  /// when [dio] is injected: a caller supplying its own transport owns its TLS
  /// behaviour too.
  DelugeClient({
    required String url,
    this.password,
    Dio? dio,
    CookieJar? cookieJar,
    String? certFingerprint,
    Map<String, String> accessHeaders = const {},

    /// Away from home with no address away: every request is refused, and
    /// nothing is dialled (`OnlyAtHomeRefusal`).
    ServiceKey? onlyAtHome,
  }) : baseUrl = resolveBaseUrl(url) {
    // Redirects are followed by hand: a 303 must not turn this POST into a
    // GET, and the session cookie, which is full control of the client, must
    // not follow a redirect to a parent domain.
    _dio = guardedDio(
      baseUrl: baseUrl,
      injected: dio,
      certFingerprint: certFingerprint,
      accessHeaders: accessHeaders,
      onlyAtHome: onlyAtHome,
    );
    // After the redirect guard, which has to see a 3xx first.
    _dio.interceptors.add(CookieManager(cookieJar ?? CookieJar()));
  }

  /// The address of the Web UI, normalized, without the `/json` some guides
  /// have people paste.
  static String resolveBaseUrl(String rawUrl) {
    final normalized = UrlUtils.normalizeBaseUrl(rawUrl);
    return normalized.endsWith('/json')
        ? normalized.substring(0, normalized.length - '/json'.length)
        : normalized;
  }

  final String baseUrl;
  final String? password;
  late final Dio _dio;

  /// The transport, for tests that assert the pinned adapter and redirect guard
  /// are actually installed.
  Dio get dio => _dio;

  /// The clock a torrent's ages are turned into dates by; a test replaces it.
  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  int get _now => clock().millisecondsSinceEpoch ~/ 1000;

  bool _signedIn = false;
  Future<void>? _signingIn;
  Future<void>? _connecting;

  /// Sticky once Deluge has refused the password.
  ///
  /// The provider holding this client polls. Deluge itself locks nobody out,
  /// but it logs each failure with the caller's address, which is what a
  /// fail2ban in front of it counts. Saving the connection builds a new client,
  /// which asks once more.
  bool _passwordRejected = false;

  int _id = 0;

  /// How long an answer from the daemon vouches for the next call. Shorter than
  /// the queue's poll, so each tick asks once whether the daemon is there
  /// rather than waiting out three timeouts to learn that it is not.
  static const _daemonTrust = Duration(seconds: 2);

  /// Runs since the daemon last answered; null while nothing vouches for it.
  Stopwatch? _sinceDaemon;

  bool get _daemonVouched {
    final since = _sinceDaemon;
    return since != null && since.elapsed < _daemonTrust;
  }

  // ── The one path to the server ────────────────────────────────────────────

  static const _notAuthenticated = 1;
  static const _unknownMethod = 2;

  static const _rejected = DelugeException(
    'Deluge rejected the password.',
    reason: ServiceFailureReason.unauthorized,
  );

  /// Performs one call and returns its `result`.
  ///
  /// Two failures are repaired here and the call sent again, each at most
  /// once: a session that ended, and a Web UI with no daemon. Neither reached
  /// the method it names, so nothing can be done twice.
  Future<Object?> _call(
    String method, [
    List<Object?> params = const [],
  ]) async {
    if (_passwordRejected) throw _rejected;
    if (!_signedIn) await _signIn();

    final forDaemon = !method.startsWith('web.');
    // Before the call and not after its timeout: a write that timed out may
    // have been carried out, and could not be sent again.
    if (forDaemon && !_daemonVouched) await _connectToDaemon();

    var signedInAgain = false;
    var connected = false;
    while (true) {
      final ({Object? result, ({int code, String message})? error}) answer;
      try {
        answer = await _post(method, params);
      } on DelugeException {
        _sinceDaemon = null;
        rethrow;
      }
      final error = answer.error;
      if (error == null) {
        if (forDaemon) _sinceDaemon = Stopwatch()..start();
        return answer.result;
      }

      if (error.code == _notAuthenticated) {
        if (signedInAgain) {
          throw const DelugeException(
            'Deluge accepted the password and then did not recognize the '
            'session. If it is behind a reverse proxy, make sure the proxy '
            'forwards cookies in both directions.',
            reason: ServiceFailureReason.unauthorized,
          );
        }
        signedInAgain = true;
        _signedIn = false;
        await _signIn();
        continue;
      }
      if (error.code == _unknownMethod) {
        if (!connected && forDaemon) {
          connected = true;
          await _connectToDaemon();
          continue;
        }
        throw DelugeException(
          'This Deluge does not know `$method`.',
          rejectedByDaemon: true,
          isUnknownMethod: true,
        );
      }
      throw DelugeException(
        describeDaemonError(error.message),
        rejectedByDaemon: true,
      );
    }
  }

  /// Signs in, sharing one attempt between every call that needs it: the
  /// queue's first tick is three reads at once.
  Future<void> _signIn() =>
      _signingIn ??= _doSignIn().whenComplete(() => _signingIn = null);

  Future<void> _doSignIn() async {
    final answer = await _post('auth.login', [password ?? '']);
    if (answer.error != null) {
      throw DelugeException(
        describeDaemonError(answer.error!.message),
        reason: ServiceFailureReason.serverError,
      );
    }
    if (answer.result != true) {
      _passwordRejected = true;
      throw _rejected;
    }
    _signedIn = true;
  }

  /// Connects the Web UI to its daemon, when it is not and there is one
  /// obvious daemon to connect it to.
  ///
  /// The connection belongs to the Web UI and not to this session: it is the
  /// state its own page would be left in. So with several daemons to choose
  /// from and more than one of them running, the choice stays the user's.
  Future<void> _connectToDaemon() =>
      _connecting ??= _doConnect().whenComplete(() => _connecting = null);

  Future<void> _doConnect() async {
    if (await _call('web.connected') == true) {
      _sinceDaemon = Stopwatch()..start();
      return;
    }

    final answer = await _call('web.get_hosts');
    final hosts = [
      if (answer is List)
        for (final host in answer)
          if (host is List && host.isNotEmpty) host.first.toString(),
    ];
    if (hosts.isEmpty) {
      throw const DelugeDaemonNotConnected(
        "Deluge's Web UI answered, and it knows no daemon. Add one in its "
        'Connection Manager.',
      );
    }

    var chosen = hosts;
    if (hosts.length > 1) {
      final online = <String>[];
      for (final host in hosts) {
        // `[id, status, version]`, the status `Online`, `Offline` or
        // `Connected`.
        final status = await _call('web.get_host_status', [host]);
        if (status is List && status.length > 1 && status[1] != 'Offline') {
          online.add(host);
        }
      }
      chosen = online;
    }
    if (chosen.length > 1) {
      throw const DelugeDaemonNotConnected(
        "Deluge's Web UI answered, and no daemon is chosen in it. Choose "
        'one in its Connection Manager.',
      );
    }
    if (chosen.isEmpty || !await _connectTo(chosen.single)) {
      throw const DelugeDaemonNotConnected(
        "Deluge's Web UI answered, and its daemon did not. Check that deluged "
        'is running.',
      );
    }
  }

  /// Whether the Web UI has [host] for its daemon after being told to connect.
  ///
  /// Asked and not read from the answer: with the daemon stopped, `web.connect`
  /// answers null and no error.
  Future<bool> _connectTo(String host) async {
    try {
      await _call('web.connect', [host]);
    } on DelugeException catch (e) {
      if (e.rejectedByDaemon) return false;
      rethrow;
    }
    if (await _call('web.connected') != true) return false;
    _sinceDaemon = Stopwatch()..start();
    return true;
  }

  Future<({Object? result, ({int code, String message})? error})> _post(
    String method,
    List<Object?> params,
  ) async {
    final Response<dynamic> response;
    try {
      response = await _dio.post<dynamic>(
        '/json',
        data: {'method': method, 'params': params, 'id': ++_id},
        options: Options(contentType: Headers.jsonContentType),
      );
    } on DioException catch (e) {
      throw _describe(e);
    }
    final data = response.data;
    if (data is! Map ||
        !data.containsKey('result') ||
        !data.containsKey('error')) {
      throw _notHere;
    }
    final error = data['error'];
    return (
      result: data['result'],
      error: error == null
          ? null
          : (
              code: error is Map && error['code'] is int
                  ? error['code'] as int
                  : 0,
              message: error is Map
                  ? error['message']?.toString() ?? ''
                  : error.toString(),
            ),
    );
  }

  static const _notHere = DelugeException(
    "Deluge's Web UI did not answer at this address. Check the URL, port and "
    "base path: it is the Web UI's port (8112), not the daemon's (58846).",
    reason: ServiceFailureReason.notFound,
  );

  /// Maps a transport failure onto a sentence naming the thing the user can
  /// change.
  DelugeException _describe(DioException e) {
    // Something in front of Deluge answered: none of its own sentences applies.
    if (e.error is AccessGatewayAnswer) {
      return DelugeException(
        e.message ?? 'Deluge request failed',
        reason: ServiceFailureReason.accessGateway,
        cause: e,
      );
    }
    // 404 and 405 are another web server's: this one has a POST at `/json`.
    // A body that would not decode is a page served as JSON.
    final status = e.response?.statusCode;
    if (status == 404 || status == 405 || e.error is FormatException) {
      return _notHere;
    }
    // `e.message` is one of Dio's own static sentences and never carries the
    // body, which is where the password travels.
    return DelugeException(
      e.message ?? 'Deluge request failed',
      reason: classifyConnectionFailure(e),
      cause: e,
    );
  }

  /// The sentence inside an error the daemon returned.
  ///
  /// The Web UI forwards a Twisted failure as it prints it: a wrapper, the
  /// Python class, the message, and for most errors the whole traceback with
  /// the paths of the user's server. What a person can read is between the
  /// class and the end of that line.
  static String describeDaemonError(String raw) {
    final found = RegExp(r"<class '([^']+)'>: (.*)").firstMatch(raw);
    var message = (found?.group(2) ?? raw.split('\n').first).trim();
    // A `KeyError` prints the key alone, and the key is the torrent's hash.
    if (RegExp(r"^'?[0-9a-fA-F]{40}'?$").hasMatch(message) ||
        message == 'Unknown Torrent' ||
        message.endsWith('not in session.')) {
      return 'Deluge no longer has this torrent.';
    }
    if (message.endsWith(']') && !message.contains('[')) {
      message = message.substring(0, message.length - 1).trim();
    }
    return message.isEmpty ? 'Deluge refused the request.' : message;
  }

  // ── Reads ─────────────────────────────────────────────────────────────────

  /// The daemon's version string. Doubles as the connection's probe: it needs
  /// the password accepted **and** a daemon behind the Web UI.
  Future<String> version() async {
    try {
      return (await _call('daemon.get_version'))?.toString() ?? '';
    } on DelugeException catch (e) {
      if (!e.isUnknownMethod) rethrow;
      // The method the first 2.0 releases answer instead.
      return (await _call('daemon.info'))?.toString() ?? '';
    }
  }

  /// Verifies the configured URL and password.
  Future<bool> testConnection() async {
    await version();
    return true;
  }

  /// The daemon's settings, its version, its plugins and whether the session
  /// is held.
  Future<DelugeSession> session() async {
    final answers = await Future.wait([
      version(),
      _call('core.is_session_paused'),
      _call('core.get_enabled_plugins'),
      _call('core.get_config_values', [DelugeSession.configKeys]),
    ]);
    return DelugeSession.fromAnswers(
      version: answers[0]! as String,
      isPaused: answers[1] == true,
      plugins: _strings(answers[2]),
      config: _map(answers[3]),
    );
  }

  /// Aggregate counters, without listing anything.
  Future<DelugeStats> stats() async => DelugeStats.fromJson(
    _map(await _call('core.get_session_status', [DelugeStats.keys])),
  );

  static const _listKeys = [
    'hash',
    'name',
    'state',
    'progress',
    'total_size',
    'total_wanted',
    'total_remaining',
    'download_payload_rate',
    'upload_payload_rate',
    'eta',
    'ratio',
    'total_uploaded',
    'all_time_download',
    'download_location',
    'message',
    'tracker_host',
    'tracker_status',
    'time_added',
    'completed_time',
    'time_since_download',
    'active_time',
    'num_seeds',
    'num_peers',
    'total_seeds',
    'total_peers',
    'queue',
    'is_finished',
    'max_download_speed',
    'max_upload_speed',
    // The Label plugin's. A daemon without it leaves the key out of its
    // answer, which reads as no label.
    'label',
  ];

  /// What each torrent was doing at the last read, and when this client saw it
  /// start downloading again: see [DelugeTorrent.startDate].
  Map<String, String> _states = const {};
  final _resumedOn = <String, int>{};

  /// The torrent list, whole every time.
  ///
  /// `core.get_torrents_status` takes a `diff` flag that would answer only what
  /// changed, and it is not usable from here: the daemon keeps the last answer
  /// per connection, and the Web UI has one connection for every browser and
  /// app signed in to it. Two readers would each get half of the changes.
  Future<List<DelugeTorrent>> torrents() async {
    final answer = _map(
      await _call('core.get_torrents_status', [
        const <String, Object?>{},
        _listKeys,
      ]),
    );
    final now = _now;
    final states = <String, String>{};
    final raw = <Map<String, dynamic>>[];
    for (final MapEntry(key: hash, :value) in answer.entries) {
      if (value is! Map) continue;
      final state = value['state']?.toString() ?? '';
      final before = _states[hash];
      if (before != null && before != state && state == 'Downloading') {
        _resumedOn[hash] = now;
      }
      states[hash] = state;
      raw.add({
        ...value.cast<String, dynamic>(),
        'hash': hash,
        kDelugeResumedOn: ?_resumedOn[hash],
      });
    }
    _states = states;
    _resumedOn.removeWhere((hash, _) => !states.containsKey(hash));

    final read = (raw: raw, at: now);
    // A seedbox's two thousand torrents, every three seconds while the queue
    // is on screen, are read off the UI isolate; a handful is not worth the
    // hop.
    return raw.length > _isolateParseThreshold
        ? compute(_parseTorrents, read)
        : SynchronousFuture(_parseTorrents(read));
  }

  /// One torrent's files, asked only when its page's Files tab is read.
  Future<List<DelugeTorrentFile>> torrentFiles(String hash) async =>
      DelugeTorrentFile.listFromJson(
        await _torrent(hash, const [
          'files',
          'file_progress',
          'file_priorities',
        ]),
      );

  /// One torrent's trackers, asked only when its page's Trackers tab is read.
  Future<DelugeTrackers> torrentTrackers(String hash) async =>
      DelugeTrackers.fromJson(
        await _torrent(hash, const [
          'trackers',
          'tracker_host',
          'tracker_status',
          'next_announce',
          'total_seeds',
          'total_peers',
        ]),
      );

  /// Empty when the daemon no longer holds the torrent.
  Future<Map<String, dynamic>> _torrent(String hash, List<String> keys) async =>
      _map(
        await _call('core.get_torrent_status', [
          _hashes([hash]).single,
          keys,
        ]),
      );

  /// Free space at [path] on the **daemon's** filesystem, or null when it could
  /// not measure it: Deluge answers `-1` for a folder that is not there. Zero
  /// is kept, since a full disk is a measurement.
  Future<int?> freeSpace(String path) async {
    final bytes = await _call('core.get_free_space', [path]);
    return bytes is num && bytes >= 0 ? bytes.toInt() : null;
  }

  /// Every label the Label plugin knows, used or not, or null when the plugin
  /// is off.
  Future<List<String>?> labels() async {
    // Asked first, rather than calling the plugin and reading "unknown method":
    // the Web UI gives the same answer when it has no daemon.
    final plugins = _strings(await _call('core.get_enabled_plugins'));
    if (!plugins.contains('Label')) return null;
    return _strings(await _call('label.get_labels'));
  }

  // ── Writes ────────────────────────────────────────────────────────────────

  /// The torrents a write is for, refusing an empty selection.
  ///
  /// `core.pause_torrents(None)` is every torrent in the session. This list is
  /// always sent, so that cannot happen by omission; the throw turns a
  /// selection bug in the UI into a visible error instead of a silent no-op.
  static List<String> _hashes(List<String> hashes) {
    if (hashes.isEmpty) {
      throw const DelugeException('No torrents selected.');
    }
    return [for (final hash in hashes) hash.toLowerCase()];
  }

  Future<void> resume(List<String> hashes) =>
      _call('core.resume_torrents', [_hashes(hashes)]);

  Future<void> pause(List<String> hashes) =>
      _call('core.pause_torrents', [_hashes(hashes)]);

  /// Holds or releases the whole session, leaving each torrent's own state as
  /// it was: what somebody stopped by hand stays stopped after the release.
  Future<void> setSessionPaused(bool paused) =>
      _call(paused ? 'core.pause_session' : 'core.resume_session');

  /// Re-checks local data. Returns as soon as the daemon accepts the request:
  /// the check itself runs for minutes to hours.
  Future<void> recheck(List<String> hashes) =>
      _call('core.force_recheck', [_hashes(hashes)]);

  Future<void> reannounce(List<String> hashes) =>
      _call('core.force_reannounce', [_hashes(hashes)]);

  Future<void> queueMove(List<String> hashes, DelugeQueueMove move) =>
      _call(move.method, [_hashes(hashes)]);

  /// Removes torrents, optionally deleting their downloaded files.
  ///
  /// [deleteData] is irreversible: Deluge unlinks the files, nothing goes to a
  /// trash. The UI must confirm it explicitly and separately from removal.
  ///
  /// The trap here is a success: the call answers with a **list of what it
  /// could not remove**, `[hash, reason]` each, and no error.
  Future<void> removeTorrents(
    List<String> hashes, {
    bool deleteData = false,
  }) async {
    final wanted = _hashes(hashes);
    final answer = await _call('core.remove_torrents', [wanted, deleteData]);
    if (answer is! List || answer.isEmpty) return;
    final first = answer.first;
    final reason = describeDaemonError(
      first is List && first.length > 1 ? first[1].toString() : '',
    );
    throw DelugeException(
      wanted.length == 1
          ? reason
          : 'Deluge kept ${answer.length} of ${wanted.length} torrents. '
                '$reason',
      rejectedByDaemon: true,
    );
  }

  /// Adds a torrent from a magnet link or a `.torrent` URL, which the daemon
  /// fetches itself.
  Future<DelugeAddOutcome> addTorrent(
    String link, {
    String? downloadLocation,
    String? label,
  }) {
    final source = link.trim();
    return _add(
      source.toLowerCase().startsWith('magnet:')
          ? 'core.add_torrent_magnet'
          : 'core.add_torrent_url',
      [source],
      downloadLocation: downloadLocation,
      label: label,
    );
  }

  /// Adds a torrent from a `.torrent` file's bytes: for a file on this device,
  /// which the daemon cannot fetch.
  Future<DelugeAddOutcome> addTorrentFile(
    Uint8List bytes, {
    String? downloadLocation,
    String? label,
  }) => _add(
    'core.add_torrent_file',
    // The name is what Deluge calls the torrent if the file does not say, and
    // what it files its copy under.
    ['cupola.torrent', base64Encode(bytes)],
    downloadLocation: downloadLocation,
    label: label,
  );

  Future<DelugeAddOutcome> _add(
    String method,
    List<Object?> source, {
    String? downloadLocation,
    String? label,
  }) async {
    final location = downloadLocation?.trim() ?? '';
    final Object? result;
    try {
      result = await _call(method, [
        ...source,
        {if (location.isNotEmpty) 'download_location': location},
      ]);
    } on DelugeException catch (e) {
      // Already there is an error to Deluge and not a refusal to the user:
      // `Torrent already in session (<hash>).`, or `already being added`.
      final there = e.rejectedByDaemon
          ? RegExp(
              r'^Torrent already .*\(([0-9a-fA-F]{40})\)',
            ).firstMatch(e.message)
          : null;
      if (there == null) rethrow;
      return (
        hash: there.group(1)!.toLowerCase(),
        isDuplicate: true,
        labelFailed: false,
      );
    }

    final hash = result?.toString();
    // An add has no label of its own. The torrent is in by now, so a label
    // that does not stick is reported beside the success, not over it.
    var labelFailed = false;
    final wanted = normalizeLabel(label ?? '');
    if (wanted.isNotEmpty) {
      try {
        if (hash == null) throw const DelugeException('No hash to label.');
        await setLabel([hash], wanted);
      } catch (_) {
        labelFailed = true;
      }
    }
    return (hash: hash, isDuplicate: false, labelFailed: labelFailed);
  }

  /// Per-torrent speed limits, in **KiB** per second.
  ///
  /// The unit asymmetry is Deluge's: every *rate* it reports is bytes per
  /// second, every *limit* it takes is KiB. Null leaves a limit untouched;
  /// zero or less lifts it, which Deluge writes `-1`.
  Future<void> setSpeedLimits(
    List<String> hashes, {
    int? downloadKibPerSec,
    int? uploadKibPerSec,
  }) => _call('core.set_torrent_options', [
    _hashes(hashes),
    {
      if (downloadKibPerSec != null)
        'max_download_speed': downloadKibPerSec > 0 ? downloadKibPerSec : -1,
      if (uploadKibPerSec != null)
        'max_upload_speed': uploadKibPerSec > 0 ? uploadKibPerSec : -1,
    },
  ]);

  /// Sets the priority of one file of a torrent, by its index.
  ///
  /// Deluge takes the priorities of **every** file in one list, so the current
  /// ones are read right before: a list built from what the page showed would
  /// undo a choice made elsewhere since.
  Future<void> setFilePriority(
    String hash,
    int fileIndex,
    DelugeFilePriority priority,
  ) async {
    final current = (await _torrent(hash, const [
      'file_priorities',
    ]))['file_priorities'];
    if (current is! List || fileIndex < 0 || fileIndex >= current.length) {
      throw const DelugeException(
        'Deluge no longer lists this file.',
        rejectedByDaemon: true,
      );
    }
    await _call('core.set_torrent_options', [
      _hashes([hash]),
      {
        'file_priorities': [
          for (final (index, value) in current.indexed)
            index == fileIndex ? priority.code : value,
        ],
      },
    ]);
  }

  /// A label as the plugin stores it: lower case, trimmed.
  static String normalizeLabel(String label) => label.trim().toLowerCase();

  /// Whether the plugin would take [label]: letters, digits, `_` and `-`.
  static bool isValidLabel(String label) =>
      RegExp(r'^[a-z0-9_-]+$').hasMatch(normalizeLabel(label));

  /// Files torrents under [label], or under none when it is empty. A label that
  /// does not exist yet is made first: the plugin refuses one it does not know.
  Future<void> setLabel(List<String> hashes, String label) async {
    final wanted = normalizeLabel(label);
    final targets = _hashes(hashes);
    if (wanted.isNotEmpty) {
      final known = await labels();
      if (known == null) {
        throw const DelugeException(
          "Deluge's Label plugin is off.",
          rejectedByDaemon: true,
        );
      }
      if (!known.contains(wanted)) await _call('label.add', [wanted]);
    }
    for (final hash in targets) {
      await _call('label.set_torrent', [hash, wanted]);
    }
  }

  /// Writes the subset of the daemon's settings exposed by the Session tab.
  /// Null means leave the setting untouched; `-1` is no limit.
  Future<void> setPreferences({
    double? maxDownloadSpeed,
    double? maxUploadSpeed,
    (int, int)? listenPorts,
    bool? randomPort,
    bool? dht,
    bool? upnp,
    bool? natPmp,
    bool? peerExchange,
    bool? localPeerDiscovery,
    DelugeEncryption? encryption,
    int? maxConnectionsGlobal,
    int? maxConnectionsPerTorrent,
    int? maxUploadSlotsGlobal,
    bool? stopSeedAtRatio,
    double? stopSeedRatio,
    bool? removeSeedAtRatio,
    int? maxActiveDownloading,
    int? maxActiveSeeding,
    int? maxActiveLimit,
    bool? dontCountSlowTorrents,
    bool? queueNewToTop,
    bool? addPaused,
    bool? prioritizeFirstLastPieces,
    bool? preAllocateStorage,
  }) async {
    final values = <String, Object?>{
      'max_download_speed': ?maxDownloadSpeed,
      'max_upload_speed': ?maxUploadSpeed,
      if (listenPorts case (final first, final last))
        'listen_ports': [first, last],
      'random_port': ?randomPort,
      'dht': ?dht,
      'upnp': ?upnp,
      'natpmp': ?natPmp,
      'utpex': ?peerExchange,
      'lsd': ?localPeerDiscovery,
      // One choice on the page, two settings on the daemon.
      'enc_in_policy': ?encryption?.code,
      'enc_out_policy': ?encryption?.code,
      'max_connections_global': ?maxConnectionsGlobal,
      'max_connections_per_torrent': ?maxConnectionsPerTorrent,
      'max_upload_slots_global': ?maxUploadSlotsGlobal,
      'stop_seed_at_ratio': ?stopSeedAtRatio,
      'stop_seed_ratio': ?stopSeedRatio,
      'remove_seed_at_ratio': ?removeSeedAtRatio,
      'max_active_downloading': ?maxActiveDownloading,
      'max_active_seeding': ?maxActiveSeeding,
      'max_active_limit': ?maxActiveLimit,
      'dont_count_slow_torrents': ?dontCountSlowTorrents,
      'queue_new_to_top': ?queueNewToTop,
      'add_paused': ?addPaused,
      'prioritize_first_last_pieces': ?prioritizeFirstLastPieces,
      'pre_allocate_storage': ?preAllocateStorage,
    };
    if (values.isEmpty) return;
    await _call('core.set_config', [values]);
  }

  void close({bool force = false}) => _dio.close(force: force);

  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? value.cast<String, dynamic>() : const {};

  static List<String> _strings(Object? value) => [
    if (value is List)
      for (final entry in value) entry.toString(),
  ];
}

/// How many torrents make reading them worth an isolate: the threshold the
/// other torrent clients use.
const int _isolateParseThreshold = 200;

List<DelugeTorrent> _parseTorrents(
  ({List<Map<String, dynamic>> raw, int at}) read,
) => [
  for (final torrent in read.raw)
    DelugeTorrent.fromJson(torrent, readAt: read.at),
];
