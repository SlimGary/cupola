import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import 'package:cupola/core/utils/service_action.dart';

import 'package:cupola/core/network/connection_failure.dart';
import 'package:cupola/core/utils/snack_bar_helper.dart';
import 'package:cupola/core/utils/unit_space.dart';
import 'package:cupola/core/widgets/widgets.dart';
import 'package:cupola/features/home/data/home_live.dart';
import 'package:cupola/features/deluge/data/deluge_client.dart';
import 'package:cupola/features/deluge/domain/models/deluge_models.dart';
import 'package:cupola/features/deluge/presentation/deluge_provider.dart';

/// The providers a queue write moves, named once: the list, the daemon's
/// counters and its settings.
///
/// Deluge's write methods answer null, with no echo of what was applied, so
/// re-reading is the only way to know what actually happened.
final delugeReadAfterWrite = <ProviderOrFamily>[
  delugeTorrentsProvider,
  delugeStatsProvider,
  delugeSessionProvider,
];

/// Runs a [DelugeClient] mutation with the shared plumbing: resolve the client,
/// await [action], invalidate [invalidate] providers and report the outcome.
/// Returns whether the mutation was accepted.
///
/// "Did it work" is exactly "did it throw": [DelugeClient] has already turned a
/// refusal, which Deluge answers with HTTP 200, into a [DelugeException] whose
/// message is a static sentence or the daemon's own last line, never the
/// password.
Future<bool> runDelugeAction(
  BuildContext context,
  WidgetRef ref, {
  required Future<void> Function(DelugeClient client) action,
  String? successMessage,
  required String failureMessage,
  List<ProviderOrFamily> invalidate = const [],
}) {
  final client = ref.read(delugeClientProvider);
  return runServiceAction(
    context,
    ref,
    action: () => action(client),
    successMessage: successMessage,
    failureMessage: failureMessage,
    invalidate: invalidate,
    // A rejected command usually means the queue moved under us, and
    // re-reading is what shows the user what is there now.
    refreshOnFailure: true,
  );
}

/// What an attempt to add a torrent came to.
enum DelugeAddVerdict {
  /// The daemon answered with the new torrent's hash.
  added,

  /// It holds this torrent already, and nothing was added.
  duplicate,

  /// The daemon read the request and refused it, in its own words.
  refused,

  /// The request never reached the daemon: no route, a TLS failure, a refused
  /// password, or a Web UI with no daemon behind it, so nothing can have been
  /// added.
  notSent,

  /// The request may have arrived and no answer came back: a timeout, a 5xx,
  /// a reply this app could not read. The torrent may or may not be there.
  unconfirmed,
}

/// The sentence the Add torrent flow shows for a [DelugeAddVerdict].
@immutable
class DelugeAddReport {
  const DelugeAddReport(this.verdict, this.message, {this.detail});

  /// Read from the add's outcome, or from what it threw.
  ///
  /// "Did it work" is not "did it throw" here, which is why this flow does not
  /// go through [runDelugeAction]: a duplicate is not a failure of the request,
  /// and a timeout may still have added the torrent. Each gets its own
  /// sentence, and none of them is "Torrent added".
  ///
  /// [duplicateName] is the name of the torrent that was already there, when
  /// the queue on screen has it.
  factory DelugeAddReport.from({
    DelugeAddOutcome? outcome,
    Object? error,
    String? duplicateName,
  }) {
    if (error == null && outcome != null) {
      if (outcome.isDuplicate) {
        return DelugeAddReport(
          DelugeAddVerdict.duplicate,
          'Already in Deluge',
          detail: duplicateName,
        );
      }
      return outcome.labelFailed
          ? const DelugeAddReport(
              DelugeAddVerdict.added,
              'Torrent added, without its label',
            )
          : const DelugeAddReport(DelugeAddVerdict.added, 'Torrent added');
    }
    // Before the reasons below: its own is a server error, which elsewhere
    // means the request may have landed, and there was no daemon to land on.
    if (error is DelugeDaemonNotConnected) {
      return DelugeAddReport(
        DelugeAddVerdict.notSent,
        'The torrent was not added',
        detail: error.message,
      );
    }
    if (error is DelugeException) {
      if (error.rejectedByDaemon) {
        return DelugeAddReport(
          DelugeAddVerdict.refused,
          'Deluge refused the torrent',
          detail: error.message,
        );
      }
      return switch (error.reason) {
        ServiceFailureReason.unreachable ||
        ServiceFailureReason.unreachableAtBoth ||
        ServiceFailureReason.tls ||
        ServiceFailureReason.plainHttp ||
        ServiceFailureReason.noSecureConnection ||
        ServiceFailureReason.localNetworkBlocked ||
        ServiceFailureReason.unauthorized ||
        ServiceFailureReason.addressRefused ||
        // The password never left the device's storage.
        ServiceFailureReason.secretUnread ||
        // Seerr's own two, never Deluge's.
        ServiceFailureReason.sessionEnded ||
        ServiceFailureReason.csrfRefused ||
        // Away from the only network that reaches the daemon: never sent.
        ServiceFailureReason.onlyAtHome ||
        ServiceFailureReason.notFound ||
        ServiceFailureReason.redirected ||
        // The gateway answered in the daemon's place: nothing reached it.
        ServiceFailureReason.accessGateway ||
        ServiceFailureReason.insecureTransport => DelugeAddReport(
          DelugeAddVerdict.notSent,
          'The torrent was not added',
          detail: error.message,
        ),
        ServiceFailureReason.timeout ||
        ServiceFailureReason.serverError ||
        ServiceFailureReason.invalidResponse ||
        ServiceFailureReason.unknown => DelugeAddReport(
          DelugeAddVerdict.unconfirmed,
          _unconfirmed,
          detail: error.message,
        ),
      };
    }
    return DelugeAddReport(
      DelugeAddVerdict.unconfirmed,
      _unconfirmed,
      detail: error == null ? null : failureDiagnostic(error),
    );
  }

