import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:cupola/core/models/service_kpi.dart';
import 'package:cupola/core/theme.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/deluge/presentation/deluge_provider.dart';
import 'package:cupola/features/services/domain/service_summary.dart';
import 'package:cupola/features/services/presentation/service_kpi_provider.dart';
import 'package:cupola/features/services/presentation/services_provider.dart';
import 'package:cupola/features/settings/data/settings_provider.dart';

import '../../../test_helpers/fake_deluge.dart';
import '../../../test_helpers/settings_scope.dart';

const sintel = '08ada5a7a6183aae1e09d831df6748d566095a10';
const bunny = 'dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c';
const debian = 'e75a1a6b922815d64cfa9b8904208d3a85143495';

const _gb = 1024 * 1024 * 1024;

/// A torrent as the daemon holds it, on top of a download that is moving.
Map<String, Object?> torrentRow(
  String name, [
  Map<String, Object?> over = const {},
]) => {
  'name': name,
  'state': 'Downloading',
  'progress': 40.0,
  'total_size': _gb,
  'total_wanted': _gb,
  'total_remaining': _gb ~/ 2,
  'download_payload_rate': 1048576,
  'upload_payload_rate': 0,
  'eta': 512,
  'ratio': 0.42,
  'total_uploaded': 2048,
  'all_time_download': 4096,
  'download_location': '/mnt/tank/downloads',
  'message': 'OK',
  'tracker_host': 'example.net',
  'tracker_status': 'Announce OK',
  'time_added': 1730000000,
  'completed_time': 0,
  'time_since_download': 0,
  'active_time': 3600,
  'num_seeds': 6,
  'num_peers': 2,
  'total_seeds': 48,
  'total_peers': -1,
  'queue': 0,
  'is_finished': false,
  'max_download_speed': -1,
  'max_upload_speed': -1,
  'label': '',
  ...over,
};

/// What a finished torrent has different.
const seeding = <String, Object?>{
  'state': 'Seeding',
  'progress': 100.0,
  'total_remaining': 0,
  'download_payload_rate': 0,
  'eta': 0,
  'ratio': 1.6,
  'queue': -1,
  'is_finished': true,
};

/// A Deluge holding [torrents], whose writes change what it holds: the pages
/// are tested through the app's own client, and what they show after an action
/// is what the server then answers.
class DelugeHousehold extends FakeDeluge {
  DelugeHousehold({
    Map<String, Map<String, Object?>>? torrents,
    List<String>? labels = const ['linux', 'movies'],
  }) : torrents = torrents ?? {},
       labels = labels == null ? null : [...labels] {
    on('daemon.get_version', (_) => '2.2.0');
    on('core.is_session_paused', (_) => sessionPaused);
    on(
      'core.get_enabled_plugins',
      (_) => this.labels == null ? <String>[] : ['Label'],
    );
    on(
      'core.get_config_values',
      (params) => {
        for (final key in params.single! as List) '$key': config[key],
      },
    );
    on(
      'core.get_session_status',
      (_) => {
        'payload_download_rate': 1048576.0,
        'payload_upload_rate': 0.0,
        'total_payload_download': 2 * _gb,
        'total_payload_upload': _gb,
        'peer.num_peers_connected': 8,
        'dht.dht_nodes': 280,
        'net.has_incoming_connections': 1,
      },
    );
    on('core.get_torrents_status', (_) => this.torrents);
    on('core.get_torrent_status', (params) => this.torrents[params.first]);
    on('core.get_free_space', (_) => 12 * _gb);
    on('label.get_labels', (_) => this.labels);
    on('label.add', (params) {
      this.labels!.add('${params.single}');
      return null;
    });
    on('label.set_torrent', (params) {
      this.torrents[params.first]!['label'] = params.last;
      return null;
    });
    void each(String method, void Function(Map<String, Object?> row) change) =>
        on(method, (params) {
          for (final hash in params.first! as List) {
            change(this.torrents[hash]!);
          }
          return null;
        });
    each('core.pause_torrents', (row) => row['state'] = 'Paused');
    each('core.resume_torrents', (row) => row['state'] = 'Downloading');
    each('core.force_recheck', (row) => row['state'] = 'Checking');
    for (final method in [
      'core.force_reannounce',
      for (final move in DelugeQueueMove.values) move.method,
    ]) {
      each(method, (_) {});
    }
    on('core.set_torrent_options', (params) {
      for (final hash in params.first! as List) {
        this.torrents[hash]!.addAll((params.last! as Map).cast());
      }
      return null;
    });
    on('core.remove_torrents', (params) {
      (params.first! as List).forEach(this.torrents.remove);
      return <Object?>[];
    });
    on('core.set_config', (params) {
      config.addAll((params.single! as Map).cast());
      return null;
    });
    on('core.pause_session', (_) {
      sessionPaused = true;
      return null;
    });
    on('core.resume_session', (_) {
      sessionPaused = false;
      return null;
    });
  }

  final Map<String, Map<String, Object?>> torrents;

  /// The Label plugin's labels; null when the plugin is off.
  final List<String>? labels;
  bool sessionPaused = false;

  final Map<String, Object?> config = {
    'download_location': '/mnt/tank/downloads',
    'max_download_speed': -1.0,
    'max_upload_speed': 5120.0,
    'listen_ports': [6881, 6891],
    'random_port': false,
    'dht': true,
    'upnp': true,
    'natpmp': true,
    'utpex': true,
    'lsd': true,
    'enc_in_policy': 1,
    'enc_out_policy': 1,
    'max_connections_global': 200,
    'max_connections_per_torrent': -1,
    'max_upload_slots_global': 4,
    'stop_seed_at_ratio': true,
    'stop_seed_ratio': 2.0,
    'remove_seed_at_ratio': false,
    'max_active_downloading': 3,
    'max_active_seeding': 5,
    'max_active_limit': 8,
  };
}

/// Draws [page] over [server], through the app's own client and providers.
/// The poll stands still: each test asks for the reads it is about.
Future<void> pumpDeluge(
  WidgetTester tester,
  FakeDeluge server,
  Widget page, {
  bool configured = true,
}) async {
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final client = server.client();
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        currentSettingsProvider.overrideWith(
          (ref) => configured
              ? settingsWith(
                  delugeUrl: 'http://nas.local:8112',
                  delugePassword: 'deluge',
                )
              : settingsWith(),
        ),
        delugeClientProvider.overrideWithValue(client),
        delugePollingProvider.overrideWith((ref) {}),
        delugeDetailPollingProvider.overrideWith((ref, hash) {}),
        serviceSummaryProvider.overrideWith(
          (ref, service) async => ServiceSummary(
            service: service,
            status: ServiceSummaryStatus.online,
            host: 'nas.local',
            version: '2.2.0',
          ),
        ),
        serviceKpiProvider.overrideWith(
          (ref, service) async => const <ServiceKpi>[],
        ),
      ],
      child: MaterialApp(theme: AppTheme.darkTheme(), home: page),
    ),
  );
  await tester.pumpAndSettle();
}
