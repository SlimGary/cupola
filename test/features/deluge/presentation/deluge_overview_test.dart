import 'package:flutter_test/flutter_test.dart';

import 'package:cupola/core/status/media_status.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/deluge/presentation/deluge_overview_provider.dart';
import 'package:cupola/features/deluge/presentation/deluge_overview_screen.dart';

import 'deluge_page.dart';

final _now = DateTime(2026, 12, 20, 15);
int _epoch(DateTime at) => at.millisecondsSinceEpoch ~/ 1000;

DelugeTorrent _torrent(String name, [Map<String, Object?> over = const {}]) =>
    DelugeTorrent.fromJson({
      ...torrentRow(name, over),
      'hash': name,
    }, readAt: _epoch(_now));

void main() {
  test('what needs a person leads, then what arrives, then what is given '
      'back', () {
    final rows = delugeTransferring([
      _torrent('idle seed', seeding),
      _torrent('seed', {...seeding, 'upload_payload_rate': 100}),
      _torrent('second', {'queue': 1}),
      _torrent('first', {'queue': 0}),
      _torrent('broken', {'state': 'Error'}),
    ]);
    expect(
      [for (final t in rows) t.name],
      ['broken', 'first', 'second', 'seed', 'idle seed'],
    );
  });

  test('the counts are unknown until the list is read', () {
    expect(delugeTransferringSubtitle(null), '—');
    expect(
      delugeTransferringSubtitle([_torrent('a'), _torrent('b', seeding)]),
      '1 downloading\u00A0· 1 seeding',
    );
  });

  test('labels: busiest first, the empty ones too, none with the plugin '
      'off', () {
    final torrents = [
      _torrent('a', {'label': 'tv'}),
      _torrent('b', {'label': 'tv'}),
      _torrent('c', {'label': 'new'}),
    ];
    final labels = delugeLabelTallies(torrents, ['linux', 'tv']);
    expect(
      [for (final t in labels.tallies) (t.label, t.count)],
      [('tv', 2), ('new', 1), ('linux', 0)],
    );
    expect(delugeLabelTallies(torrents, null).pluginOn, isFalse);
  });

  test('finished today is the calendar day, newest first', () {
    DelugeTorrent done(String name, DateTime at) =>
        _torrent(name, {...seeding, 'completed_time': _epoch(at)});
    final items = delugeFinishedToday([
      done('midnight', DateTime(2026, 12, 20)),
      done('yesterday', DateTime(2026, 12, 19, 23, 59)),
      done('noon', DateTime(2026, 12, 20, 12)),
      _torrent('never'),
    ], now: _now);
    expect([for (final item in items) item.name], ['noon', 'midnight']);
  });

  group('the session\'s facts', () {
    const stats = DelugeStats(
      downloadSpeed: 0,
      uploadSpeed: 0,
      downloadedBytes: 0,
      uploadedBytes: 0,
    );
    DelugeSessionFact fact(String label, {bool paused = false, int? free}) =>
        delugeSessionFacts(
          DelugeSession(
            version: '2.2.0',
            isPaused: paused,
            downloadLocation: '/downloads',
          ),
          stats: stats,
          freeSpaceBytes: free,
        ).singleWhere((f) => f.label == label);

    test('a full disk is a fault, and one nobody measured is unknown', () {
      expect(fact('Free space').value, '—');
      expect(fact('Free space').tone, StatusTone.neutral);
      expect(fact('Free space', free: 0).tone, StatusTone.warning);
    });

    test('a held session leads, and is no fault', () {
      expect(fact('Session', paused: true).value, 'Stopped');
      expect(fact('Session', paused: true).tone, isNot(StatusTone.warning));
    });

    test('a limit the daemon left out is unknown, not none', () {
      expect(fact('Download limit').value, '—');
    });
  });

  testWidgets('the page draws the fault, the labels and the session', (
    tester,
  ) async {
    await pumpDeluge(
      tester,
      DelugeHousehold(
        torrents: {
          sintel: torrentRow('Sintel', {'label': 'movies'}),
          debian: torrentRow('Debian', {
            'state': 'Error',
            'message': 'No space left',
          }),
        },
      ),
      const DelugeOverviewScreen(),
    );
    expect(find.text('1 torrent needs you'), findsOneWidget);
    expect(find.textContaining('No space left'), findsWidgets);
    expect(find.text('movies'), findsOneWidget);
    expect(find.textContaining('Free space'), findsOneWidget);
    expect(find.text('Nothing finished today'), findsOneWidget);
  });
}
