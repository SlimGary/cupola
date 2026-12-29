import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cupola/core/app_spacing.dart';
import 'package:cupola/features/deluge/data/deluge_client.dart';
import 'package:cupola/features/deluge/presentation/deluge_actions.dart';
import 'package:cupola/features/deluge/presentation/deluge_overview_provider.dart';
import 'package:cupola/features/deluge/presentation/deluge_provider.dart';

/// What the Label plugin takes, said under a field that holds something else.
const delugeLabelRule = 'Use letters, digits, - and _ only';

/// The folder, the label and the torrent one add carries.
@immutable
class DelugeAddRequest {
  const DelugeAddRequest({
    required this.link,
    required this.file,
    required this.downloadLocation,
    required this.label,
  });

  final String link;
  final Uint8List? file;
  final String? downloadLocation;
  final String label;
}

/// Prompts for a magnet link, a `.torrent` URL or a `.torrent` file on this
/// device, and hands it to the daemon.
///
/// Lives beside the band action that opens it, not on the queue page: the Add is
/// the connection's own tool and sits in the header on every Deluge tab,
/// as qBittorrent's does, so it cannot belong to one tab's body.
Future<void> showDelugeAddTorrent(BuildContext context, WidgetRef ref) async {
  final request = await showDialog<DelugeAddRequest>(
    context: context,
    builder: (context) => const _AddTorrentDialog(),
  );
  if (!context.mounted || request == null) return;
  if (request.file == null && request.link.isEmpty) return;

  // Not [runDelugeAction]: its yes/no cannot say "already there" or "may have
  // been added".
  await runDelugeAdd(
    context,
    ref,
    request.link,
    file: request.file,
    downloadLocation: request.downloadLocation,
    label: request.label,
    // The queue and the band are read again whatever the verdict, and naming
    // the list is what tells the Home and Activity to read it now rather than
    // at their next poll (`readDownloadsAfterWrite`).
    invalidate: delugeReadAfterWrite,
  );
}

/// The link, folder and label fields of the add flow. Pops with the request on
/// Add, null on Cancel.
///
/// The save path starts at the daemon's own folder rather than empty: the folder
/// is the one thing an added torrent cannot be asked about afterwards without
/// opening Deluge.
///
/// The label field is there only while the Label plugin is on: without it the
/// daemon has nowhere to put one.
class _AddTorrentDialog extends ConsumerStatefulWidget {
  const _AddTorrentDialog();

  @override
  ConsumerState<_AddTorrentDialog> createState() => _AddTorrentDialogState();
}

class _AddTorrentDialogState extends ConsumerState<_AddTorrentDialog> {
  final _linkController = TextEditingController();
  final _newLabelController = TextEditingController();
  late final TextEditingController _pathController;
  String? _labelError;

  @override
  void initState() {
    super.initState();
    // The daemon's own folder, read once: the field is the user's from here
    // on, and a session answer that landed while the dialog was open must not
    // overwrite what they typed.
    _pathController = TextEditingController(
      text:
          ref.read(delugeSessionProvider).value?.downloadLocation.trim() ?? '',
    );
  }

  @override
  void dispose() {
    _linkController.dispose();
    _newLabelController.dispose();
    _pathController.dispose();
    super.dispose();
  }

  void _submit() => _pop(link: _linkController.text.trim());

  /// Closes with the request, unless the label is one the plugin would refuse:
  /// said here, where it can still be corrected, rather than after the torrent
  /// is in without it.
  void _pop({String link = '', Uint8List? file}) {
    final label = _newLabelController.text.trim();
    if (label.isNotEmpty && !DelugeClient.isValidLabel(label)) {
      setState(() => _labelError = delugeLabelRule);
      return;
    }
    final location = _pathController.text.trim();
    Navigator.of(context).pop(
      DelugeAddRequest(
        link: link,
        file: file,
        downloadLocation: location.isEmpty ? null : location,
        label: label,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final labels = ref.watch(delugeLabelsProvider).value;
    return AlertDialog(
      title: const Text('Add torrent'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _linkController,
            autofocus: true,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Magnet link or .torrent URL',
              hintText: 'magnet:?xt=urn:btih:…',
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            controller: _pathController,
            decoration: const InputDecoration(
              labelText: 'Save path (optional)',
              hintText: 'The daemon downloads into its own folder',
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          if (labels != null && labels.pluginOn) ...[
            TextField(
              controller: _newLabelController,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              onChanged: (_) => setState(() => _labelError = null),
              decoration: InputDecoration(
                labelText: 'Label (optional)',
                hintText: 'movies',
                errorText: _labelError,
                errorMaxLines: 2,
              ),
            ),
            if (labels.tallies.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xxs,
                children: [
                  // A torrent has one label: a chip fills the field, and the
                  // one already in it takes it out again.
                  for (final DelugeLabelTally(:label) in labels.tallies)
                    ChoiceChip(
                      label: Text(label),
                      selected: _newLabelController.text.trim() == label,
                      onSelected: (selected) => setState(() {
                        _newLabelController.text = selected ? label : '';
                        _labelError = null;
                      }),
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _chooseFile,
          child: const Text('Choose a .torrent file'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Add')),
      ],
    );
  }

  Future<void> _chooseFile() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['torrent'],
    );
    if (file == null || !mounted) return;
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on Exception {
      return;
    }
    if (!mounted) return;
    _pop(file: bytes);
  }
}
