import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:cupola/core/widgets/section_header.dart';
import 'package:cupola/features/deluge/data/deluge_client.dart';
import 'package:cupola/features/deluge/presentation/deluge_actions.dart';
import 'package:cupola/features/deluge/presentation/deluge_screen.dart';
import 'package:cupola/features/deluge/presentation/widgets/deluge_actions_bar.dart';
import 'package:cupola/core/network/connection_failure.dart';

import '../../../test_helpers/fake_deluge.dart';
import '../../../test_helpers/tooltip_finders.dart';
import 'deluge_page.dart';

/// The queue with the band's own action above it, as the host draws them.
Widget _page() => const Scaffold(
  body: Stack(
    children: [
      DelugeScreen(),
      Positioned(top: 0, right: 0, child: DelugeActionsBar()),
    ],
  ),
);

Finder _section(String title) =>
    find.byWidgetPredicate((w) => w is SectionHeader && w.title == title);

DelugeHousehold _household() => DelugeHousehold(
  torrents: {
    sintel: torrentRow('Sintel'),
    bunny: torrentRow('Big Buck Bunny', seeding),
    debian: torrentRow('Debian', {
      'state': 'Error',
      'message': 'No space left on device',
    }),
  },
);

Future<void> _choose(WidgetTester tester, String torrent, String item) async {
  await tester.tap(find.byUiTooltip('Actions for $torrent'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('files each torrent under what it is doing', (tester) async {
    await pumpDeluge(tester, _household(), _page());
    for (final title in ['Needs you', 'Downloading', 'Seeding']) {
      expect(_section(title), findsOneWidget, reason: title);
    }
    expect(find.text('Sintel'), findsOneWidget);
    expect(find.textContaining('No space left on device'), findsOneWidget);
  });

  testWidgets('Stop and Start act on the one torrent, and the row says the '
      'new state', (tester) async {
    final server = _household();
    await pumpDeluge(tester, server, _page());
    await _choose(tester, 'Sintel', 'Stop');
    expect(server.of('core.pause_torrents').single.params, [
      [sintel],
    ]);
    expect(_section('Stopped'), findsOneWidget);

    await _choose(tester, 'Sintel', 'Start');
    expect(server.of('core.resume_torrents').single.params, [
      [sintel],
    ]);
    expect(_section('Downloading'), findsOneWidget);
  });

  testWidgets('a write Deluge refused says why, in its words', (tester) async {
    final server = _household()
      ..on(
        'core.pause_torrents',
        (_) => DelugeRefusal.daemon('WrappedException', "'$sintel'"),
      );
    await pumpDeluge(tester, server, _page());
    await _choose(tester, 'Sintel', 'Stop');
    expect(find.textContaining('Could not stop the torrent'), findsOneWidget);
    expect(
      find.textContaining('Deluge no longer has this torrent.'),
      findsOneWidget,
    );
  });

  testWidgets('removing keeps the files unless the box is ticked', (
    tester,
  ) async {
    final server = _household();
    await pumpDeluge(tester, server, _page());
    await _choose(tester, 'Sintel', 'Remove…');
    await tester.tap(find.widgetWithText(FilledButton, 'Remove torrent'));
    await tester.pumpAndSettle();
    expect(server.of('core.remove_torrents').single.params, [
      [sintel],
      false,
    ]);
    expect(find.text('Sintel'), findsNothing);

    await _choose(tester, 'Big Buck Bunny', 'Remove…');
    await tester.tap(find.text('Also delete the downloaded files'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(FilledButton, 'Remove and delete files'),
    );
    await tester.pumpAndSettle();
    expect(server.of('core.remove_torrents').last.params, [
      [bunny],
      true,
    ]);
  });

  testWidgets('a selection acts on every torrent in it', (tester) async {
    final server = _household();
    await pumpDeluge(tester, server, _page());
    await tester.longPress(find.text('Sintel'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Big Buck Bunny'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('deluge-selection-stop')));
    await tester.pumpAndSettle();
    expect(
      (server.of('core.pause_torrents').single.params.single! as List).toSet(),
      {sintel, bunny},
    );

    await tester.tap(find.byKey(const ValueKey('deluge-selection-cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('deluge-selection-stop')), findsNothing);
  });

  testWidgets('a held session is said beside the count, and is the band\'s to '
      'start', (tester) async {
    final server = _household()..sessionPaused = true;
    await pumpDeluge(tester, server, _page());
    expect(find.textContaining('Session stopped'), findsOneWidget);

    await tester.tap(find.byUiTooltip('Queue options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start the session'));
    await tester.pumpAndSettle();
    expect(server.sessionPaused, isFalse);
    expect(find.textContaining('Session stopped'), findsNothing);
  });

  group('Add torrent', () {
    Future<void> open(WidgetTester tester) async {
      await tester.tap(find.byUiTooltip('Add torrent'));
      await tester.pumpAndSettle();
    }

    Future<void> type(WidgetTester tester, String field, String text) =>
        tester.enterText(find.widgetWithText(TextField, field), text);

    testWidgets('sends the link with the daemon\'s folder and the label', (
      tester,
    ) async {
      final server = _household();
      server.on('core.add_torrent_magnet', (_) {
        server.torrents['f' * 40] = torrentRow('Cosmos Laundromat');
        return 'f' * 40;
      });
      await pumpDeluge(tester, server, _page());
      await open(tester);
      expect(find.text('/mnt/tank/downloads'), findsOneWidget);
      await type(tester, 'Magnet link or .torrent URL', 'magnet:?xt=x');
      await tester.tap(find.widgetWithText(ChoiceChip, 'movies'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();

      expect(server.of('core.add_torrent_magnet').single.params, [
        'magnet:?xt=x',
        {'download_location': '/mnt/tank/downloads'},
      ]);
      expect(server.of('label.set_torrent').single.params, [
        'f' * 40,
        'movies',
      ]);
      expect(find.text('Torrent added'), findsOneWidget);
      expect(find.text('Cosmos Laundromat'), findsOneWidget);
    });

    testWidgets('a label the plugin would refuse is said before anything is '
        'sent', (tester) async {
      final server = _household();
      await pumpDeluge(tester, server, _page());
      await open(tester);
      await type(tester, 'Magnet link or .torrent URL', 'magnet:?xt=x');
      await type(tester, 'Label (optional)', 'my films');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.text('Use letters, digits, - and _ only'), findsOneWidget);
      expect(server.of('core.add_torrent_magnet'), isEmpty);
    });

    testWidgets('no label is asked for while the plugin is off', (
      tester,
    ) async {
      await pumpDeluge(tester, DelugeHousehold(labels: null), _page());
      await open(tester);
      expect(find.text('Label (optional)'), findsNothing);
    });

    testWidgets('a torrent that is there already is named', (tester) async {
      final server = _household()
        ..on(
          'core.add_torrent_magnet',
          (_) => DelugeRefusal.daemon(
            'AddTorrentError',
            'Torrent already in session ($sintel).',
          ),
        );
      await pumpDeluge(tester, server, _page());
      await open(tester);
      await type(tester, 'Magnet link or .torrent URL', 'magnet:?xt=x');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Already in Deluge'), findsOneWidget);
      expect(find.text('Torrent added'), findsNothing);
    });
  });

  group('what an add came to', () {
    DelugeAddVerdict of(Object error) =>
        DelugeAddReport.from(error: error).verdict;

    test('Deluge\'s own refusal, one never sent, and one nobody '
        'confirmed', () {
      expect(
        of(const DelugeException('No', rejectedByDaemon: true)),
        DelugeAddVerdict.refused,
      );
      expect(
        of(const DelugeDaemonNotConnected('No daemon')),
        DelugeAddVerdict.notSent,
      );
      expect(
        of(
          const DelugeException(
            'No',
            reason: ServiceFailureReason.unauthorized,
          ),
        ),
        DelugeAddVerdict.notSent,
      );
      expect(
        of(const DelugeException('Slow', reason: ServiceFailureReason.timeout)),
        DelugeAddVerdict.unconfirmed,
      );
    });

    test('a label that did not stick is said beside the success', () {
      final report = DelugeAddReport.from(
        outcome: (hash: sintel, isDuplicate: false, labelFailed: true),
      );
      expect(report.verdict, DelugeAddVerdict.added);
      expect(report.message, 'Torrent added, without its label');
    });
  });
}
