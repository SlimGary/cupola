import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import 'package:cupola/core/app_animation.dart';
import 'package:cupola/core/app_spacing.dart';
import 'package:cupola/core/lifecycle/page_activity.dart';
import 'package:cupola/core/generated/design_tokens.g.dart';
import 'package:cupola/core/theme.dart';
import 'package:cupola/core/widgets/widgets.dart';
import 'package:cupola/features/services/presentation/service_tab_well.dart';
import 'package:cupola/features/settings/data/settings_provider.dart';
import 'package:cupola/features/settings/domain/connection_presentation.dart';
import 'package:cupola/features/settings/domain/service_key.dart';
import 'package:cupola/features/deluge/data/deluge_client.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/deluge/presentation/deluge_actions.dart';
import 'package:cupola/features/deluge/presentation/deluge_overview_provider.dart';
import 'package:cupola/features/deluge/presentation/deluge_provider.dart';
import 'package:cupola/features/deluge/presentation/widgets/add_deluge_torrent.dart'
    show delugeLabelRule;

/// The Label plugin's labels, and which torrent is filed under each.
///
/// A label is a record of its own in Deluge and a torrent has at most one, so
/// the page lists the empty ones too and an edit is a choice, not a list.
class DelugeLabelsScreen extends ConsumerStatefulWidget {
  const DelugeLabelsScreen({super.key, this.topPadding = 0});

  final double topPadding;

  @override
  ConsumerState<DelugeLabelsScreen> createState() => _DelugeLabelsScreenState();
}

class _DelugeLabelsScreenState extends ConsumerState<DelugeLabelsScreen> {
  String? _selectedLabel;

  @override
  Widget build(BuildContext context) {
    final configured = ref.watch(
      currentSettingsProvider.select(
        (settings) => settings.isServiceConfigured(ServiceKey.deluge),
      ),
    );
    if (!configured) {
      return NotConfiguredPlaceholder.forService(ServiceKey.deluge);
    }

    // The same three-second read as the Queue tab: the labels and the
    // per-label tallies move with the torrents, so they move with the poll.
    ref.watchWhileLive(context, delugePollingProvider);
    final torrents = ref.watch(delugeTorrentsProvider);
    final labels = ref.watch(delugeLabelsProvider);

    return AmbientScaffold(
      accent: ServiceKey.deluge.accent,
      body: Padding(
        // The host's two bands and the status bar the upper one consumes:
        // this page has no `SafeArea` and no app bar to take the inset off.
        padding: EdgeInsets.only(
          top: widget.topPadding + MediaQuery.paddingOf(context).top,
        ),
        child: AsyncValueWidget<List<DelugeTorrent>>(
          value: torrents,
          serviceName: 'Deluge labels',
          loadingLabel: 'Loading Deluge labels',
          onRetry: () => ref.invalidate(delugeTorrentsProvider),
          skeleton: const ListRowsShimmer(count: 6),
          isEmpty: (items) => items.isEmpty,
          emptyBuilder: AppEmptyStatePage(
            emptyState: AppEmptyState(
              icon: Icons.label_off_outlined,
              title: 'No torrents to label',
              message: 'Labels can be assigned after a torrent is added.',
              accentColor: ServiceKey.deluge.accent,
            ),
          ),
          data: (items) => _labelsBody(context, items, labels),
        ),
      ),
    );
  }

