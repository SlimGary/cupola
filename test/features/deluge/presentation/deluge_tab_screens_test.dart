import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:cupola/core/widgets/widgets.dart';
import 'package:cupola/features/deluge/presentation/deluge_tab_screens.dart';

import '../../../test_helpers/fake_deluge.dart';
import 'deluge_page.dart';

DelugeHousehold _household({
  List<String>? labels = const ['linux', 'movies'],
}) => DelugeHousehold(
  labels: labels,
  torrents: {
    sintel: torrentRow('Sintel', {'label': 'movies'}),
    debian: torrentRow('Debian'),
  },
);

Future<void> _tapRow(WidgetTester tester, String title) async {
  await tester.ensureVisible(find.text(title));
  await tester.pumpAndSettle();
  await tester.tap(find.text(title));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('with no connection neither tab asks anything', (tester) async {
    for (final page in const [DelugeLabelsScreen(), DelugeSessionScreen()]) {
      final server = _household();
      await pumpDeluge(tester, server, page, configured: false);
      expect(find.byType(NotConfiguredPlaceholder), findsOneWidget);
      expect(server.calls, isEmpty);
      await tester.pumpWidget(const SizedBox());
    }
  });

  group('Labels', () {
    Future<void> edit(WidgetTester tester, String hash) async {
      await tester.tap(find.byKey(ValueKey('deluge-label-edit-$hash')));
      await tester.pumpAndSettle();
    }

    testWidgets('counts the ones in use and lists the empty ones', (
      tester,
    ) async {
      await pumpDeluge(tester, _household(), const DelugeLabelsScreen());
      expect(find.text('movies\u00A0· 1'), findsOneWidget);
      expect(find.text('linux\u00A0· 0'), findsOneWidget);

      await tester.tap(find.text('movies\u00A0· 1'));
      await tester.pumpAndSettle();
      expect(find.text('Sintel'), findsOneWidget);
      expect(find.text('Debian'), findsNothing);
    });

    testWidgets('files a torrent under a known label', (tester) async {
      final server = _household();
      await pumpDeluge(tester, server, const DelugeLabelsScreen());
      await edit(tester, debian);
      await tester.tap(find.widgetWithText(ChoiceChip, 'linux').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(server.of('label.add'), isEmpty);
      expect(server.of('label.set_torrent').single.params, [debian, 'linux']);
      expect(find.text('linux\u00A0· 1'), findsOneWidget);
    });

    testWidgets('makes a new one, in Deluge\'s lower case', (tester) async {
      final server = _household();
      await pumpDeluge(tester, server, const DelugeLabelsScreen());
      await edit(tester, debian);
      final field = find.byKey(const ValueKey('deluge-label-field'));
      await tester.enterText(field, 'my iso');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Use letters, digits, - and _ only'), findsOneWidget);
      expect(server.of('label.add'), isEmpty);

      await tester.enterText(field, 'ISO');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(server.of('label.add').single.params, ['iso']);
      expect(find.text('Labeled iso'), findsOneWidget);
    });

    testWidgets('takes a label off', (tester) async {
      final server = _household();
      await pumpDeluge(tester, server, const DelugeLabelsScreen());
      await edit(tester, sintel);
      await tester.tap(find.widgetWithText(ChoiceChip, 'No label'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(server.of('label.set_torrent').single.params, [sintel, '']);
      expect(find.text('Label cleared'), findsOneWidget);
    });

    testWidgets('with the plugin off, says where to turn it on and offers no '
        'edit', (tester) async {
      await pumpDeluge(
        tester,
        _household(labels: null),
        const DelugeLabelsScreen(),
      );
      expect(find.textContaining('Label plugin is off'), findsOneWidget);
      expect(find.text('Sintel'), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
    });
  });

  group('Session', () {
    testWidgets('reads the daemon\'s settings, and one it left out as '
        'unknown', (tester) async {
      final server = _household()..config['max_active_downloading'] = null;
      await pumpDeluge(tester, server, const DelugeSessionScreen());
      expect(find.semantics.byLabel('Download limit, No limit'), findsOne);
      expect(find.semantics.byLabel('Active downloads, —'), findsOne);
      expect(find.textContaining('2.2.0'), findsWidgets);
    });

    testWidgets('a switch writes its own setting and no other', (tester) async {
      final server = _household();
      await pumpDeluge(tester, server, const DelugeSessionScreen());
      await _tapRow(tester, 'DHT');
      expect(server.of('core.set_config').single.params.single, {'dht': false});
      expect(find.text('DHT preference updated'), findsOneWidget);
    });

    testWidgets('a limit is typed in KB/s', (tester) async {
      final server = _household();
      await pumpDeluge(tester, server, const DelugeSessionScreen());
      await _tapRow(tester, 'Download limit');
      await tester.enterText(
        find.byKey(const ValueKey('deluge-session-number-field')),
        '750',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(server.of('core.set_config').single.params.single, {
        'max_download_speed': 750,
      });
    });

    testWidgets('ports out of range stay in the dialog', (tester) async {
      final server = _household();
      await pumpDeluge(tester, server, const DelugeSessionScreen());
      await _tapRow(tester, 'Listening ports');
      final field = find.byKey(const ValueKey('deluge-ports-field'));
      await tester.enterText(field, '70000');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(field, findsOneWidget);
      expect(server.of('core.set_config'), isEmpty);

      await tester.enterText(field, '6881-6889');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(server.of('core.set_config').single.params.single, {
        'listen_ports': [6881, 6889],
      });
    });

    test('ports: one, a range, and nothing else', () {
      expect(parseDelugePorts('6881'), (6881, 6881));
      expect(parseDelugePorts(' 6881 - 6891 '), (6881, 6891));
      for (final bad in ['', '0', '70000', '6891-6881', '1-2-3', 'abc']) {
        expect(parseDelugePorts(bad), isNull, reason: bad);
      }
    });

    testWidgets('a daemon that refuses the read is an error with Retry, not '
        'zeros', (tester) async {
      final server = _household()
        ..on(
          'core.get_config_values',
          (_) => const DelugeRefusal(3, 'exceptions.RuntimeError'),
        );
      await pumpDeluge(tester, server, const DelugeSessionScreen());
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('DHT'), findsNothing);
    });
  });
}
