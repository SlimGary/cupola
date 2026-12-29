import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:cupola/features/deluge/presentation/deluge_torrent_detail_screen.dart';

import 'deluge_page.dart';

DelugeHousehold _household([Map<String, Object?> over = const {}]) =>
    DelugeHousehold(
      torrents: {
        sintel: torrentRow('Sintel', {
          'max_download_speed': 250,
          'label': 'movies',
          'files': [
            {'index': 0, 'path': 'Sintel/Sintel.de.srt', 'size': 1652},
            {'index': 1, 'path': 'Sintel/Sintel.mp4', 'size': 129241752},
          ],
          'file_progress': [1.0, 0.25],
          'file_priorities': [0, 4],
          'trackers': [
            {'url': 'udp://backup.test:80/announce', 'tier': 1, 'message': ''},
            {
              'url': 'https://tracker.example.net/announce',
              'tier': 0,
              'message': '',
            },
          ],
          'next_announce': 1500,
          ...over,
        }),
      },
    );

Future<void> _open(
  WidgetTester tester,
  DelugeHousehold server, {
  String? tab,
  String hash = sintel,
}) async {
  await pumpDeluge(tester, server, DelugeTorrentDetailScreen(hash: hash));
  if (tab != null) {
    await tester.tap(find.widgetWithText(Tab, tab));
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets('Info states what Deluge reports', (tester) async {
    await _open(tester, _household());
    expect(find.text('50.0%'), findsOneWidget);
    expect(find.text('Downloading'), findsOneWidget);
    expect(find.text('250\u00A0KB/\u2060s'), findsOneWidget);
    expect(find.text('No limit'), findsOneWidget);
    expect(find.text('movies'), findsOneWidget);
    // Seeds of the swarm's; peers alone, since no tracker counted them.
    expect(find.text('6 of 48'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    // Never completed: an em dash, not 1970.
    expect(find.text('—'), findsOneWidget);
  });

  testWidgets('a hash copied in capitals finds the torrent', (tester) async {
    await _open(tester, _household(), hash: sintel.toUpperCase());
    expect(find.text('Sintel'), findsWidgets);
  });

  testWidgets('a torrent that is gone is said to be, with a way back', (
    tester,
  ) async {
    await _open(tester, _household(), hash: bunny);
    expect(find.text('This torrent is not in Deluge'), findsOneWidget);
  });

  testWidgets('the files and trackers are read by their own tab', (
    tester,
  ) async {
    final server = _household();
    await _open(tester, server);
    expect(server.of('core.get_torrent_status'), isEmpty);
    await tester.tap(find.widgetWithText(Tab, 'Files'));
    await tester.pumpAndSettle();
    expect(server.of('core.get_torrent_status'), isNotEmpty);
  });

  testWidgets('a file\'s priority is one choice of four, Skip among them', (
    tester,
  ) async {
    final server = _household();
    await _open(tester, server, tab: 'Files');
    expect(find.text('Skip'), findsOneWidget);
    await tester.tap(find.text('Sintel/Sintel.mp4'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(server.of('core.set_torrent_options').single.params, [
      [sintel],
      {
        'file_priorities': [0, 7],
      },
    ]);
    expect(find.text('High'), findsOneWidget);
  });

  testWidgets('a magnet with no metadata yet has no files', (tester) async {
    await _open(
      tester,
      _household({
        'files': <Object?>[],
        'file_progress': <Object?>[],
        'file_priorities': <Object?>[],
      }),
      tab: 'Files',
    );
    expect(find.text('No files'), findsOneWidget);
  });

  testWidgets('Trackers leads with the announce, and marks the one in use', (
    tester,
  ) async {
    await _open(tester, _household(), tab: 'Trackers');
    expect(find.text('Working'), findsOneWidget);
    expect(find.text('Tier 0\u00A0· In use'), findsOneWidget);
    expect(find.text('Tier 1'), findsOneWidget);
  });

  testWidgets('a failed announce keeps its reason', (tester) async {
    await _open(
      tester,
      _household({'tracker_status': 'Error: timed out'}),
      tab: 'Trackers',
    );
    expect(find.text('Last announce failed'), findsOneWidget);
    expect(find.text('timed out'), findsOneWidget);
  });

  testWidgets('each action names this torrent', (tester) async {
    final server = _household();
    await _open(tester, server, tab: 'Actions');
    for (final (label, method) in [
      ('Look for peers again', 'core.force_reannounce'),
      ('Move to top', 'core.queue_top'),
      ('Verify local data', 'core.force_recheck'),
      ('Stop', 'core.pause_torrents'),
      ('Start', 'core.resume_torrents'),
    ]) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(server.of(method).single.params, [
        [sintel],
      ], reason: label);
    }
  });
}
