import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cupola/features/services/presentation/service_band_ink.dart';
import 'package:cupola/features/settings/data/settings_provider.dart';
import 'package:cupola/features/settings/domain/service_key.dart';
import 'package:cupola/features/deluge/presentation/deluge_actions.dart';
import 'package:cupola/features/deluge/presentation/deluge_provider.dart';
import 'package:cupola/features/deluge/presentation/widgets/add_deluge_torrent.dart';

/// Deluge's band action: the tools that belong to the connection rather than to
/// one tab, drawn on every tab of its bar exactly as the other torrent clients'
/// are. The session's own stop is beside Add for the same reason: it holds
/// every torrent whichever tab is being read.
class DelugeActionsBar extends ConsumerWidget {
  const DelugeActionsBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: const [_AddTorrentButton(), _DelugeOverflowMenu()],
    );
  }
}

class _AddTorrentButton extends ConsumerWidget {
  const _AddTorrentButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return IconButton(
      icon: Icon(
        Icons.add_rounded,
        color: serviceBandInk(context, ServiceKey.deluge),
      ),
      onPressed: () => showDelugeAddTorrent(context, ref),
      tooltip: 'Add torrent',
    );
  }
}

class _DelugeOverflowMenu extends ConsumerWidget {
  const _DelugeOverflowMenu();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The configured gate comes first: a service provider that throws is a
    // provider Riverpod retries, and a header drawn over an unconfigured
    // connection would ask a question the placeholder already answers.
    final configured = ref
        .watch(currentSettingsProvider)
        .isServiceConfigured(ServiceKey.deluge);
    final stopped =
        configured &&
        (ref.watch(delugeSessionProvider).asData?.value.isPaused ?? false);
    return PopupMenuButton<bool>(
      icon: Icon(
        Icons.more_vert_rounded,
        color: serviceBandInk(context, ServiceKey.deluge),
      ),
      tooltip: 'Queue options',
      onSelected: (stop) {
        HapticFeedback.selectionClick();
        runDelugeAction(
          context,
          ref,
          action: (c) => c.setSessionPaused(stop),
          successMessage: stop ? 'Session stopped' : 'Session started',
          failureMessage: stop
              ? 'Could not stop the session'
              : 'Could not start the session',
          invalidate: delugeReadAfterWrite,
        );
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: !stopped,
          // The session, not "all torrents": what somebody stopped by hand
          // stays stopped when it starts again.
          child: Text(stopped ? 'Start the session' : 'Stop the session'),
        ),
      ],
    );
  }
}