  Widget _labelsBody(
    BuildContext context,
    List<DelugeTorrent> torrents,
    AsyncValue<DelugeLabels> read,
  ) {
    final well = ServiceTabWell.insetOf(context);
    final tallies = read.value?.tallies ?? const <DelugeLabelTally>[];
    final labels = tallies.map((item) => item.label).toList(growable: false);
    final selected = labels.contains(_selectedLabel) ? _selectedLabel : null;
    final visible = selected == null
        ? torrents
        : torrents
              .where((torrent) => torrent.label == selected)
              .toList(growable: false);
    final canEdit = read.value?.pluginOn ?? false;

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(delugeTorrentsProvider);
        ref.invalidate(delugeLabelNamesProvider);
        await Future<void>.delayed(AppAnimation.durationMd);
      },
      // A `CustomScrollView`, not a `ListView(children:)`: a seedbox has one or
      // two thousand torrents, and only the rows on screen are built.
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: well),
            sliver: SliverList.list(
              children: [
                if (read.hasError)
                  InlineErrorRetry(
                    message: sectionFailureMessage(
                      ServiceKey.deluge,
                      read.error,
                      consequence:
                          'its labels are not shown, and editing them is off',
                    ),
                    error: read.error,
                    service: ServiceKey.deluge,
                    onRetry: () => ref.invalidate(delugeLabelNamesProvider),
                  )
                else if (read.value?.pluginOn == false)
                  const _LabelPluginNote(),
                SectionHeader(
                  title: 'Labels',
                  // `—` until the plugin has answered, and while it is off.
                  subtitle: canEdit ? '${tallies.length}' : '—',
                  showChevron: false,
                ),
                const SizedBox(height: AppSpacing.sm),
                SelectionPills<String?>(
                  values: [null, ...labels],
                  selected: selected,
                  labelBuilder: (label) {
                    if (label == null) return 'All\u00A0· ${torrents.length}';
                    final count = tallies
                        .firstWhere((item) => item.label == label)
                        .count;
                    return '$label\u00A0· $count';
                  },
                  onSelected: (label) => setState(() => _selectedLabel = label),
                ),
                SectionHeader(
                  title: 'Torrents',
                  subtitle: selected == null
                      ? '${torrents.length}'
                      : '${visible.length} of ${torrents.length}',
                  showChevron: false,
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              AppSpacing.lg + well,
              0,
              AppSpacing.lg + well,
              FloatingNavBarMetrics.getScrollViewBottomPadding(context),
            ),
            sliver: visible.isEmpty
                ? const SliverToBoxAdapter(
                    child: AppEmptyState.inline(
                      icon: Icons.filter_alt_off_rounded,
                      title: 'No matching torrents',
                    ),
                  )
                : SliverList.separated(
                    itemCount: visible.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: AppSpacing.sm),
                    itemBuilder: (context, index) => _TorrentLabelRow(
                      torrent: visible[index],
                      canEdit: canEdit,
                      onEdit: () => _editLabel(visible[index], labels),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _editLabel(DelugeTorrent torrent, List<String> known) async {
    final label = await showDialog<String>(
      context: context,
      builder: (_) => _LabelDialog(torrent: torrent, known: known),
    );
    if (label == null || label == torrent.label || !mounted) return;

    await runDelugeAction(
      context,
      ref,
      action: (client) => client.setLabel([torrent.hash], label),
      successMessage: label.isEmpty ? 'Label cleared' : 'Labeled $label',
      failureMessage: 'Could not change the label',
      invalidate: <ProviderOrFamily>[
        delugeTorrentsProvider,
        delugeLabelNamesProvider,
      ],
    );
  }
}

class _LabelPluginNote extends StatelessWidget {
  const _LabelPluginNote();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const message =
        "Deluge's Label plugin is off. Turn it on in Deluge, under "
        'Preferences → Plugins, to file torrents under a label.';

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: Semantics(
        container: true,
        label: message,
        child: ExcludeSemantics(
          child: AppCard.outlined(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  color: statusToneColor(
                    theme.colorScheme,
                    StatusTone.info,
                    surface: theme.colorScheme.surfaceContainer,
                  ),
                  size: DesignTokens.sizeIcon,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(message, style: theme.textTheme.bodyMedium),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TorrentLabelRow extends StatelessWidget {
  const _TorrentLabelRow({
    required this.torrent,
    required this.canEdit,
    required this.onEdit,
  });

  final DelugeTorrent torrent;
  final bool canEdit;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = torrent.label;
    final spokenLabel = label.isEmpty ? 'No label' : label;

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '${torrent.name}, $spokenLabel',
      child: AppCard.outlined(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.sell_outlined,
                color: theme.colorScheme.onSurfaceVariant,
                size: DesignTokens.sizeIcon,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      torrent.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.rowTitle(theme.brightness),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    if (label.isEmpty)
                      Text(
                        'No label',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: CupolaThemeColors.of(context).dimText,
                        ),
                      )
                    else
                      TagChip(text: label),
                  ],
                ),
              ),
            ),
            if (canEdit) ...[
              const SizedBox(width: AppSpacing.sm),
              IconButton(
                key: ValueKey('deluge-label-edit-${torrent.hash}'),
                onPressed: onEdit,
                tooltip: 'Change the label of ${torrent.name}',
                icon: const Icon(
                  Icons.edit_outlined,
                  size: DesignTokens.sizeIcon,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Picks one label for a torrent, or none, or names a new one. Pops with the
/// label (empty for none) on Save, null on Cancel.
class _LabelDialog extends StatefulWidget {
  const _LabelDialog({required this.torrent, required this.known});

  final DelugeTorrent torrent;
  final List<String> known;

  @override
  State<_LabelDialog> createState() => _LabelDialogState();
}

class _LabelDialogState extends State<_LabelDialog> {
  final _controller = TextEditingController();
  late String _picked = widget.torrent.label;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final typed = _controller.text.trim();
    if (typed.isNotEmpty && !DelugeClient.isValidLabel(typed)) {
      setState(() => _error = delugeLabelRule);
      return;
    }
    Navigator.of(
      context,
    ).pop(typed.isEmpty ? _picked : DelugeClient.normalizeLabel(typed));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Label for ${widget.torrent.name}'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xxs,
            children: [
              for (final label in ['', ...widget.known])
                ChoiceChip(
                  label: Text(label.isEmpty ? 'No label' : label),
                  // A name being typed is the choice while there is one.
                  selected: _controller.text.trim().isEmpty && _picked == label,
                  onSelected: (_) => setState(() {
                    _picked = label;
                    _controller.clear();
                    _error = null;
                  }),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            key: const ValueKey('deluge-label-field'),
            controller: _controller,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'New label',
              errorText: _error,
              errorMaxLines: 2,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}

/// The daemon's settings this app writes: speed, connection, peers, seeding,
/// queues and what happens to a new torrent.
class DelugeSessionScreen extends ConsumerWidget {
  const DelugeSessionScreen({super.key, this.topPadding = 0});

  final double topPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final configured = ref.watch(
      currentSettingsProvider.select(
        (settings) => settings.isServiceConfigured(ServiceKey.deluge),
      ),
    );
    if (!configured) {
      return NotConfiguredPlaceholder.forService(ServiceKey.deluge);
    }

    final session = ref.watch(delugeSessionProvider);
    return AmbientScaffold(
      accent: ServiceKey.deluge.accent,
      body: Padding(
        // The host's two bands and the status bar the upper one consumes:
        // this page has no `SafeArea` and no app bar to take the inset off.
        padding: EdgeInsets.only(
          top: topPadding + MediaQuery.paddingOf(context).top,
        ),
        child: AsyncValueWidget<DelugeSession>(
          value: session,
          serviceName: 'Deluge session',
          loadingLabel: 'Loading Deluge session settings',
          onRetry: () => ref.invalidate(delugeSessionProvider),
          skeleton: const ListRowsShimmer(count: 8),
          data: (value) => _DelugeSessionBody(session: value),
        ),
      ),
    );
  }
}

class _DelugeSessionBody extends ConsumerStatefulWidget {
  const _DelugeSessionBody({required this.session});

  final DelugeSession session;

  @override
  ConsumerState<_DelugeSessionBody> createState() => _DelugeSessionBodyState();
}

class _DelugeSessionBodyState extends ConsumerState<_DelugeSessionBody> {
  bool _saving = false;

  DelugeSession get session => widget.session;

  @override
  Widget build(BuildContext context) {
    final well = ServiceTabWell.insetOf(context);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(delugeSessionProvider);
        await Future<void>.delayed(AppAnimation.durationMd);
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg + well,
          AppSpacing.sm,
          AppSpacing.lg + well,
          FloatingNavBarMetrics.getScrollViewBottomPadding(context),
        ),
        children: [
          _DaemonCard(session: session),
          if (_saving) ...[
            const SizedBox(height: AppSpacing.sm),
            Semantics(
              label: 'Saving Deluge session settings',
              child: const LinearProgressIndicator(),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          _SettingsSection(
            title: 'Speed',
            children: [
              _valueRow(
                icon: Icons.south_rounded,
                title: 'Download limit',
                value: _speed(session.maxDownloadSpeed),
                hint: 'edits the download limit',
                onTap: () => _editLimit(
                  title: 'Download limit in KB/s',
                  current: session.maxDownloadSpeed,
                  onSave: (value) => _write(
                    (client) => client.setPreferences(
                      maxDownloadSpeed: value.toDouble(),
                    ),
                    successMessage: 'Download limit updated',
                  ),
                ),
              ),
              _valueRow(
                icon: Icons.north_rounded,
                title: 'Upload limit',
                value: _speed(session.maxUploadSpeed),
                hint: 'edits the upload limit',
                onTap: () => _editLimit(
                  title: 'Upload limit in KB/s',
                  current: session.maxUploadSpeed,
                  onSave: (value) => _write(
                    (client) =>
                        client.setPreferences(maxUploadSpeed: value.toDouble()),
                    successMessage: 'Upload limit updated',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _SettingsSection(
            title: 'Connection',
            children: [
              _valueRow(
                icon: Icons.router_outlined,
                title: 'Listening ports',
                value: session.randomPort
                    ? 'Random'
                    : _ports(session.listenPorts),
                hint: 'edits the listening ports',
                onTap: session.randomPort ? null : _editPorts,
              ),
              _toggleRow(
                icon: Icons.shuffle_rounded,
                title: 'Random port on start',
                value: session.randomPort,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(randomPort: value),
                  successMessage: 'Random port preference updated',
                ),
              ),
              _toggleRow(
                icon: Icons.device_hub_outlined,
                title: 'UPnP port forwarding',
                value: session.upnp,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(upnp: value),
                  successMessage: 'UPnP preference updated',
                ),
              ),
              _toggleRow(
                icon: Icons.device_hub_outlined,
                title: 'NAT-PMP port forwarding',
                value: session.natPmp,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(natPmp: value),
                  successMessage: 'NAT-PMP preference updated',
                ),
              ),
              _valueRow(
                icon: Icons.lock_outline_rounded,
                title: 'Encryption',
                value: _encryptionLabel,
                hint: 'edits peer encryption',
                onTap: _editEncryption,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _SettingsSection(
            title: 'Peers',
            children: [
              _valueRow(
                icon: Icons.groups_outlined,
                title: 'Connections in total',
                value: _limit(session.maxConnectionsGlobal),
                hint: 'edits the connection limit',
                onTap: () => _editLimit(
                  title: 'Connections in total',
                  current: session.maxConnectionsGlobal,
                  onSave: (value) => _write(
                    (client) =>
                        client.setPreferences(maxConnectionsGlobal: value),
                    successMessage: 'Connection limit updated',
                  ),
                ),
              ),
              _valueRow(
                icon: Icons.group_outlined,
                title: 'Connections per torrent',
                value: _limit(session.maxConnectionsPerTorrent),
                hint: 'edits the per-torrent connection limit',
                onTap: () => _editLimit(
                  title: 'Connections per torrent',
                  current: session.maxConnectionsPerTorrent,
                  onSave: (value) => _write(
                    (client) =>
                        client.setPreferences(maxConnectionsPerTorrent: value),
                    successMessage: 'Per-torrent connection limit updated',
                  ),
                ),
              ),
              _valueRow(
                icon: Icons.upload_outlined,
                title: 'Upload slots',
                value: _limit(session.maxUploadSlotsGlobal),
                hint: 'edits the upload slots',
                onTap: () => _editLimit(
                  title: 'Upload slots',
                  current: session.maxUploadSlotsGlobal,
                  onSave: (value) => _write(
                    (client) =>
                        client.setPreferences(maxUploadSlotsGlobal: value),
                    successMessage: 'Upload slots updated',
                  ),
                ),
              ),
              _toggleRow(
                icon: Icons.hub_outlined,
                title: 'DHT',
                value: session.dht,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(dht: value),
                  successMessage: 'DHT preference updated',
                ),
              ),
              _toggleRow(
                icon: Icons.swap_horiz_rounded,
                title: 'Peer exchange',
                value: session.peerExchange,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(peerExchange: value),
                  successMessage: 'Peer exchange preference updated',
                ),
              ),
              _toggleRow(
                icon: Icons.lan_outlined,
                title: 'Local peer discovery',
                value: session.localPeerDiscovery,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(localPeerDiscovery: value),
                  successMessage: 'Local peer discovery preference updated',
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _SettingsSection(
            title: 'Seeding',
            children: [
              _toggleRow(
                icon: Icons.percent_rounded,
                title: 'Stop at ratio',
                value: session.stopSeedAtRatio,
                subtitle: session.stopSeedAtRatio
                    ? 'Ratio ${_ratio(session.stopSeedRatio)}'
                    : null,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(stopSeedAtRatio: value),
                  successMessage: 'Seed ratio preference updated',
                ),
              ),
              _valueRow(
                icon: Icons.balance_rounded,
                title: 'Seed ratio limit',
                value: _ratio(session.stopSeedRatio),
                hint: 'edits the seed ratio limit',
                onTap: () => _editDouble(
                  title: 'Seed ratio limit',
                  current: session.stopSeedRatio,
                  min: 0,
                  onSave: (value) => _write(
                    (client) => client.setPreferences(stopSeedRatio: value),
                    successMessage: 'Seed ratio limit updated',
                  ),
                ),
              ),
              _toggleRow(
                icon: Icons.playlist_remove_rounded,
                title: 'Remove at ratio',
                value: session.removeSeedAtRatio,
                subtitle: session.stopSeedAtRatio
                    ? 'The files stay on disk'
                    : 'Applies while Stop at ratio is on',
                onChanged: (value) => _write(
                  (client) => client.setPreferences(removeSeedAtRatio: value),
                  successMessage: 'Remove at ratio preference updated',
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _SettingsSection(
            title: 'Queues',
            children: [
              _valueRow(
                icon: Icons.download_outlined,
                title: 'Active downloads',
                value: _limit(session.maxActiveDownloading),
                hint: 'edits how many torrents download at once',
                onTap: () => _editLimit(
                  title: 'Active downloads',
                  current: session.maxActiveDownloading,
                  onSave: (value) => _write(
                    (client) =>
                        client.setPreferences(maxActiveDownloading: value),
                    successMessage: 'Active downloads updated',
                  ),
                ),
              ),
              _valueRow(
                icon: Icons.upload_outlined,
                title: 'Active seeds',
                value: _limit(session.maxActiveSeeding),
                hint: 'edits how many torrents seed at once',
                onTap: () => _editLimit(
                  title: 'Active seeds',
                  current: session.maxActiveSeeding,
                  onSave: (value) => _write(
                    (client) => client.setPreferences(maxActiveSeeding: value),
                    successMessage: 'Active seeds updated',
                  ),
                ),
              ),
              _valueRow(
                icon: Icons.format_list_numbered_rounded,
                title: 'Active in total',
                value: _limit(session.maxActiveLimit),
                hint: 'edits how many torrents are active at once',
                onTap: () => _editLimit(
                  title: 'Active in total',
                  current: session.maxActiveLimit,
                  onSave: (value) => _write(
                    (client) => client.setPreferences(maxActiveLimit: value),
                    successMessage: 'Active torrents updated',
                  ),
                ),
              ),
              _toggleRow(
                icon: Icons.speed_rounded,
                title: 'Leave slow torrents out of the count',
                value: session.dontCountSlowTorrents,
                onChanged: (value) => _write(
                  (client) =>
                      client.setPreferences(dontCountSlowTorrents: value),
                  successMessage: 'Slow torrent preference updated',
                ),
              ),
              _toggleRow(
                icon: Icons.vertical_align_top_rounded,
                title: 'Add new torrents at the top',
                value: session.queueNewToTop,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(queueNewToTop: value),
                  successMessage: 'Queue preference updated',
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _SettingsSection(
            title: 'Behavior',
            children: [
              _toggleRow(
                icon: Icons.play_arrow_rounded,
                title: 'Start added torrents',
                value: !session.addPaused,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(addPaused: !value),
                  successMessage: 'Start preference updated',
                ),
              ),
              _toggleRow(
                icon: Icons.first_page_rounded,
                title: 'First and last pieces first',
                value: session.prioritizeFirstLastPieces,
                onChanged: (value) => _write(
                  (client) =>
                      client.setPreferences(prioritizeFirstLastPieces: value),
                  successMessage: 'Piece order preference updated',
                ),
              ),
              _toggleRow(
                icon: Icons.sd_storage_outlined,
                title: 'Reserve disk space first',
                value: session.preAllocateStorage,
                onChanged: (value) => _write(
                  (client) => client.setPreferences(preAllocateStorage: value),
                  successMessage: 'Disk space preference updated',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _toggleRow({
    required IconData icon,
    required String title,
    required bool value,
    required ValueChanged<bool> onChanged,
    String? subtitle,
  }) {
    return _SessionToggleRow(
      icon: icon,
      title: title,
      value: value,
      subtitle: subtitle,
      enabled: !_saving,
      onChanged: onChanged,
    );
  }

  Widget _valueRow({
    required IconData icon,
    required String title,
    required String value,
    String? hint,
    VoidCallback? onTap,
  }) {
    return _SessionValueRow(
      icon: icon,
      title: title,
      value: value,
      hint: hint,
      onTap: _saving ? null : onTap,
    );
  }

  Future<void> _write(
    Future<void> Function(DelugeClient client) action, {
    required String successMessage,
  }) async {
    if (_saving) return;
    setState(() => _saving = true);
    await runDelugeAction(
      context,
      ref,
      action: action,
      successMessage: successMessage,
      failureMessage: 'Could not update the Deluge session',
      invalidate: <ProviderOrFamily>[
        delugeSessionProvider,
        delugeSessionFactsProvider,
        delugeFreeSpaceProvider,
      ],
    );
    if (mounted) setState(() => _saving = false);
  }

  /// Asks for a limit where zero means none, which is how a person writes it;
  /// Deluge writes `-1`.
  Future<void> _editLimit({
    required String title,
    required num? current,
    required Future<void> Function(int value) onSave,
  }) => _editInt(
    title: title,
    current: current == null ? null : (current > 0 ? current.round() : 0),
    min: 0,
    range: '1 or more, or 0 for no limit',
    onSave: (value) => onSave(value == 0 ? -1 : value),
  );

  Future<void> _editInt({
    required String title,
    required int? current,
    required int min,
    required String range,
    // `Future<void> Function`, not `ValueChanged`: every caller hands back a
    // `_write`, and firing that and forgetting it left `_saving` flipping back
    // before the request had answered.
    required Future<void> Function(int value) onSave,
  }) async {
    final value = await _showNumberDialog<int>(
      context,
      title: title,
      current: current?.toString() ?? '',
      parse: int.tryParse,
      valid: (value) => value >= min,
      range: range,
    );
    if (value != null && mounted) await onSave(value);
  }

  Future<void> _editDouble({
    required String title,
    required double? current,
    required double min,
    required Future<void> Function(double value) onSave,
  }) async {
    final value = await _showNumberDialog<double>(
      context,
      title: title,
      current: current?.toString() ?? '',
      parse: double.tryParse,
      valid: (value) => value.isFinite && value >= min,
      range: '$min or more',
      decimal: true,
    );
    if (value != null && mounted) await onSave(value);
  }

  Future<void> _editPorts() async {
    final ports = await showDialog<(int, int)>(
      context: context,
      builder: (_) => _PortsDialog(current: _ports(session.listenPorts)),
    );
    if (ports == null || !mounted) return;
    await _write(
      (client) => client.setPreferences(listenPorts: ports),
      successMessage: 'Listening ports updated',
    );
  }

  /// One word for Deluge's two settings, in and out, which this page writes
  /// together; both when somebody set them apart.
  String get _encryptionLabel {
    final (incoming, outgoing) = (session.encryptionIn, session.encryptionOut);
    if (incoming == null || outgoing == null) return '—';
    return incoming == outgoing
        ? incoming.label
        : '${incoming.label} in, ${outgoing.label.toLowerCase()} out';
  }

  Future<void> _editEncryption() async {
    final value = await showDialog<DelugeEncryption>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Peer encryption'),
        children: [
          for (final value in DelugeEncryption.values)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(value),
              child: Text(value.label),
            ),
        ],
      ),
    );
    if (value == null || !mounted) return;
    await _write(
      (client) => client.setPreferences(encryption: value),
      successMessage: 'Encryption preference updated',
    );
  }
}

class _DaemonCard extends StatelessWidget {
  const _DaemonCard({required this.session});

  final DelugeSession session;

  @override
  Widget build(BuildContext context) {
    final version = session.version.trim().isEmpty
        ? '—'
        : session.version.trim();
    return Semantics(
      container: true,
      label: [
        'Deluge version $version',
        if (session.isPaused) 'session stopped',
      ].join(', '),
      child: ExcludeSemantics(
        child: AppCard.filled(
          accentColor: ServiceKey.deluge.accent,
          child: Row(
            children: [
              const Icon(
                Icons.settings_ethernet_rounded,
                size: DesignTokens.sizeIcon,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  'Deluge $version',
                  style: AppTheme.rowTitle(Theme.of(context).brightness),
                ),
              ),
              if (session.isPaused)
                Text(
                  'Session stopped',
                  style: Theme.of(
                    context,
                  ).textTheme.labelLarge?.weight(FontWeight.w600),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SectionHeader.flush(title: title, showChevron: false),
      const SizedBox(height: AppSpacing.sm),
      SettingsGroupCard(children: children),
    ],
  );
}

class _SessionValueRow extends StatelessWidget {
  const _SessionValueRow({
    required this.icon,
    required this.title,
    required this.value,
    this.hint,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String value;
  final String? hint;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: onTap != null,
      label: '$title, $value',
      hint: onTap == null ? null : hint,
      onTap: onTap,
      child: ExcludeSemantics(
        child: SettingsCard.grouped(
          leading: Icon(icon, size: DesignTokens.sizeIcon),
          title: title,
          trailing: Text(
            value,
            textAlign: TextAlign.end,
            style: Theme.of(
              context,
            ).textTheme.labelLarge?.weight(FontWeight.w600),
          ),
          onTap: onTap,
          accentColor: ServiceKey.deluge.accent,
        ),
      ),
    );
  }
}

class _SessionToggleRow extends StatelessWidget {
  const _SessionToggleRow({
    required this.icon,
    required this.title,
    required this.value,
    required this.enabled,
    required this.onChanged,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final state = value ? 'On' : 'Off';
    final spoken = [title, state, ?subtitle].join(', ');
    final activate = enabled ? () => onChanged(!value) : null;
    return Semantics(
      container: true,
      enabled: enabled,
      toggled: value,
      label: spoken,
      hint: enabled ? 'toggles $title' : 'saving another setting',
      onTap: activate,
      child: ExcludeSemantics(
        child: SettingsCard.grouped(
          leading: Icon(icon, size: DesignTokens.sizeIcon),
          title: title,
          subtitle: subtitle,
          trailing: IgnorePointer(
            child: Switch(value: value, onChanged: enabled ? onChanged : null),
          ),
          onTap: activate,
          accentColor: ServiceKey.deluge.accent,
        ),
      ),
    );
  }
}

Future<T?> _showNumberDialog<T extends num>(
  BuildContext context, {
  required String title,
  required String current,
  required T? Function(String value) parse,
  required bool Function(T value) valid,
  required String range,
  bool decimal = false,
}) {
  return showDialog<T>(
    context: context,
    builder: (_) => _NumberDialog<T>(
      title: title,
      current: current,
      parse: parse,
      valid: valid,
      range: range,
      decimal: decimal,
    ),
  );
}

/// A number field with Cancel and Save, for one session preference.
///
/// The controller lives in this [State]: a `showDialog` future completes as the
/// route pops, well before the exit transition ends, so a controller disposed
/// after that `await` was gone while the field was still on screen fading out.
class _NumberDialog<T extends num> extends StatefulWidget {
  const _NumberDialog({
    required this.title,
    required this.current,
    required this.parse,
    required this.valid,
    required this.range,
    required this.decimal,
  });

  final String title;
  final String current;
  final T? Function(String value) parse;
  final bool Function(T value) valid;
  final String range;
  final bool decimal;

  @override
  State<_NumberDialog<T>> createState() => _NumberDialogState<T>();
}

class _NumberDialogState<T extends num> extends State<_NumberDialog<T>> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.current,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = widget.parse(_controller.text.trim());
    if (value == null || !widget.valid(value)) {
      setState(() => _error = 'Enter a value in range');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey('deluge-session-number-field'),
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.numberWithOptions(decimal: widget.decimal),
        decoration: InputDecoration(
          labelText: widget.title,
          helperText: 'Accepted range: ${widget.range}',
          errorText: _error,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}

/// Asks for the first and the last port Deluge listens on, as `6881-6891` or
/// one port alone.
class _PortsDialog extends StatefulWidget {
  const _PortsDialog({required this.current});

  final String current;

  @override
  State<_PortsDialog> createState() => _PortsDialogState();
}

class _PortsDialogState extends State<_PortsDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.current == '—' ? '' : widget.current,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final ports = parseDelugePorts(_controller.text);
    if (ports == null) {
      setState(() => _error = 'Enter a port, or two in order');
      return;
    }
    Navigator.of(context).pop(ports);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Listening ports'),
      content: TextField(
        key: const ValueKey('deluge-ports-field'),
        controller: _controller,
        autofocus: true,
        // Not the number pad: a phone's has no dash.
        keyboardType: TextInputType.text,
        decoration: InputDecoration(
          labelText: 'Listening ports',
          helperText: 'One port, or a range such as 6881-6891',
          errorText: _error,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}

/// The two ports in [text], or null when it holds no valid range. One port is a
/// range of one.
(int, int)? parseDelugePorts(String text) {
  final parts = text.trim().split(RegExp(r'\s*[-–]\s*'));
  if (parts.length > 2) return null;
  final first = int.tryParse(parts.first);
  final last = int.tryParse(parts.last);
  if (first == null || last == null) return null;
  if (first < 1 || last > 65535 || first > last) return null;
  return (first, last);
}

String _ports(List<int> ports) => switch (ports) {
  [final first, final last] when first != last => '$first-$last',
  [final port, ...] => '$port',
  _ => '—',
};

/// A limit the daemon reported, `No limit` for the `-1` it writes for none, or
/// an em dash when it did not report one.
String _limit(num? value) => switch (value) {
  null => '—',
  <= 0 => 'No limit',
  _ => '${value.round()}',
};

String _speed(double? value) => value == null ? '—' : delugeLimitLabel(value);

/// A seed ratio to two places, or an em dash when the daemon did not say.
String _ratio(double? value) => value == null ? '—' : value.toStringAsFixed(2);
