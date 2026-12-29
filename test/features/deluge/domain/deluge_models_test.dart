import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cupola/core/status/lexicon.dart';
import 'package:cupola/core/status/media_status.dart';
import 'package:cupola/core/utils/unit_space.dart';
import 'package:cupola/features/deluge/domain/deluge_queue_order.dart';
import 'package:cupola/features/deluge/domain/deluge_tone.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/services/domain/download_client_faults.dart';

const _now = 1800000000;

DelugeTorrent _torrent([Map<String, dynamic> over = const {}]) =>
    DelugeTorrent.fromJson({
      'hash': 'ABC',
      'name': 'x',
      'state': 'Downloading',
      'progress': 40.0,
      'total_size': 1000,
      'total_wanted': 1000,
      'total_remaining': 600,
      'download_payload_rate': 0,
      'time_added': _now - 7200,
      'time_since_download': 0,
      'active_time': 7200,
      'queue': 0,
      'eta': 0,
      'ratio': 0.5,
      ...over,
    }, readAt: _now);

Map<String, dynamic> _fixture(String name) =>
    (jsonDecode(File('test/fixtures/deluge/$name.json').readAsStringSync())
            as Map<String, dynamic>)['result']
        as Map<String, dynamic>;

void main() {
  group('progress', () {
    test('is the download\'s, whatever Deluge is busy with', () {
      // Deluge answers 100 for any torrent in Error.
      expect(_torrent({'state': 'Error', 'progress': 100.0}).progress, 0.4);
      expect(_torrent({'state': 'Moving', 'progress': 80.0}).progress, 0.4);
    });

    test('a check has its own', () {
      final checking = _torrent({'state': 'Checking', 'progress': 25.0});
      expect(checking.progress, 0.4);
      expect(checking.checkProgress, 0.25);
      expect(_torrent().checkProgress, 0);
    });

    test('a magnet with no size yet is at zero, not done', () {
      final magnet = _torrent({
        'total_size': 0,
        'total_wanted': 0,
        'total_remaining': 0,
        'progress': 0.0,
      });
      expect(magnet.progress, 0);
      expect(magnet.isDone, isFalse);
      expect(magnet.isIncoming, isTrue);
    });
  });

  group('direction', () {
    test('Queued is a download waiting, or a finished torrent waiting', () {
      expect(_torrent({'state': 'Queued'}).isIncoming, isTrue);
      expect(_torrent({'state': 'Queued'}).statusLabel, 'Queued');
      final done = _torrent({
        'state': 'Queued',
        'is_finished': true,
        'total_remaining': 0,
      });
      expect(done.isIncoming, isFalse);
      expect(done.statusLabel, 'Queued to seed');
    });

    test('Paused reads Stopped, the app\'s word', () {
      expect(
        _torrent({'state': 'Paused'}).statusLabel,
        StateWord.stopped.label,
      );
    });

    test('a state Deluge adds one day is unknown and neutral', () {
      final strange = _torrent({'state': 'Dreaming'});
      expect(strange.status, DelugeStatus.unknown);
      expect(delugeTorrentTone(strange), StatusTone.neutral);
      expect(strange.isIncoming, isFalse);
    });
  });

  group('stuck', () {
    test('after the app\'s thirty minutes, and not before', () {
      expect(DelugeTorrent.stalledAfter, stuckAfter);
      expect(_torrent({'time_since_download': 1799}).isStalled, isFalse);
      expect(_torrent({'time_since_download': 1800}).isStalled, isTrue);
      expect(
        _torrent({'time_since_download': 1800}).warning,
        StateWord.stuck.label,
      );
    });

    test('never for one that never had a byte, until it waited that '
        'long', () {
      expect(
        _torrent({
          'time_since_download': -1,
          'time_added': _now - 60,
          'active_time': 60,
        }).isStalled,
        isFalse,
      );
      expect(_torrent({'time_since_download': -1}).isStalled, isTrue);
    });

    test('not while it was active for less than that', () {
      expect(
        _torrent({'time_since_download': 90000, 'active_time': 120}).isStalled,
        isFalse,
      );
    });

    test('only for a download that is meant to be moving', () {
      for (final state in ['Paused', 'Queued', 'Seeding', 'Checking']) {
        expect(
          _torrent({'state': state, 'time_since_download': 90000}).isStalled,
          isFalse,
          reason: state,
        );
      }
      expect(
        _torrent({
          'time_since_download': 90000,
          'download_payload_rate': 10,
        }).isStalled,
        isFalse,
      );
    });
  });

  test('an error says Deluge\'s reason, and its OK is not one', () {
    expect(
      _torrent({'state': 'Error', 'message': 'No space left'}).warning,
      'No space left',
    );
    expect(_torrent({'state': 'Error', 'message': 'OK'}).warning, 'Error');
    expect(delugeTorrentTone(_torrent({'state': 'Error'})), StatusTone.warning);
  });

  test('tones: done is green, in flight blue, stopped neutral', () {
    expect(
      delugeTorrentTone(_torrent({'state': 'Seeding'})),
      StatusTone.success,
    );
    expect(delugeTorrentTone(_torrent()), StatusTone.info);
    expect(delugeTorrentTone(_torrent({'state': 'Queued'})), StatusTone.info);
    expect(
      delugeTorrentTone(_torrent({'state': 'Paused'})),
      StatusTone.neutral,
    );
  });

  test('a ratio with nothing to divide by is unknown', () {
    expect(_torrent({'ratio': -1.0}).ratioLabel, '—');
    expect(_torrent().ratioLabel, '0.50');
  });

  test('limits: zero and -1 are both none', () {
    expect(delugeLimitLabel(-1), 'No limit');
    expect(delugeLimitLabel(0), 'No limit');
    expect(delugeLimitLabel(250), withUnit(250, 'KB/s'));
  });

  group('the queue', () {
    final now = DateTime.fromMillisecondsSinceEpoch(_now * 1000);

    test('groups', () {
      DelugeQueueGroup of(Map<String, dynamic> over) =>
          DelugeQueueGroup.of(_torrent(over), now);
      expect(of({}), DelugeQueueGroup.downloading);
      expect(of({'state': 'Error'}), DelugeQueueGroup.attention);
      expect(of({'time_since_download': 5000}), DelugeQueueGroup.attention);
      expect(of({'state': 'Queued'}), DelugeQueueGroup.waiting);
      expect(of({'state': 'Allocating'}), DelugeQueueGroup.waiting);
      expect(of({'state': 'Seeding'}), DelugeQueueGroup.seeding);
      expect(of({'state': 'Paused'}), DelugeQueueGroup.stopped);
      expect(of({'state': '?'}), DelugeQueueGroup.other);
    });

    test('a finished torrent has no place, and sorts last both ways', () {
      final rows = [
        _torrent({'name': 'done', 'queue': -1}),
        _torrent({'name': 'second', 'queue': 1}),
        _torrent({'name': 'first', 'queue': 0}),
      ];
      List<String> names(bool reverse) => [
        for (final t in DelugeQueueSort.queue.order(
          rows,
          reverse: reverse,
          stale: false,
        ))
          t.name,
      ];
      expect(names(false).last, 'done');
      expect(names(true).last, 'done');
      expect(names(false).first, isNot(names(true).first));
    });
  });

  group('files', () {
    test('join the two flat lists by position', () {
      final files = DelugeTorrentFile.listFromJson({
        'files': [
          {'index': 0, 'path': 'a/b.srt', 'size': 10},
          {'index': 1, 'path': 'a/c.mp4', 'size': 20},
        ],
        'file_progress': [1.0, 0.25],
        'file_priorities': [0, 7],
      });
      expect(files.first.priority, DelugeFilePriority.skip);
      expect(files.last.priority, DelugeFilePriority.high);
      expect(files.last.progress, 0.25);
    });

    test('as Deluge 2.2.0 answers them', () {
      final files = DelugeTorrentFile.listFromJson(_fixture('files'));
      expect(files, isNotEmpty);
      expect(files[5].name, 'Sintel/Sintel.mp4');
      expect(files[5].priority, DelugeFilePriority.normal);
    });

    test('a magnet without its metadata has none', () {
      expect(DelugeTorrentFile.listFromJson(const {}), isEmpty);
    });

    test('a priority between two names reads as the lower', () {
      expect(DelugeFilePriority.fromCode(2), DelugeFilePriority.low);
      expect(DelugeFilePriority.fromCode(5), DelugeFilePriority.normal);
      expect(DelugeFilePriority.fromCode(7), DelugeFilePriority.high);
    });
  });

  group('trackers', () {
    test('the announce is the torrent\'s, and the row in use is marked', () {
      final trackers = DelugeTrackers.fromJson({
        ..._fixture('trackers_ok'),
        'tracker_host': 'debian.org',
      });
      expect(trackers.isWorking, isTrue);
      expect(trackers.statusLabel, 'Working');
      expect(trackers.trackers.single.isCurrent, isTrue);
      expect(delugeTrackersTone(trackers), StatusTone.success);
    });

    test('a failed announce says why, in amber', () {
      final trackers = DelugeTrackers.fromJson(const {
        'tracker_status': 'Error: timed out',
        'trackers': [],
      });
      expect(trackers.hasFailed, isTrue);
      expect(trackers.failureReason, 'timed out');
      expect(delugeTrackersTone(trackers), StatusTone.warning);
    });

    test('one not made yet is neither', () {
      final trackers = DelugeTrackers.fromJson(const {});
      expect(trackers.statusLabel, 'Not announced yet');
      expect(delugeTrackersTone(trackers), StatusTone.neutral);
      expect(DelugeTrackers.countLabel(trackers.totalSeeds), '—');
    });
  });

  test('the session keeps an unanswered setting unknown', () {
    final session = DelugeSession.fromAnswers(
      version: '2.0.3',
      isPaused: false,
      plugins: const [],
      config: const {'max_download_speed': null, 'dht': true},
    );
    expect(session.maxDownloadSpeed, isNull);
    expect(session.dht, isTrue);
    expect(session.encryptionIn, isNull);
    expect(session.hasLabels, isFalse);
  });

  test('the daemon\'s counters', () {
    final stats = DelugeStats.fromJson(_fixture('session'));
    expect(stats.downloadSpeed, 34113800);
    expect(stats.peers, 14);
    expect(stats.dhtNodes, 280);
    expect(stats.hasIncomingConnections, isTrue);
    expect(DelugeStats.fromJson(const {}).hasIncomingConnections, isNull);
  });
}
