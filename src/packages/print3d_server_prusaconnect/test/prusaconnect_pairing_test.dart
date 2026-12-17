import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show RestCancelToken;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_prusaconnect/print3d_server_prusaconnect.dart';
import 'package:test/test.dart';

// Shapes recorded from Prusa Connect 0.1.0-beta.4, codes replaced.
const Map<String, Object> _requested = {
  'device_code': 'device-code-not-a-real-one-1a2b',
  'user_code': 'MRVK-DHHT',
  'verification_uri': 'http://printer.local:8080/pair',
  'verification_uri_complete': 'http://printer.local:8080/pair?code=MRVK-DHHT',
  'expires_in': 600,
  'interval': 5,
};

const Map<String, Object> _collected = {
  'id': 'DwSoAZK1OwqSuYLGR7A0hr',
  'name': '3D Print Cost Calculator',
  'subject': 'user:operator',
  'created_at': '2026-12-17T12:09:58.64345445Z',
  'expires_at': '2027-03-17T12:09:58.64345445Z',
  'scopes': ['read'],
  'origin': 'app_pairing',
  'token': 'pcl_not-a-real-token-5f6e',
  'access_token': 'eyJ.not-a-real-jwt.pcl_not-a-real-token-5f6e',
};

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

http.Response _problem(String code) => _json({
  'code': 'core.auth/$code',
  'title': code,
  'status': 400,
  'retryable': code == 'APP_PAIRING_PENDING',
}, 400);

PrusaConnectPairingRequest _request({
  Duration expiresIn = const Duration(minutes: 10),
}) => PrusaConnectPairingRequest(
  deviceCode: 'device-code-not-a-real-one-1a2b',
  userCode: 'MRVK-DHHT',
  verificationUri: Uri.parse('http://printer.local:8080/pair'),
  expiresAt: DateTime.now().add(expiresIn),
  interval: Duration.zero,
);

void main() {
  PrusaConnectPairing pairingWith(
    Future<http.Response> Function(http.Request request) answer,
  ) {
    final pairing = PrusaConnectPairing(
      Uri.parse('http://printer.local:8080'),
      httpClient: MockClient(answer),
      slowDownStep: const Duration(milliseconds: 1),
    );
    addTearDown(pairing.close);
    return pairing;
  }

  test('request sends app name and scopes without credential', () async {
    late http.Request sent;
    final pairing = pairingWith((request) async {
      sent = request;
      return _json(_requested);
    });
    final request = await pairing.request(
      '3D Print Cost Calculator',
      scopes: {PrusaConnectScope.read, PrusaConnectScope.operate},
    );
    expect(sent.method, 'POST');
    expect(sent.url.path, '/api/v1/auth/app-pairings');
    expect(sent.headers, isNot(contains('authorization')));
    expect(jsonDecode(sent.body), {
      'app_name': '3D Print Cost Calculator',
      'scopes': ['read', 'operate'],
    });
    expect(request.userCode, 'MRVK-DHHT');
    expect(
      request.verificationUriComplete,
      Uri.parse('http://printer.local:8080/pair?code=MRVK-DHHT'),
    );
    expect(request.interval, const Duration(seconds: 5));
    expect(
      request.expiresAt.difference(DateTime.now()).inMinutes,
      inInclusiveRange(9, 10),
    );
    expect(request.toString(), isNot(contains(request.deviceCode)));
  });

  test('waits while pending or too fast, then collects the token', () async {
    final answers = [
      _problem('APP_PAIRING_PENDING'),
      _problem('APP_PAIRING_SLOW_DOWN'),
      _json(_collected),
    ];
    final bodies = <Object?>[];
    final pairing = pairingWith((request) async {
      bodies.add(jsonDecode(request.body));
      return answers.removeAt(0);
    });
    final credential = await pairing.waitForApproval(_request());
    expect(bodies, everyElement({'device_code': _request().deviceCode}));
    expect(bodies, hasLength(3));
    expect(credential.token, 'pcl_not-a-real-token-5f6e');
    expect(credential.accessToken, startsWith('eyJ.'));
    expect(credential.name, '3D Print Cost Calculator');
    expect(credential.scopes, {PrusaConnectScope.read});
    expect(
      credential.expiresAt,
      DateTime.utc(2027, 3, 17, 12, 9, 58, 643, 454),
    );
    expect(credential.toString(), isNot(contains('pcl_')));
  });

  for (final (code, kind) in [
    ('APP_PAIRING_DENIED', PrintServerErrorKind.forbidden),
    ('APP_PAIRING_EXPIRED', PrintServerErrorKind.timeout),
    ('APP_PAIRING_UNKNOWN', PrintServerErrorKind.notFound),
  ]) {
    test('$code ends the wait with ${kind.name}', () async {
      final pairing = pairingWith((_) async => _problem(code));
      await expectLater(
        pairing.waitForApproval(_request()),
        throwsPrintServerException(kind),
      );
    });
  }

  test('stops polling when the request expires', () async {
    var polls = 0;
    final pairing = pairingWith((_) async {
      polls++;
      return _problem('APP_PAIRING_PENDING');
    });
    await expectLater(
      pairing.waitForApproval(_request(expiresIn: Duration.zero)),
      throwsPrintServerException(PrintServerErrorKind.timeout),
    );
    expect(polls, 1);
  });

  test('a cancel token ends the wait', () async {
    final token = RestCancelToken();
    final pairing = pairingWith((_) async {
      token.cancel();
      return _problem('APP_PAIRING_PENDING');
    });
    await expectLater(
      pairing.waitForApproval(_request(), cancelToken: token),
      throwsPrintServerException(PrintServerErrorKind.unreachable),
    );
  });

  test('a server error is a server failure', () async {
    final pairing = pairingWith((_) async => _json({'code': 'x'}, 500));
    await expectLater(
      pairing.waitForApproval(_request()),
      throwsPrintServerException(PrintServerErrorKind.server),
    );
  });

  test('the collected token works with the client', () async {
    final headers = <String?>[];
    final client = PrusaConnectClient(
      ServerConnection(
        id: 'farm',
        type: PrintServerType.prusaConnect,
        name: 'Farm',
        baseUri: Uri.parse('http://printer.local:8080'),
        authKind: PrintServerAuthKind.apiKey,
      ),
      const PrintServerCredentials(token: 'pcl_not-a-real-token-5f6e'),
      httpClient: MockClient((request) async {
        headers.add(request.headers['authorization']);
        return _json({'principal': 'user:operator', 'version': '0.1.0'});
      }),
    );
    addTearDown(client.close);
    await client.testConnection();
    expect(headers, everyElement('Bearer pcl_not-a-real-token-5f6e'));
  });
}
