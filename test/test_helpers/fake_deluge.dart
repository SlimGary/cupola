import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'package:cupola/core/network/redirect_guard.dart';
import 'package:cupola/features/deluge/data/deluge_client.dart';

/// One call the Web UI received.
typedef DelugeCall = ({String method, List<Object?> params, String? cookie});

/// Deluge's Web UI as [DelugeClient] meets it: JSON-RPC at `/json`, HTTP 200
/// for every answer, a password, an hour-long session, and a daemon behind it
/// that may not be connected.
///
/// The session rules are the server's own (seen on Deluge 2.2.0), so a client
/// that forgot to sign in, or sent no cookie, gets the refusal it would get
/// there. What a method answers is up to the test: [on] sets it.
class FakeDeluge implements HttpClientAdapter {
  FakeDeluge({this.password = 'deluge', this.daemonConnected = true});

  final String password;

  /// Whether the Web UI has its daemon. Without one it knows no `core.*`, and
  /// once it has lost the one it had it answers none of them at all.
  bool daemonConnected;

  /// Whether `deluged` is up for `web.connect` to reach.
  bool daemonRunning = true;

  bool _hadDaemon = false;

  /// `web.get_hosts`: id, address, port, user.
  List<List<Object?>> hosts = [
    ['h1', '127.0.0.1', 58846, 'localclient'],
  ];

  /// `web.get_host_status` by host id.
  Map<String, String> hostStatus = {};

  final List<DelugeCall> calls = [];
  final Map<String, Object? Function(List<Object?> params)> _answers = {};
  int _sessions = 0;
  String? _session;

  /// What was asked for, without the client's looks at whether the daemon is
  /// there: how many depends on how long the test took.
  List<String> get methods => [
    for (final call in calls)
      if (call.method != 'web.connected') call.method,
  ];

  /// The calls after signing in: what the app asked for.
  Iterable<DelugeCall> of(String method) =>
      calls.where((call) => call.method == method);

  /// What [method] answers: a value, or a [DelugeRefusal].
  void on(String method, Object? Function(List<Object?> params) answer) =>
      _answers[method] = answer;

  /// `deluged` stops: the Web UI loses it, and stays apart from it when it is
  /// back.
  void stopDaemon() => daemonConnected = daemonRunning = false;

  /// Ends the session, as an hour without a call does.
  void expireSession() => _session = null;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final chunks = await requestStream!.toList();
    final body =
        jsonDecode(utf8.decode(chunks.expand((c) => c).toList())) as Map;
    final method = body['method'] as String;
    final params = (body['params'] as List).cast<Object?>();
    final cookie = options.headers['cookie'] as String?;
    calls.add((method: method, params: params, cookie: cookie));

    final headers = <String, List<String>>{
      Headers.contentTypeHeader: [Headers.jsonContentType],
    };
    Object? answer;
    if (method == 'auth.login') {
      answer = params.single == password;
      if (answer == true) {
        _session = 's${++_sessions}';
        headers['set-cookie'] = [
          '_session_id=$_session; Expires=Fri, 01 Jan 2100 00:00:00 GMT; '
              'Path=/json',
        ];
      }
    } else if (_session == null ||
        !(cookie?.contains('_session_id=$_session') ?? false)) {
      answer = const DelugeRefusal(1, 'Not authenticated');
    } else if (method == 'web.connected') {
      answer = daemonConnected;
    } else if (method == 'web.get_hosts') {
      answer = hosts;
    } else if (method == 'web.get_host_status') {
      answer = [params.single, hostStatus[params.single] ?? 'Offline', ''];
    } else if (method == 'web.connect') {
      if (_answers['web.connect'] case final refused?) {
        answer = refused(params);
      } else {
        daemonConnected = daemonRunning;
        answer = daemonRunning ? <Object?>[] : null;
      }
    } else if (!daemonConnected && _hadDaemon) {
      throw DioException.receiveTimeout(
        timeout: const Duration(seconds: 15),
        requestOptions: options,
      );
    } else if (!daemonConnected || !_answers.containsKey(method)) {
      answer = const DelugeRefusal(2, 'Unknown method');
    } else {
      _hadDaemon = true;
      answer = _answers[method]!(params);
    }
    return ResponseBody.fromString(
      jsonEncode({
        'result': answer is DelugeRefusal ? null : answer,
        'error': answer is DelugeRefusal
            ? {'message': answer.message, 'code': answer.code}
            : null,
        'id': body['id'],
      }),
      200,
      headers: headers,
    );
  }

  /// A client over this server, with the redirect and status contract the real
  /// transport runs under.
  DelugeClient client({String? withPassword}) => DelugeClient(
    url: 'http://nas.local:8112',
    password: withPassword ?? password,
    dio: Dio(
      BaseOptions(
        baseUrl: 'http://nas.local:8112',
        followRedirects: false,
        validateStatus: allowRedirectStatus,
      ),
    )..httpClientAdapter = this,
  );
}

/// An `error` object where a result would be.
class DelugeRefusal {
  const DelugeRefusal(this.code, this.message);

  /// How the Web UI prints an exception raised by the daemon.
  factory DelugeRefusal.daemon(String type, String message) => DelugeRefusal(
    4,
    'Failure: [Failure instance: Traceback (failure with no frames): '
    "<class 'deluge.error.$type'>: $message\n]",
  );

  final int code;
  final String message;
}
