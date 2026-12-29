import 'package:cupola/core/network/connection_failure.dart';
import 'package:cupola/features/settings/domain/service_not_configured.dart';

/// Implemented by failures that can say the service read the request and turned
/// it down.
///
/// An HTTP status says so for most services. One that answers every request
/// with a 200 and puts its refusal in the body (Deluge) leaves nothing for the
/// classification to read, and a refusal it cannot read passes for a write
/// nobody confirmed.
abstract interface class HasServiceRefusal {
  bool get refusedByService;
}

/// Whether [error] is the service's own refusal ([HasServiceRefusal]): nothing
/// was carried out, and the same request gets the same answer.
bool isServiceRefusal(Object error) => switch (unwrapFailure(error)) {
  HasServiceRefusal(:final refusedByService) => refusedByService,
  _ => false,
};

/// Whether a write that failed with [error] may nonetheless have been carried
/// out: the request was sent and nothing readable came back (a timeout after
/// the connection was made, a reply that broke off, a 5xx). A request that
/// certainly never arrived (refused, unresolved, not set up, refused by the
/// key or the address) changed nothing.
///
/// The services take no idempotency key, so before such a write is offered
/// again the app reads what the server holds.
bool writeMayHaveLanded(Object error) {
  if (unwrapFailure(error) is ServiceNotConfigured) return false;
  if (isServiceRefusal(error)) return false;
  return switch (classifyConnectionFailure(error)) {
    ServiceFailureReason.timeout ||
    ServiceFailureReason.serverError ||
    ServiceFailureReason.invalidResponse ||
    ServiceFailureReason.unknown => true,
    _ => false,
  };
}
