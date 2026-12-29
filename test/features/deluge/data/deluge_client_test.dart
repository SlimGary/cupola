import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cupola/core/network/connection_failure.dart';
import 'package:cupola/core/network/redirect_guard.dart';
import 'package:cupola/core/network/write_outcome.dart';
import 'package:cupola/features/deluge/data/deluge_client.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';

import '../../../test_helpers/fake_deluge.dart';
import '../../../test_helpers/scripted_http_adapter.dart';

const _hash = '08ada5a7a6183aae1e09d831df6748d566095a10';
const _other = 'dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c';

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(File('test/fixtures/deluge/$name.json').readAsStringSync())
        as Map<String, dynamic>;

/// What Deluge 2.2.0 itself answered, as a refusal.
DelugeRefusal _recorded(String name) {
  final error = _fixture(name)['error'] as Map;
  return DelugeRefusal(error['code'] as int, error['message'] as String);
}

Matcher _failsWith({String? message, ServiceFailureReason? reason}) => throwsA(
  isA<DelugeException>()
      .having((e) => e.message, 'message', message ?? anything)
      .having((e) => e.reason, 'reason', reason ?? anything),
);

void main() {
  group('the address', () {
    for (final (typed, base) in [
      ('http://nas.local:8112', 'http://nas.local:8112'),
      ('http://nas.local:8112/', 'http://nas.local:8112'),
      ('http://nas.local:8112/json', 'http://nas.local:8112'),
      ('https://nas.local/deluge/', 'https://nas.local/deluge'),
      ('https://nas.local/deluge/json', 'https://nas.local/deluge'),
    ]) {
      test('$typed posts to exactly $base/json', () async {
        final client = DelugeClient(url: typed, password: 'x');
        addTearDown(client.close);
        final adapter = ScriptedHttpAdapter([
          const ScriptedReply(body: {'result': true, 'error': null, 'id': 1}),
        ]);
        client.dio.httpClientAdapter = adapter;
        await client.testConnection();
        expect(client.baseUrl, base);
        expect(adapter.lastRequest.uri.toString(), '$base/json');
      });
    }

    Future<void> answered(ScriptedReply reply) async {
      final client = DelugeClient(url: 'http://nas.local:8112', password: 'x');
      addTearDown(client.close);
      client.dio.httpClientAdapter = ScriptedHttpAdapter([reply]);
      await client.testConnection();
    }

    test('another web server there is a wrong address, not a wrong '
        'password', () async {
      await expectLater(
        answered(const ScriptedReply(statusCode: 404, body: 'Not here')),
        _failsWith(reason: ServiceFailureReason.notFound),
      );
      await expectLater(
        answered(const ScriptedReply(body: {'version': '4.6'})),
        _failsWith(reason: ServiceFailureReason.notFound),
      );
    });
  });

  group('signing in', () {
    test('happens once, and the session travels as a cookie', () async {
      final server = FakeDeluge()..on('daemon.get_version', (_) => '2.2.0');
      final client = server.client();
      expect(await client.version(), '2.2.0');
      expect(await client.version(), '2.2.0');
      expect(server.methods, [
        'auth.login',
        'daemon.get_version',
        'daemon.get_version',
      ]);
      expect(server.calls.last.cookie, contains('_session_id=s1'));
    });

    test('is shared by calls made together', () async {
      final server = FakeDeluge()
        ..on('core.is_session_paused', (_) => false)
        ..on('daemon.get_version', (_) => '2.2.0')
        ..on('core.get_enabled_plugins', (_) => ['Label'])
        ..on('core.get_config_values', (_) => <String, Object?>{});
      await server.client().session();
      expect(server.of('auth.login'), hasLength(1));
    });

    test('a refused password is never sent twice', () async {
      final server = FakeDeluge();
      final client = server.client(withPassword: 'nope');
      for (var i = 0; i < 3; i++) {
        await expectLater(
          client.version(),
          _failsWith(reason: ServiceFailureReason.unauthorized),
        );
      }
      expect(server.of('auth.login'), hasLength(1));
    });

    test('the password never reaches the message', () async {
      final server = FakeDeluge();
      try {
        await server.client(withPassword: 'hunter2').version();
        fail('signed in');
      } on DelugeException catch (e) {
        expect('$e', isNot(contains('hunter2')));
      }
    });

    test('an expired session signs in again and replays the call '
        'once', () async {
      final server = FakeDeluge()..on('core.pause_torrents', (_) => null);
      final client = server.client();
      await client.pause([_hash]);
      server.expireSession();
      await client.pause([_hash]);
      expect(server.methods, [
        'auth.login',
        'core.pause_torrents',
        'core.pause_torrents',
        'auth.login',
        'core.pause_torrents',
      ]);
    });

    test('a proxy that drops the cookie is named, not looped on', () async {
      final adapter = ScriptedHttpAdapter([
        const ScriptedReply(body: {'result': true, 'error': null}),
        const ScriptedReply(
          body: {
            'result': null,
            'error': {'message': 'Not authenticated', 'code': 1},
          },
        ),
        const ScriptedReply(body: {'result': true, 'error': null}),
        const ScriptedReply(
          body: {
            'result': null,
            'error': {'message': 'Not authenticated', 'code': 1},
          },
        ),
      ]);
      final client = DelugeClient(url: 'http://nas.local:8112', password: 'x');
      addTearDown(client.close);
      client.dio.httpClientAdapter = adapter;
      await expectLater(
        client.version(),
        throwsA(
          isA<DelugeException>().having(
            (e) => e.message,
            'message',
            contains('cookies'),
          ),
        ),
      );
      expect(adapter.callCount, 4);
    });
  });

  group('the daemon behind the Web UI', () {
    test('is connected when there is only one to pick', () async {
      final server = FakeDeluge(daemonConnected: false)
        ..on('daemon.get_version', (_) => '2.2.0');
      expect(await server.client().version(), '2.2.0');
      expect(server.of('web.connect').single.params, ['h1']);
    });

    test('is the running one of several', () async {
      final server = FakeDeluge(daemonConnected: false)
        ..hosts = [
          ['h1', '127.0.0.1', 58846, 'localclient'],
          ['h2', 'seedbox.example.net', 58846, 'me'],
        ]
        ..hostStatus = {'h2': 'Online'}
        ..on('daemon.get_version', (_) => '2.2.0');
      await server.client().version();
      expect(server.of('web.connect').single.params, ['h2']);
    });

    test('stays the user\'s choice when several run', () async {
      final server = FakeDeluge(daemonConnected: false)
        ..hosts = [
          ['h1', '127.0.0.1', 58846, 'localclient'],
          ['h2', 'seedbox.example.net', 58846, 'me'],
        ]
        ..hostStatus = {'h1': 'Online', 'h2': 'Online'};
      await expectLater(
        server.client().version(),
        throwsA(
          isA<DelugeDaemonNotConnected>()
              .having((e) => e.failureDetail, 'detail', contains('Choose one'))
              .having(
                (e) => e.reason,
                'reason',
                ServiceFailureReason.serverError,
              ),
        ),
      );
      expect(server.of('web.connect'), isEmpty);
    });

    test('that does not start, or that nobody added, is said', () async {
      final down = FakeDeluge(
        daemonConnected: false,
      )..on('web.connect', (_) => const DelugeRefusal(3, 'Connection refused'));
      await expectLater(
        down.client().version(),
        throwsA(
          isA<DelugeDaemonNotConnected>().having(
            (e) => e.message,
            'message',
            contains('deluged'),
          ),
        ),
      );
      final none = FakeDeluge(daemonConnected: false)..hosts = [];
      await expectLater(
        none.client().version(),
        throwsA(isA<DelugeDaemonNotConnected>()),
      );
    });

    test('is connected again after it restarted, by the next call and not '
        'the one it was lost under', () async {
      var paused = 0;
      final server = FakeDeluge()
        ..on('daemon.get_version', (_) => '2.2.0')
        ..on('core.pause_torrents', (_) {
          paused++;
          return null;
        });
      final client = server.client();
      await client.version();
      server.stopDaemon();
      // Within the trust of the answer before it: the write goes out, gets no
      // answer, and is not sent a second time.
      await expectLater(
        client.pause([_hash]),
        _failsWith(reason: ServiceFailureReason.timeout),
      );
      expect(server.of('core.pause_torrents'), hasLength(1));

      // Stopped still: `web.connect` answers null and no error.
      await expectLater(
        client.version(),
        throwsA(isA<DelugeDaemonNotConnected>()),
      );
      server.daemonRunning = true;
      expect(await client.version(), '2.2.0');
      expect(paused, 0);
    });

    test('a method a connected daemon does not have is only that', () async {
      final server = FakeDeluge();
      await expectLater(
        server.client().pause([_hash]),
        throwsA(
          isA<DelugeException>()
              .having((e) => e.isUnknownMethod, 'isUnknownMethod', isTrue)
              .having((e) => e.rejectedByDaemon, 'rejectedByDaemon', isTrue),
        ),
      );
      expect(server.of('core.pause_torrents'), hasLength(2));
      expect(server.of('web.connect'), isEmpty);
    });
  });

  group('what the daemon says', () {
    String said(String fixture) => DelugeClient.describeDaemonError(
      (_fixture(fixture)['error'] as Map)['message'] as String,
    );

    test('is its sentence, without the traceback or the server\'s '
        'paths', () {
      expect(
        said('add_badurl'),
        'Connection was refused by other side: 111: Connection refused.',
      );
      expect(said('add_dup'), 'Torrent already in session ($_hash).');
    });

    test('a hash alone is a torrent that is gone', () {
      expect(said('pause_unknown'), 'Deluge no longer has this torrent.');
    });

    test('nothing at all still reads as a sentence', () {
      expect(
        DelugeClient.describeDaemonError(''),
        'Deluge refused the request.',
      );
    });
  });

  group('reads', () {
    test('the list as Deluge 2.2.0 answers it', () async {
      final server = FakeDeluge()
        ..on('core.get_torrents_status', (_) => _fixture('torrents')['result']);
      final torrents = await server.client().torrents();
      expect(torrents, hasLength(5));
      final bunny = torrents.firstWhere((t) => t.hash == _other);
      expect(bunny.name, 'Big Buck Bunny');
      expect(bunny.status, DelugeStatus.downloading);
      expect(bunny.downloadRate, 2270337);
      final [filter, keys] = server
          .of('core.get_torrents_status')
          .single
          .params;
      expect(filter, isEmpty);
      expect(
        keys,
        containsAll(['time_since_download', 'active_time', 'label']),
      );
    });

    test('a seedbox\'s worth reads the same off the UI isolate', () async {
      final server = FakeDeluge()
        ..on(
          'core.get_torrents_status',
          (_) => {
            for (var i = 0; i < 250; i++) 'h$i': {'name': 'Torrent $i'},
          },
        );
      final torrents = await server.client().torrents();
      expect(torrents, hasLength(250));
      expect(torrents.last.name, 'Torrent 249');
    });

    test('a torrent stopped for a week and started again is not stuck '
        'at once', () async {
      var now = DateTime.utc(2026, 12, 1, 12);
      var state = 'Paused';
      final server = FakeDeluge()
        ..on(
          'core.get_torrents_status',
          (_) => {
            _hash: {
              'name': 'x',
              'state': state,
              'total_wanted': 100,
              'total_remaining': 60,
              'download_payload_rate': 0,
              'time_added': 1700000000,
              'time_since_download': 7 * 86400,
              'active_time': 86400,
            },
          },
        );
      final client = server.client()..clock = () => now;
      await client.torrents();
      state = 'Downloading';
      now = now.add(const Duration(seconds: 3));
      expect((await client.torrents()).single.isStalled, isFalse);
      now = now.add(const Duration(minutes: 29));
      expect((await client.torrents()).single.isStalled, isFalse);
      now = now.add(const Duration(minutes: 1));
      expect((await client.torrents()).single.isStalled, isTrue);
    });

    test('the session asks for the settings it reads, and never for all of '
        'them', () async {
      final server = FakeDeluge()
        ..on('daemon.get_version', (_) => '2.2.0')
        ..on('core.is_session_paused', (_) => true)
        ..on('core.get_enabled_plugins', (_) => ['Label'])
        ..on('core.get_config_values', (_) => _fixture('config')['result']);
      final session = await server.client().session();
      expect(session.version, '2.2.0');
      expect(session.isPaused, isTrue);
      expect(session.hasLabels, isTrue);
      expect(session.downloadLocation, '/downloads');
      expect(session.listenPorts, [6881, 6891]);
      expect(server.methods, isNot(contains('core.get_config')));
      expect(
        server.of('core.get_config_values').single.params.single,
        DelugeSession.configKeys,
      );
    });

    test('labels are null with the plugin off, which is not an empty '
        'list', () async {
      var plugins = <String>[];
      final server = FakeDeluge()
        ..on('core.get_enabled_plugins', (_) => plugins)
        ..on('label.get_labels', (_) => ['linux', 'sonarr']);
      final client = server.client();
      expect(await client.labels(), isNull);
      expect(server.of('label.get_labels'), isEmpty);
      plugins = ['Label'];
      expect(await client.labels(), ['linux', 'sonarr']);
    });

    test('free space: a full disk is a figure, a missing folder is '
        'none', () async {
      Object? answer = 0;
      final server = FakeDeluge()..on('core.get_free_space', (_) => answer);
      final client = server.client();
      expect(await client.freeSpace('/downloads'), 0);
      answer = -1;
      expect(await client.freeSpace('/nope'), isNull);
    });

    test('the first 2.0 releases answer another version method', () async {
      final server = FakeDeluge()..on('daemon.info', (_) => '2.0.3');
      expect(await server.client().version(), '2.0.3');
    });
  });

  group('writes', () {
    test('an empty selection is refused before it can mean every '
        'torrent', () async {
      final server = FakeDeluge();
      final client = server.client();
      for (final write in [
        () => client.pause([]),
        () => client.resume([]),
        () => client.recheck([]),
        () => client.reannounce([]),
        () => client.removeTorrents([]),
        () => client.setSpeedLimits([], downloadKibPerSec: 1),
        () => client.setLabel([], ''),
      ]) {
        await expectLater(
          Future.sync(write),
          _failsWith(message: 'No torrents selected.'),
        );
      }
      expect(server.calls, isEmpty);
    });

    test('each names its torrents in one list', () async {
      final server = FakeDeluge();
      for (final method in [
        'core.pause_torrents',
        'core.resume_torrents',
        'core.force_recheck',
        'core.force_reannounce',
        for (final move in DelugeQueueMove.values) move.method,
      ]) {
        server.on(method, (_) => null);
      }
      final client = server.client();
      await client.pause([_hash, _other]);
      await client.resume([_hash.toUpperCase()]);
      await client.recheck([_hash]);
      await client.reannounce([_hash]);
      for (final move in DelugeQueueMove.values) {
        await client.queueMove([_hash], move);
      }
      expect(server.of('core.pause_torrents').single.params, [
        [_hash, _other],
      ]);
      for (final call in server.calls.where(
        (call) =>
            call.method.startsWith('core.') &&
            call.method != 'core.pause_torrents',
      )) {
        expect(call.params, [
          [_hash],
        ]);
      }
    });

    test('holding the session names no torrent', () async {
      final server = FakeDeluge()
        ..on('core.pause_session', (_) => null)
        ..on('core.resume_session', (_) => null);
      final client = server.client();
      await client.setSessionPaused(true);
      await client.setSessionPaused(false);
      expect(server.methods.skip(1), [
        'core.pause_session',
        'core.resume_session',
      ]);
      expect(server.calls.last.params, isEmpty);
    });

    test('remove keeps the files unless asked', () async {
      final server = FakeDeluge()
        ..on('core.remove_torrents', (_) => <Object?>[]);
      final client = server.client();
      await client.removeTorrents([_hash]);
      await client.removeTorrents([_hash], deleteData: true);
      expect(
        [for (final c in server.of('core.remove_torrents')) c.params.last],
        [false, true],
      );
    });

    test('remove answers a list of what it kept, which is a '
        'failure', () async {
      final server = FakeDeluge()
        ..on(
          'core.remove_torrents',
          (_) => _fixture('remove_unknown')['result'],
        );
      final client = server.client();
      await expectLater(
        client.removeTorrents([_hash]),
        _failsWith(message: 'Deluge no longer has this torrent.'),
      );
      await expectLater(
        client.removeTorrents([_hash, _other]),
        _failsWith(
          message:
              'Deluge kept 1 of 2 torrents. Deluge no longer has this torrent.',
        ),
      );
    });

    test('limits go in KiB, and lifting one is written -1', () async {
      final server = FakeDeluge()..on('core.set_torrent_options', (_) => null);
      final client = server.client();
      await client.setSpeedLimits([_hash], downloadKibPerSec: 500);
      await client.setSpeedLimits([_hash], uploadKibPerSec: 0);
      expect(
        [for (final c in server.of('core.set_torrent_options')) c.params.last],
        [
          {'max_download_speed': 500},
          {'max_upload_speed': -1},
        ],
      );
    });

    test('a file\'s priority is written over the ones the daemon holds '
        'now', () async {
      final server = FakeDeluge()
        ..on(
          'core.get_torrent_status',
          (_) => {
            'file_priorities': [4, 0, 7],
          },
        )
        ..on('core.set_torrent_options', (_) => null);
      final client = server.client();
      await client.setFilePriority(_hash, 0, DelugeFilePriority.skip);
      expect(server.of('core.set_torrent_options').single.params.last, {
        'file_priorities': [0, 0, 7],
      });
      await expectLater(
        client.setFilePriority(_hash, 9, DelugeFilePriority.high),
        _failsWith(message: 'Deluge no longer lists this file.'),
      );
    });

    test('settings write only what changed', () async {
      final server = FakeDeluge()..on('core.set_config', (_) => null);
      final client = server.client();
      await client.setPreferences();
      expect(server.calls, isEmpty);
      await client.setPreferences(
        dht: false,
        listenPorts: (6881, 6889),
        encryption: DelugeEncryption.forced,
      );
      expect(server.of('core.set_config').single.params.single, {
        'dht': false,
        'listen_ports': [6881, 6889],
        'enc_in_policy': 0,
        'enc_out_policy': 0,
      });
    });
  });

  group('labels', () {
    FakeDeluge labelled() => FakeDeluge()
      ..on('core.get_enabled_plugins', (_) => ['Label'])
      ..on('label.get_labels', (_) => ['linux'])
      ..on('label.add', (_) => null)
      ..on('label.set_torrent', (_) => null);

    test('one Deluge does not know is made first', () async {
      final server = labelled();
      final client = server.client();
      await client.setLabel([_hash, _other], ' Films ');
      expect(server.of('label.add').single.params, ['films']);
      expect(
        [for (final c in server.of('label.set_torrent')) c.params],
        [
          [_hash, 'films'],
          [_other, 'films'],
        ],
      );
    });

    test('a known one is only set, and none asks nothing', () async {
      final server = labelled();
      final client = server.client();
      await client.setLabel([_hash], 'linux');
      expect(server.of('label.add'), isEmpty);
      server.calls.clear();
      await client.setLabel([_hash], '');
      expect(server.methods, ['label.set_torrent']);
      expect(server.calls.single.params, [_hash, '']);
    });

    test('with the plugin off it says so', () async {
      final server = FakeDeluge()
        ..on('core.get_enabled_plugins', (_) => <String>[]);
      await expectLater(
        server.client().setLabel([_hash], 'x'),
        _failsWith(message: "Deluge's Label plugin is off."),
      );
    });

    test('takes letters, digits, _ and -', () {
      for (final good in ['tv', 'TV-4k', 'a_b', '2026']) {
        expect(DelugeClient.isValidLabel(good), isTrue, reason: good);
      }
      for (final bad in ['', 'my films', 'séries', 'a/b']) {
        expect(DelugeClient.isValidLabel(bad), isFalse, reason: bad);
      }
    });
  });

  group('adding', () {
    test('a magnet, a link and a file each go to their own method', () async {
      final server = FakeDeluge();
      for (final method in ['magnet', 'url', 'file']) {
        server.on('core.add_torrent_$method', (_) => _hash);
      }
      final client = server.client();
      expect(await client.addTorrent(' magnet:?xt=urn:btih:$_hash '), (
        hash: _hash,
        isDuplicate: false,
        labelFailed: false,
      ));
      await client.addTorrent(
        'https://example.net/a.torrent',
        downloadLocation: '/mnt/films',
      );
      await client.addTorrentFile(Uint8List.fromList([1, 2, 3]));
      expect(server.of('core.add_torrent_magnet').single.params, [
        'magnet:?xt=urn:btih:$_hash',
        <String, Object?>{},
      ]);
      expect(server.of('core.add_torrent_url').single.params, [
        'https://example.net/a.torrent',
        {'download_location': '/mnt/films'},
      ]);
      expect(server.of('core.add_torrent_file').single.params, [
        'cupola.torrent',
        base64Encode([1, 2, 3]),
        <String, Object?>{},
      ]);
    });

    test('one that is there already is an answer, not a failure', () async {
      final server = FakeDeluge()
        ..on('core.add_torrent_magnet', (_) => _recorded('add_dup'));
      expect(await server.client().addTorrent('magnet:?x'), (
        hash: _hash,
        isDuplicate: true,
        labelFailed: false,
      ));
    });

    test('one the daemon could not fetch is its own sentence', () async {
      final server = FakeDeluge()
        ..on('core.add_torrent_url', (_) => _recorded('add_badurl'));
      await expectLater(
        server.client().addTorrent('https://example.net/a.torrent'),
        _failsWith(
          message:
              'Connection was refused by other side: 111: Connection refused.',
        ),
      );
    });

    test('a label that does not stick is said beside the success', () async {
      final server = FakeDeluge()
        ..on('core.add_torrent_magnet', (_) => _hash)
        ..on('core.get_enabled_plugins', (_) => <String>[]);
      expect(await server.client().addTorrent('magnet:?x', label: 'tv'), (
        hash: _hash,
        isDuplicate: false,
        labelFailed: true,
      ));
    });
  });

  test('a transport failure keeps its reason and not its request', () async {
    final client = DelugeClient(url: 'http://nas.local:8112', password: 'pw');
    addTearDown(client.close);
    client.dio.httpClientAdapter = _Refusing();
    await expectLater(
      client.version(),
      throwsA(
        isA<DelugeException>()
            .having((e) => '$e', 'text', isNot(contains('pw')))
            .having((e) => e.rejectedByDaemon, 'rejectedByDaemon', isFalse),
      ),
    );
  });

  test('a failure that wraps one keeps what that one knew', () {
    const redirected = DelugeException(
      'Deluge request failed',
      reason: ServiceFailureReason.redirected,
      cause: RedirectRefused('Sent to login.example.net.'),
    );
    expect(connectionFailureSentence(redirected), 'Sent to login.example.net.');
    expect(writeMayHaveLanded(redirected), isFalse);
  });

  test('with no daemon behind the Web UI, no write can have landed', () {
    const error = DelugeDaemonNotConnected('No daemon.');
    expect(writeMayHaveLanded(error), isFalse);
    expect(connectionFailureSentence(error), 'No daemon.');
  });
}

class _Refusing implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => throw const SocketException('Connection refused');
}