  static const _unconfirmed =
      'Deluge did not confirm the add. Check the queue before adding it '
      'again.';

  final DelugeAddVerdict verdict;
  final String message;

  /// The daemon's words, the transport's, or the duplicate's name.
  final String? detail;
}

/// Hands [link] (or [file]) to the daemon and says what came of it; see
/// [DelugeAddReport.from]. The queue is re-read whatever the outcome.
///
/// [file], when given, is a `.torrent` file's bytes and [link] is ignored.
/// [downloadLocation] is a folder on the daemon's filesystem; null or empty
/// leaves it to the daemon, as an empty [label] leaves the torrent without one.
Future<DelugeAddVerdict> runDelugeAdd(
  BuildContext context,
  WidgetRef ref,
  String link, {
  Uint8List? file,
  String? downloadLocation,
  String? label,
  List<ProviderOrFamily> invalidate = const [],
}) async {
  // Not [ref] after the `await`: it dies with the page that asked.
  final container = ProviderScope.containerOf(context, listen: false);
  DelugeAddReport report;
  try {
    final client = ref.read(delugeClientProvider);
    try {
      final outcome = file != null
          ? await client.addTorrentFile(
              file,
              downloadLocation: downloadLocation,
              label: label,
            )
          : await client.addTorrent(
              link,
              downloadLocation: downloadLocation,
              label: label,
            );
      report = DelugeAddReport.from(
        outcome: outcome,
        duplicateName: outcome.isDuplicate
            ? container
                  .read(delugeTorrentsProvider)
                  .value
                  ?.where((torrent) => torrent.hash == outcome.hash)
                  .firstOrNull
                  ?.name
            : null,
      );
    } catch (e) {
      report = DelugeAddReport.from(error: e);
    }
  } catch (e) {
    // No client, so no request left the device.
    report = DelugeAddReport(
      DelugeAddVerdict.notSent,
      'The torrent was not added',
      detail: 'Deluge is not set up here, so nothing was sent.',
    );
  }
  for (final provider in invalidate) {
    container.invalidate(provider);
  }
  // The Home and Activity read the queue rather than watching it, so a torrent
  // that was added is missing from both until their own poll.
  readDownloadsAfterWrite(container, invalidate);
  if (context.mounted) {
    switch (report.verdict) {
      case DelugeAddVerdict.added:
        SnackBarHelper.success(context, report.message);
      case DelugeAddVerdict.duplicate:
        SnackBarHelper.info(context, report.message, detail: report.detail);
      case DelugeAddVerdict.refused ||
          DelugeAddVerdict.notSent ||
          DelugeAddVerdict.unconfirmed:
        SnackBarHelper.error(context, report.message, detail: report.detail);
    }
  }
  return report.verdict;
}

/// Asks for one torrent's own limit and writes it, in the API's KiB per second.
///
/// The row menu and the detail page's Actions tab ask the same question, so
/// the dialog, its start value and the write live here once. Zero is how *no
/// limit* is written, and a result that is not a figure writes nothing rather
/// than clearing a live limit.
Future<void> setDelugeTorrentLimit(
  BuildContext context,
  WidgetRef ref,
  DelugeTorrent torrent, {
  required bool isDownload,
}) async {
  final currentKib = isDownload
      ? torrent.maxDownloadSpeed
      : torrent.maxUploadSpeed;
  final result = await showSpeedLimitDialog(
    context,
    title: isDownload ? 'Download limit' : 'Upload limit',
    currentLimitBytes: currentKib > 0 ? currentKib * 1024 : 0,
  );
  if (result == null || !context.mounted) return;
  final bytes = result.bytesPerSecond;
  if (bytes == null) return;
  // Never rounded down to zero: that would lift the limit somebody just set.
  final kb = bytes <= 0 ? 0 : (bytes / 1024).ceil();
  final label = kb == 0 ? 'cleared' : withUnit(kb, 'KB/s');
  await runDelugeAction(
    context,
    ref,
    action: (c) => isDownload
        ? c.setSpeedLimits([torrent.hash], downloadKibPerSec: kb)
        : c.setSpeedLimits([torrent.hash], uploadKibPerSec: kb),
    successMessage: isDownload
        ? 'Download limit set to $label'
        : 'Upload limit set to $label',
    failureMessage: isDownload
        ? 'Could not set the download limit'
        : 'Could not set the upload limit',
    invalidate: delugeReadAfterWrite,
  );
}
