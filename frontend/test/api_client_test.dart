// Unit tests for ApiClient, Bearer token injection, 401 auto-refresh, and error parsing.

import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/network/api_exception.dart';
import 'package:srisurart_pos/data/storage/token_storage.dart';
import 'package:srisurart_pos/domain/models/auth_models.dart';

class InMemoryTokenStorage implements TokenStorage {
  String? accessToken;
  String? refreshToken;
  String? deviceToken;
  AuthUser? user;

  @override
  Future<String?> getAccessToken() async => accessToken;
  @override
  Future<void> setAccessToken(String? token) async => accessToken = token;

  @override
  Future<String?> getRefreshToken() async => refreshToken;
  @override
  Future<void> setRefreshToken(String? token) async => refreshToken = token;

  @override
  Future<String?> getDeviceToken() async => deviceToken;
  @override
  Future<void> setDeviceToken(String? token) async => deviceToken = token;

  @override
  Future<AuthUser?> getUser() async => user;
  @override
  Future<void> setUser(AuthUser? u) async => user = u;

  @override
  Future<void> clearAuthTokens() async {
    accessToken = null;
    refreshToken = null;
    user = null;
  }

  @override
  Future<void> clearAll() async {
    accessToken = null;
    refreshToken = null;
    deviceToken = null;
    user = null;
  }
}

void main() {
  late InMemoryTokenStorage tokenStorage;

  setUp(() {
    tokenStorage = InMemoryTokenStorage();
  });

  test('injects Authorization: Bearer <token> when authenticated', () async {
    tokenStorage.accessToken = 'valid-jwt-token';

    final mockClient = MockClient((req) async {
      expect(req.headers['authorization'], 'Bearer valid-jwt-token');
      expect(req.headers['content-type'], 'application/json');
      return http.Response(jsonEncode({'status': 'success', 'data': {'foo': 'bar'}}), 200);
    });

    final client = ApiClient(
      baseUrl: 'http://example.com',
      httpClient: mockClient,
      tokenStorage: tokenStorage,
    );

    final res = await client.get('/test');
    expect(res, {'foo': 'bar'});
  });

  test('does not inject Authorization header when skipAuth is true', () async {
    tokenStorage.accessToken = 'valid-jwt-token';

    final mockClient = MockClient((req) async {
      expect(req.headers.containsKey('authorization'), isFalse);
      return http.Response(jsonEncode({'status': 'success', 'data': 'ok'}), 200);
    });

    final client = ApiClient(
      baseUrl: 'http://example.com',
      httpClient: mockClient,
      tokenStorage: tokenStorage,
    );

    final res = await client.get('/public', skipAuth: true);
    expect(res, 'ok');
  });

  test('handles 401 by refreshing token and retrying request successfully', () async {
    tokenStorage.accessToken = 'expired-token';
    tokenStorage.refreshToken = 'good-refresh-token';

    int callCount = 0;

    final mockClient = MockClient((req) async {
      // 1. Initial request with expired token -> 401
      if (req.url.path == '/protected' && req.headers['authorization'] == 'Bearer expired-token') {
        callCount++;
        return http.Response(jsonEncode({'statusCode': 401, 'message': 'Token expired'}), 401);
      }

      // 2. Refresh endpoint call
      if (req.url.path == '/api/v1/auth/refresh') {
        final body = jsonDecode(req.body);
        expect(body['refreshToken'], 'good-refresh-token');
        return http.Response(
          jsonEncode({
            'accessToken': 'new-fresh-token',
            'refreshToken': 'new-refresh-token',
          }),
          200,
        );
      }

      // 3. Retried request with new fresh token -> 200
      if (req.url.path == '/protected' && req.headers['authorization'] == 'Bearer new-fresh-token') {
        callCount++;
        return http.Response(jsonEncode({'status': 'success', 'data': {'secret': 42}}), 200);
      }

      return http.Response('Not Found', 404);
    });

    final client = ApiClient(
      baseUrl: 'http://example.com',
      httpClient: mockClient,
      tokenStorage: tokenStorage,
    );

    final res = await client.get('/protected');
    expect(res, {'secret': 42});
    expect(callCount, 2);
    expect(tokenStorage.accessToken, 'new-fresh-token');
    expect(tokenStorage.refreshToken, 'new-refresh-token');
  });

  // #400: on web the access token is memory-only, so a reload starts with the
  // refresh token alone. The first call goes out without a Bearer, the server's
  // guard answers 401, and the client refreshes and retries.
  test('after a reload (refresh token only) the first call refreshes and succeeds', () async {
    tokenStorage.accessToken = null;
    tokenStorage.refreshToken = 'good-refresh-token';

    final mockClient = MockClient((req) async {
      if (req.url.path == '/api/v1/auth/refresh') {
        return http.Response(
          jsonEncode({'accessToken': 'fresh', 'refreshToken': 'rotated'}),
          200,
        );
      }
      if (req.headers['authorization'] == 'Bearer fresh') {
        return http.Response(jsonEncode({'status': 'success', 'data': 'ok'}), 200);
      }
      expect(req.headers.containsKey('authorization'), isFalse);
      return http.Response(jsonEncode({'statusCode': 401, 'message': 'Missing'}), 401);
    });

    final client = ApiClient(
      baseUrl: 'http://example.com',
      httpClient: mockClient,
      tokenStorage: tokenStorage,
    );

    expect(await client.get('/protected'), 'ok');
    expect(tokenStorage.accessToken, 'fresh');
  });

  // #558: a session signed for a device whose device token is gone from this
  // browser is ended at the next refresh, without asking the server (which
  // would keep refreshing it as that till).
  group('device token lost mid-session (#558)', () {
    String jwt(Map<String, Object?> claims) =>
        'h.${base64Url.encode(utf8.encode(jsonEncode(claims))).replaceAll('=', '')}.s';

    test('a device-bound refresh token with no device token ends the session', () async {
      tokenStorage.accessToken = 'expired';
      tokenStorage.refreshToken = jwt({'did': 'dv1', 'tid': 't1'});
      tokenStorage.deviceToken = null;
      var refreshCalls = 0;
      var expired = 0;
      final client = ApiClient(
        baseUrl: 'http://example.com',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/auth/refresh')) refreshCalls++;
          return http.Response(jsonEncode({'statusCode': 401, 'message': 'x'}), 401);
        }),
        tokenStorage: tokenStorage,
      )..onSessionExpired = () => expired++;

      await expectLater(client.get('/protected'), throwsA(isA<ApiException>()));
      expect(refreshCalls, 0);
      expect(expired, 1);
      expect(tokenStorage.refreshToken, isNull);
    });

    test('a device-bound refresh token with its device token refreshes as before', () async {
      tokenStorage.accessToken = 'expired';
      tokenStorage.refreshToken = jwt({'did': 'dv1', 'tid': 't1'});
      tokenStorage.deviceToken = 'device-token';
      final client = ApiClient(
        baseUrl: 'http://example.com',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/auth/refresh')) {
            return http.Response(jsonEncode({'accessToken': 'fresh', 'refreshToken': 'r2'}), 200);
          }
          if (req.headers['authorization'] == 'Bearer fresh') {
            return http.Response(jsonEncode({'status': 'success', 'data': 'ok'}), 200);
          }
          return http.Response(jsonEncode({'statusCode': 401, 'message': 'x'}), 401);
        }),
        tokenStorage: tokenStorage,
      );

      expect(await client.get('/protected'), 'ok');
    });

    test('a session made without a device token is not ended for lacking one', () async {
      tokenStorage.accessToken = 'expired';
      tokenStorage.refreshToken = jwt({'tid': 't1'});
      tokenStorage.deviceToken = null;
      final client = ApiClient(
        baseUrl: 'http://example.com',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/auth/refresh')) {
            return http.Response(jsonEncode({'accessToken': 'fresh', 'refreshToken': 'r2'}), 200);
          }
          if (req.headers['authorization'] == 'Bearer fresh') {
            return http.Response(jsonEncode({'status': 'success', 'data': 'ok'}), 200);
          }
          return http.Response(jsonEncode({'statusCode': 401, 'message': 'x'}), 401);
        }),
        tokenStorage: tokenStorage,
      );

      expect(await client.get('/protected'), 'ok');
    });
  });

  test('handles 429 RATE_LIMITED with Retry-After header', () async {
    final mockClient = MockClient((req) async {
      final body = jsonEncode({
        'status': 'error',
        'error': {
          'code': 'RATE_LIMITED',
          'message': 'ระบบกำลังทำงานหนัก กรุณารอสักครู่',
        },
      });
      return http.Response.bytes(
        utf8.encode(body),
        429,
        headers: {
          'retry-after': '45',
          'content-type': 'application/json; charset=utf-8',
        },
      );
    });

    final client = ApiClient(
      baseUrl: 'http://example.com',
      httpClient: mockClient,
      tokenStorage: tokenStorage,
    );

    try {
      await client.get('/heavy-load');
      fail('Expected ApiException');
    } on ApiException catch (e) {
      expect(e.statusCode, 429);
      expect(e.code, 'RATE_LIMITED');
      expect(e.retryAfterSeconds, 45);
      expect(e.thaiMessage, 'ระบบกำลังทำงานหนัก กรุณารอสักครู่');
    }
  });

  test('parses structured backend error envelope', () async {
    final mockClient = MockClient((req) async {
      final body = jsonEncode({
        'status': 'error',
        'error': {
          'code': 'INSUFFICIENT_STOCK',
          'message': 'สต็อกไม่พอ:\nผ้าเบรกหน้า: สต็อก 0 แต่ต้องการ 1',
          'details': {'productId': 'p1', 'requested': 1, 'stock': 0},
        },
      });
      return http.Response.bytes(
        utf8.encode(body),
        409,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    final client = ApiClient(
      baseUrl: 'http://example.com',
      httpClient: mockClient,
      tokenStorage: tokenStorage,
    );

    try {
      await client.post('/sales', body: {'items': []});
      fail('Expected ApiException');
    } on ApiException catch (e) {
      expect(e.statusCode, 409);
      expect(e.code, 'INSUFFICIENT_STOCK');
      expect(e.serverMessage, contains('สต็อกไม่พอ'));
      expect(e.details['productId'], 'p1');
      expect(e.thaiMessage, 'สต็อกไม่พอ:\nผ้าเบรกหน้า: สต็อก 0 แต่ต้องการ 1');
    }
  });

  test('five concurrent reads on an expired token cause ONE refresh', () async {
    // #54 AC1. Every screen is a FutureBuilder fed from initState, so a tab
    // opened after the access token expired fires several reads at once. Without
    // the single-flight lock each one refreshes, and the server's refresh-token
    // rotation means the last winner invalidates the tokens the other four are
    // still holding: five reads, one usable session, four spurious logouts.
    tokenStorage.accessToken = 'expired';
    tokenStorage.refreshToken = 'refresh-1';

    var refreshCalls = 0;
    var refreshInFlight = 0;
    final client = ApiClient(
      baseUrl: 'http://server.test',
      tokenStorage: tokenStorage,
      httpClient: MockClient((req) async {
        if (req.url.path.endsWith('/auth/refresh')) {
          refreshCalls++;
          refreshInFlight++;
          // Yield, so a second refresh started concurrently would overlap this
          // one and be visible rather than racing past.
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(refreshInFlight, 1, reason: 'refreshes must not overlap');
          refreshInFlight--;
          return http.Response(
            jsonEncode({'accessToken': 'fresh', 'refreshToken': 'refresh-2'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        final auth = req.headers['Authorization'];
        if (auth != 'Bearer fresh') {
          return http.Response(
            jsonEncode({
              'status': 'error',
              'error': {'code': 'UNAUTHENTICATED', 'message': 'token expired'},
            }),
            401,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({'status': 'success', 'data': []}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    final results = await Future.wait([
      for (var i = 0; i < 5; i++) client.get('/api/v1/products'),
    ]);

    expect(results, hasLength(5));
    expect(refreshCalls, 1, reason: 'the single-flight lock is the whole point');
    expect(tokenStorage.accessToken, 'fresh');
  });

  test('a refused refresh ends the session and says nothing to the counter', () async {
    // #54 AC3. The 04:00 case: the refresh token has aged out, so there is no
    // way back but a fresh login. What must NOT happen is an error dialog about
    // token lifetimes on a counter screen.
    tokenStorage.accessToken = 'expired';
    tokenStorage.refreshToken = 'refresh-too-old';

    var expired = 0;
    final client = ApiClient(
      baseUrl: 'http://server.test',
      tokenStorage: tokenStorage,
      httpClient: MockClient((req) async {
        if (req.url.path.endsWith('/auth/refresh')) {
          return http.Response(
            jsonEncode({
              'status': 'error',
              'error': {'code': 'UNAUTHENTICATED', 'message': 'refresh expired'},
            }),
            401,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({
            'status': 'error',
            'error': {'code': 'UNAUTHENTICATED', 'message': 'token expired'},
          }),
          401,
          headers: {'content-type': 'application/json'},
        );
      }),
    )..onSessionExpired = () => expired++;

    await expectLater(
      () => client.get('/api/v1/products'),
      throwsA(isA<ApiException>()),
    );

    expect(expired, 1, reason: 'the hook is what puts the app back on login');
    expect(tokenStorage.accessToken, isNull);
    expect(tokenStorage.refreshToken, isNull);
  });

  test('a stale refusal never signs out a session logged in after it', () async {
    // Logout → re-login while an old request's refresh is still on the wire:
    // the server refuses the OLD refresh token, but the stored one is now the
    // new session's. Clearing it would throw the new person back to login.
    tokenStorage.accessToken = 'old-access';
    tokenStorage.refreshToken = 'old-refresh';
    var expired = 0;
    late final ApiClient client;
    client = ApiClient(
      baseUrl: 'http://server.test',
      tokenStorage: tokenStorage,
      httpClient: MockClient((req) async {
        if (req.url.path.endsWith('/auth/refresh')) {
          // The counter logs out and the next person logs in meanwhile
          // (AuthRepository starts a session before storing its tokens).
          client.beginSession();
          tokenStorage.accessToken = 'new-access';
          tokenStorage.refreshToken = 'new-refresh';
          return http.Response(
            jsonEncode({
              'status': 'error',
              'error': {'code': 'UNAUTHENTICATED', 'message': 'refresh revoked'},
            }),
            401,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({
            'status': 'error',
            'error': {'code': 'UNAUTHENTICATED', 'message': 'token expired'},
          }),
          401,
          headers: {'content-type': 'application/json'},
        );
      }),
    )..onSessionExpired = () => expired++;

    await expectLater(
      () => client.get('/api/v1/products'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
    );
    expect(expired, 0);
    expect(tokenStorage.accessToken, 'new-access');
    expect(tokenStorage.refreshToken, 'new-refresh');
  });

  http.Response unauthenticated() => http.Response(
        jsonEncode({
          'status': 'error',
          'error': {'code': 'UNAUTHENTICATED', 'message': 'token expired'},
        }),
        401,
        headers: {'content-type': 'application/json'},
      );

  test('a stale refresh that SUCCEEDS after a re-login never replaces the new '
      'session, and the old request is not resent as the new person', () async {
    tokenStorage.accessToken = 'old-access';
    tokenStorage.refreshToken = 'old-refresh';
    final sentWith = <String?>[];
    var expired = 0;
    late final ApiClient client;
    client = ApiClient(
      baseUrl: 'http://server.test',
      tokenStorage: tokenStorage,
      httpClient: MockClient((req) async {
        if (req.url.path.endsWith('/auth/refresh')) {
          expect(jsonDecode(req.body)['refreshToken'], 'old-refresh');
          client.beginSession(); // logout -> next person logs in
          tokenStorage.accessToken = 'new-access';
          tokenStorage.refreshToken = 'new-refresh';
          return http.Response(
            jsonEncode({
              'status': 'success',
              'data': {
                'accessToken': 'old-person-access-2',
                'refreshToken': 'old-person-refresh-2',
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        sentWith.add(req.headers['Authorization']);
        return unauthenticated();
      }),
    )..onSessionExpired = () => expired++;

    await expectLater(
      () => client.get('/api/v1/products'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
    );
    expect(tokenStorage.accessToken, 'new-access');
    expect(tokenStorage.refreshToken, 'new-refresh');
    expect(sentWith, ['Bearer old-access'],
        reason: 'never resent under the new identity');
    expect(expired, 0);
  });

  test('a 401 for a request sent before a re-login is not retried with the '
      "new person's token", () async {
    tokenStorage.accessToken = 'old-access';
    tokenStorage.refreshToken = 'old-refresh';
    final sentWith = <String?>[];
    var refreshes = 0;
    late final ApiClient client;
    client = ApiClient(
      baseUrl: 'http://server.test',
      tokenStorage: tokenStorage,
      httpClient: MockClient((req) async {
        if (req.url.path.endsWith('/auth/refresh')) {
          refreshes++;
          return http.Response('{}', 500);
        }
        sentWith.add(req.headers['Authorization']);
        if (sentWith.length == 1) {
          client.beginSession(); // logout -> next person logs in mid-flight
          tokenStorage.accessToken = 'new-access';
          tokenStorage.refreshToken = 'new-refresh';
        }
        return unauthenticated();
      }),
    );

    await expectLater(
      () => client.post('/api/v1/sales', body: {'x': 1}),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
    );
    expect(sentWith, ['Bearer old-access']);
    expect(refreshes, 0);
    expect(tokenStorage.refreshToken, 'new-refresh');
  });

  test('a refusal that lands after a deliberate logout is not an expiry', () async {
    // The logout already ended that session; firing onSessionExpired would
    // replace "signed out" with "expired" and keep ?from=. The request is on
    // the wire when the counter logs out, so the refresh would then find NO
    // refresh token at all — "nothing stored" equals "nothing stored", which
    // a token comparison cannot tell apart from a real expiry.
    tokenStorage.accessToken = 'old-access';
    tokenStorage.refreshToken = 'old-refresh';
    var expired = 0;
    late final ApiClient client;
    client = ApiClient(
      baseUrl: 'http://server.test',
      tokenStorage: tokenStorage,
      httpClient: MockClient((req) async {
        if (!req.url.path.endsWith('/auth/refresh')) {
          client.beginSession(); // AuthRepository.logout, mid-request
          await tokenStorage.clearAuthTokens();
        }
        return unauthenticated();
      }),
    )..onSessionExpired = () => expired++;

    await expectLater(
      () => client.get('/api/v1/products'),
      throwsA(isA<ApiException>()),
    );
    expect(expired, 0);
  });

  group('a login landing while a request reads its token (#536 review)', () {
    late _HookedTokenStorage storage;
    late ApiClient client;
    late List<String?> sent;

    void build(Future<http.Response> Function(http.Request) handler) {
      storage = _HookedTokenStorage()
        ..accessToken = 'old-access'
        ..refreshToken = 'old-refresh';
      sent = [];
      client = ApiClient(
        baseUrl: 'http://server.test',
        tokenStorage: storage,
        httpClient: MockClient((req) async {
          if (!req.url.path.endsWith('/auth/refresh')) {
            sent.add(req.headers['Authorization']);
          }
          return handler(req);
        }),
      );
    }

    // What AuthRepository does on logout -> next login, landing inside the
    // n-th access-token read.
    void reLoginOnRead(int n) {
      storage.onRead = (count) {
        if (count != n) return;
        client.beginSession();
        storage.accessToken = 'new-access';
        storage.refreshToken = 'new-refresh';
      };
    }

    test('first send: the request never leaves with the new person\'s token', () async {
      build((_) async => http.Response('{"status":"success","data":{}}', 200));
      // Read 1 is the "sent with" snapshot; read 2 is the header build.
      reLoginOnRead(2);
      await expectLater(
        () => client.post('/api/v1/sales', body: {'x': 1}),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(sent, isEmpty);
      expect(storage.accessToken, 'new-access');
    });

    test('retry after a refresh: never resent with the new person\'s token', () async {
      build((req) async {
        if (req.url.path.endsWith('/auth/refresh')) {
          return http.Response(
            jsonEncode({
              'status': 'success',
              'data': {'accessToken': 'old-access-2', 'refreshToken': 'old-refresh-2'},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({
            'status': 'error',
            'error': {'code': 'UNAUTHENTICATED', 'message': 'token expired'},
          }),
          401,
          headers: {'content-type': 'application/json'},
        );
      });
      // 1 snapshot, 2 first send, 3 "did someone refresh?", 4 the retry's
      // header build — the login lands inside that one.
      reLoginOnRead(4);
      await expectLater(
        () => client.post('/api/v1/sales', body: {'x': 1}),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(sent, ['Bearer old-access']);
      expect(storage.accessToken, 'new-access');
    });
  });

  group('#161 a refresh whose fate is unknown keeps the session', () {
    const connectionSentence = 'เกิดข้อผิดพลาดในการเชื่อมต่อกับเซิร์ฟเวอร์';

    http.Response json(Object body, int status, {Map<String, String>? headers}) =>
        http.Response.bytes(utf8.encode(jsonEncode(body)), status,
            headers: {'content-type': 'application/json; charset=utf-8', ...?headers});

    http.Response unauthenticated() => json({
          'status': 'error',
          'error': {'code': 'UNAUTHENTICATED', 'message': 'token expired'},
        }, 401);

    /// A client whose API answers 401 to anything but `Bearer fresh`, and whose
    /// `/auth/refresh` is [refresh]. Counts refreshes and session expiries.
    ({ApiClient client, int Function() refreshes, int Function() expiries}) build(
      Future<http.Response> Function(http.Request req) refresh,
    ) {
      tokenStorage.accessToken = 'expired';
      tokenStorage.refreshToken = 'refresh-1';
      var refreshes = 0;
      var expiries = 0;
      final client = ApiClient(
        baseUrl: 'http://server.test',
        tokenStorage: tokenStorage,
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/auth/refresh')) {
            refreshes++;
            return refresh(req);
          }
          if (req.headers['Authorization'] != 'Bearer fresh') return unauthenticated();
          return json({'status': 'success', 'data': {'ok': true}}, 200);
        }),
      )..onSessionExpired = () => expiries++;
      return (client: client, refreshes: () => refreshes, expiries: () => expiries);
    }

    void expectSessionKept(int expiries) {
      expect(expiries, 0, reason: 'nothing refused the refresh token');
      expect(tokenStorage.accessToken, 'expired');
      expect(tokenStorage.refreshToken, 'refresh-1');
    }

    test('socket failure: the transport error reaches the caller, tokens kept', () async {
      final t = build((_) async => throw http.ClientException('Connection reset'));

      await expectLater(t.client.get('/api/v1/products'), throwsA(isA<http.ClientException>()));
      expectSessionKept(t.expiries());
    });

    test('timeout: the TimeoutException reaches the caller, tokens kept', () async {
      final t = build((_) async => throw TimeoutException('refresh'));

      await expectLater(t.client.get('/api/v1/products'), throwsA(isA<TimeoutException>()));
      expectSessionKept(t.expiries());
    });

    for (final status in [500, 502, 504]) {
      test('$status from refresh: a non-verdict connection error, tokens kept', () async {
        final t = build((_) async => http.Response('<html>Bad Gateway</html>', status));

        await expectLater(
          t.client.get('/api/v1/products'),
          throwsA(isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', status)
              .having((e) => e.thaiMessage, 'thaiMessage', connectionSentence)),
        );
        expectSessionKept(t.expiries());
      });
    }

    test('429 from refresh: RATE_LIMITED with Retry-After, tokens kept', () async {
      final t = build((_) async => json({
            'status': 'error',
            'error': {'code': 'RATE_LIMITED', 'message': 'Too many requests'},
          }, 429, headers: {'retry-after': '30'}));

      await expectLater(
        t.client.get('/api/v1/products'),
        throwsA(isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 429)
            .having((e) => e.retryAfterSeconds, 'retryAfterSeconds', 30)
            .having((e) => e.thaiMessage, 'thaiMessage', 'ระบบกำลังทำงานหนัก กรุณารอสักครู่')),
      );
      expectSessionKept(t.expiries());
    });

    test('a 200 the client cannot read is not a refusal', () async {
      final t = build((_) async => http.Response('<html>captive portal</html>', 200));

      await expectLater(t.client.get('/api/v1/products'), throwsA(isA<http.ClientException>()));
      expectSessionKept(t.expiries());
    });

    test('401 from refresh ends the session', () async {
      final t = build((_) async => json({
            'status': 'error',
            'error': {'code': 'UNAUTHENTICATED', 'message': 'Device is retired'},
          }, 401));

      await expectLater(
        t.client.get('/api/v1/products'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(t.expiries(), 1);
      expect(tokenStorage.accessToken, isNull);
      expect(tokenStorage.refreshToken, isNull);
    });

    test('403 from refresh (suspended shop) ends the session', () async {
      final t = build((_) async => json({
            'status': 'error',
            'error': {'code': 'TENANT_SUSPENDED', 'message': 'ร้านนี้ถูกระงับการใช้งาน'},
          }, 403));

      await expectLater(t.client.get('/api/v1/products'), throwsA(isA<ApiException>()));
      expect(t.expiries(), 1);
      expect(tokenStorage.accessToken, isNull);
      expect(tokenStorage.refreshToken, isNull);
    });

    test('the real server\'s enveloped refresh reply refreshes (not a sign-out)', () async {
      // `EnvelopeInterceptor` wraps /auth/refresh like every route. Parsing it
      // flat threw inside the old catch-all, which then cleared the tokens: every
      // successful refresh against the real server signed the cashier out.
      final t = build((_) async => json({
            'status': 'success',
            'data': {'accessToken': 'fresh', 'refreshToken': 'refresh-2'},
          }, 200));

      expect(await t.client.get('/api/v1/products'), {'ok': true});
      expect(t.expiries(), 0);
      expect(tokenStorage.accessToken, 'fresh');
      expect(tokenStorage.refreshToken, 'refresh-2');
    });

    test('a lost reply after the server rotated: the kept token refreshes on retry', () async {
      // ADR-0009: the server reissues a new jti with the same exp and keeps no
      // denylist, so the old refresh token is still accepted. Model that.
      var drop = true;
      final t = build((req) async {
        expect(jsonDecode(req.body)['refreshToken'], 'refresh-1');
        if (drop) {
          drop = false;
          throw http.ClientException('reply lost');
        }
        return json({
          'status': 'success',
          'data': {'accessToken': 'fresh', 'refreshToken': 'refresh-2'},
        }, 200);
      });

      await expectLater(t.client.get('/api/v1/products'), throwsA(isA<http.ClientException>()));
      expect(await t.client.get('/api/v1/products'), {'ok': true});
      expect(t.refreshes(), 2);
      expect(t.expiries(), 0);
      expect(tokenStorage.refreshToken, 'refresh-2');
    });

    test('concurrent callers share one failed refresh and all see the same error', () async {
      final gate = Completer<void>();
      final t = build((_) async {
        await gate.future;
        return http.Response('Bad Gateway', 502);
      });

      final calls = [
        for (var i = 0; i < 5; i++)
          t.client.get('/api/v1/products').then<Object?>((v) => v, onError: (Object e) => e),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      gate.complete();
      final results = await Future.wait(calls);

      expect(t.refreshes(), 1);
      for (final r in results) {
        expect(r, isA<ApiException>().having((e) => e.statusCode, 'statusCode', 502));
      }
      expectSessionKept(t.expiries());
    });

    test('concurrent callers share one refused refresh: one expiry, all 401', () async {
      final gate = Completer<void>();
      final t = build((_) async {
        await gate.future;
        return unauthenticated();
      });

      final calls = [
        for (var i = 0; i < 5; i++)
          t.client.get('/api/v1/products').then<Object?>((v) => v, onError: (Object e) => e),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      gate.complete();
      final results = await Future.wait(calls);

      expect(t.refreshes(), 1);
      expect(t.expiries(), 1, reason: 'one refusal, one trip to the login form');
      for (final r in results) {
        expect(r, isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401));
      }
    });

    test('a 401 that lands after another caller refreshed retries without refreshing', () async {
      tokenStorage.accessToken = 'expired';
      tokenStorage.refreshToken = 'refresh-1';
      var refreshes = 0;
      final slow = Completer<void>();
      final client = ApiClient(
        baseUrl: 'http://server.test',
        tokenStorage: tokenStorage,
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/auth/refresh')) {
            refreshes++;
            return json({
              'status': 'success',
              'data': {'accessToken': 'fresh', 'refreshToken': 'refresh-$refreshes'},
            }, 200);
          }
          if (req.url.path.endsWith('/slow') && req.headers['Authorization'] == 'Bearer expired') {
            await slow.future;
          }
          if (req.headers['Authorization'] != 'Bearer fresh') return unauthenticated();
          return json({'status': 'success', 'data': req.url.path}, 200);
        }),
      );

      final slowCall = client.get('/slow');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(await client.get('/fast'), '/fast');
      slow.complete();
      expect(await slowCall, '/slow');
      expect(refreshes, 1);
    });
  });

  group('#183 request timeout', () {
    /// A response that never arrives — the hung socket the timeout exists for.
    Future<http.Response> hang() => Completer<http.Response>().future;

    const short = Duration(milliseconds: 200);

    test('a GET that hangs fails as a transport error after readTimeout, not an ApiException', () async {
      final client = ApiClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient((_) => hang()),
        readTimeout: short,
      );

      await expectLater(
        client.get('/api/v1/products'),
        throwsA(allOf(isA<ApiTimeoutException>(), isA<http.ClientException>(), isNot(isA<ApiException>()))),
      );
    });

    test('reads and writes have separate timeouts', () async {
      final client = ApiClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          return http.Response(jsonEncode({'status': 'success', 'data': {'ok': true}}), 201);
        }),
        readTimeout: short,
        writeTimeout: const Duration(seconds: 5),
      );

      await expectLater(client.get('/api/v1/products'), throwsA(isA<http.ClientException>()));
      expect(await client.post('/api/v1/sales', body: {}), {'ok': true});
    });

    test('defaults: 15 s for reads, 40 s for writes', () {
      final client = ApiClient(baseUrl: 'http://server.test', httpClient: MockClient((_) => hang()));
      expect(client.readTimeout, const Duration(seconds: 15));
      expect(client.writeTimeout, const Duration(seconds: 40));
    });

    test('a timed-out POST is sent once — never retried by the client', () async {
      var sends = 0;
      final client = ApiClient(
        baseUrl: 'http://server.test',
        tokenStorage: tokenStorage..accessToken = 'a'..refreshToken = 'r',
        httpClient: MockClient((_) {
          sends++;
          return hang();
        }),
        writeTimeout: short,
      );

      await expectLater(
        client.post('/api/v1/sales', body: {}, headers: {'Idempotency-Key': 'k'}),
        throwsA(isA<http.ClientException>()),
      );
      expect(sends, 1);
    });

    test('a timeout on /auth/refresh keeps both tokens, and uses readTimeout (#161)', () async {
      tokenStorage.accessToken = 'expired';
      tokenStorage.refreshToken = 'refresh-1';
      var expiries = 0;
      final client = ApiClient(
        baseUrl: 'http://server.test',
        tokenStorage: tokenStorage,
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/auth/refresh')) return hang();
          return http.Response(
            jsonEncode({'status': 'error', 'error': {'code': 'UNAUTHENTICATED', 'message': 'expired'}}),
            401,
          );
        }),
        readTimeout: short,
        // A write timeout the test would never outlive: the refresh must not use it.
        writeTimeout: const Duration(minutes: 5),
      )..onSessionExpired = () => expiries++;

      await expectLater(client.post('/api/v1/sales', body: {}), throwsA(isA<ApiTimeoutException>()));
      expect(expiries, 0);
      expect(tokenStorage.accessToken, 'expired');
      expect(tokenStorage.refreshToken, 'refresh-1');
    });

    test('two requests waiting on one hung refresh both fail; the next call refreshes afresh', () async {
      tokenStorage.accessToken = 'expired';
      tokenStorage.refreshToken = 'refresh-1';
      var expiries = 0;
      var refreshes = 0;
      final client = ApiClient(
        baseUrl: 'http://server.test',
        tokenStorage: tokenStorage,
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/auth/refresh')) {
            refreshes++;
            if (refreshes == 1) return hang();
            return http.Response(
              jsonEncode({'status': 'success', 'data': {'accessToken': 'fresh', 'refreshToken': 'refresh-2'}}),
              200,
            );
          }
          if (req.headers['Authorization'] == 'Bearer fresh') {
            return http.Response(jsonEncode({'status': 'success', 'data': {'ok': true}}), 200);
          }
          return http.Response(
            jsonEncode({'status': 'error', 'error': {'code': 'UNAUTHENTICATED', 'message': 'expired'}}),
            401,
          );
        }),
        readTimeout: short,
      )..onSessionExpired = () => expiries++;

      final a = client.get('/api/v1/products');
      final b = client.get('/api/v1/customers');
      await Future.wait([
        expectLater(a, throwsA(isA<ApiTimeoutException>())),
        expectLater(b, throwsA(isA<ApiTimeoutException>())),
      ]);
      expect(refreshes, 1, reason: 'B must wait on A\'s refresh, not start its own');
      expect(expiries, 0);
      expect(tokenStorage.accessToken, 'expired');
      expect(tokenStorage.refreshToken, 'refresh-1');

      expect(await client.get('/api/v1/products'), {'ok': true});
      expect(refreshes, 2, reason: 'the timed-out refresh must not stay cached');
    });
  });

  group('#200 AbortableRequest on timeout', () {
    const short = Duration(milliseconds: 200);

    test('after timeout the underlying request is aborted (#200)', () async {
      final abortedCompleter = Completer<void>();
      var isAbortable = false;

      final client = ApiClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient.streaming((req, bodyStream) async {
          if (req case http.Abortable(:final abortTrigger?)) {
            isAbortable = true;
            unawaited(abortTrigger.then((_) {
              if (!abortedCompleter.isCompleted) {
                abortedCompleter.complete();
              }
            }));
          }
          return Completer<http.StreamedResponse>().future;
        }),
        readTimeout: short,
      );

      await expectLater(
        client.get('/api/v1/products'),
        throwsA(allOf(
          isA<ApiTimeoutException>(),
          isA<http.ClientException>(),
          isNot(isA<ApiException>()),
        )),
      );

      expect(isAbortable, isTrue, reason: 'Request must be an AbortableRequest');
      await expectLater(
        abortedCompleter.future.timeout(const Duration(seconds: 1)),
        completes,
        reason: 'abortTrigger must complete when the request times out',
      );
    });

    test('when client completes with RequestAbortedException, ApiTimeoutException still surfaces (#200)', () async {
      final aborted = Completer<void>();
      final client = ApiClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient.streaming((req, bodyStream) async {
          final completer = Completer<http.StreamedResponse>();
          if (req case http.Abortable(:final abortTrigger?)) {
            unawaited(abortTrigger.then((_) {
              if (!aborted.isCompleted) aborted.complete();
              completer.completeError(http.RequestAbortedException(req.url));
            }));
          }
          return completer.future;
        }),
        readTimeout: short,
      );

      await expectLater(
        client.get('/api/v1/products'),
        throwsA(allOf(
          isA<ApiTimeoutException>(),
          isA<http.ClientException>(),
          isNot(isA<ApiException>()),
        )),
      );
      await expectLater(
        aborted.future.timeout(const Duration(seconds: 1)),
        completes,
        reason: 'abortTrigger must have been triggered',
      );
    });

    test('a successful request does not trigger abort (#200)', () async {
      var aborted = false;
      final client = ApiClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient.streaming((req, bodyStream) async {
          if (req case http.Abortable(:final abortTrigger?)) {
            unawaited(abortTrigger.then((_) => aborted = true));
          }
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'status': 'success', 'data': {'ok': true}}))),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
        readTimeout: const Duration(seconds: 5),
      );

      final result = await client.get('/api/v1/products');
      expect(result, {'ok': true});
      expect(aborted, isFalse);
    });

    test('a 401 retry creates a new AbortableRequest with its own abortTrigger (#200)', () async {
      tokenStorage.accessToken = 'expired';
      tokenStorage.refreshToken = 'good-refresh-token';

      final abortTriggers = <Future<void>>[];
      var callCount = 0;

      final client = ApiClient(
        baseUrl: 'http://server.test',
        tokenStorage: tokenStorage,
        httpClient: MockClient.streaming((req, bodyStream) async {
          if (req.url.path.endsWith('/auth/refresh')) {
            return http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode({
                'status': 'success',
                'data': {'accessToken': 'new-token', 'refreshToken': 'new-refresh'},
              }))),
              200,
              headers: {'content-type': 'application/json'},
            );
          }

          if (req case http.Abortable(:final abortTrigger?)) {
            abortTriggers.add(abortTrigger);
          }

          callCount++;
          if (callCount == 1) {
            return http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode({'statusCode': 401, 'message': 'Token expired'}))),
              401,
              headers: {'content-type': 'application/json'},
            );
          }

          // Second request hangs and times out
          return Completer<http.StreamedResponse>().future;
        }),
        readTimeout: short,
      );

      await expectLater(
        client.get('/api/v1/products'),
        throwsA(isA<ApiTimeoutException>()),
      );

      expect(callCount, 2);
      expect(abortTriggers.length, 2);
      expect(abortTriggers[0], isNot(same(abortTriggers[1])), reason: 'Retry must have its own abortTrigger');

      // The first request (401) was not aborted because it completed normally
      var firstAborted = false;
      unawaited(abortTriggers[0].then((_) => firstAborted = true));

      // The second request (hung) was aborted on timeout
      final secondAborted = Completer<void>();
      unawaited(abortTriggers[1].then((_) => secondAborted.complete()));

      await expectLater(secondAborted.future.timeout(const Duration(seconds: 1)), completes);
      expect(firstAborted, isFalse);
    });
  });

  // nginx answers for itself when the API does not: an HTML page, not our JSON.
  for (final (status, sentence) in [
    (502, 'เกิดข้อผิดพลาดในการเชื่อมต่อกับเซิร์ฟเวอร์'),
    (504, 'เกิดข้อผิดพลาดในการเชื่อมต่อกับเซิร์ฟเวอร์'),
    (429, 'ระบบกำลังทำงานหนัก กรุณารอสักครู่'),
    (413, 'เกิดข้อผิดพลาด (UNKNOWN_ERROR)'),
  ]) {
    test('$status with an HTML page: the status is kept, the page is not shown',
        () async {
      final client = ApiClient(
        baseUrl: 'http://example.com',
        httpClient: MockClient((_) async => http.Response(
            '<html>\r\n<head><title>$status</title></head></html>', status,
            headers: {'content-type': 'text/html'})),
        tokenStorage: tokenStorage,
      );
      final e = await client.post('/api/v1/sales').then<Object?>(
          (_) => null, onError: (Object e) => e);
      expect(e, isA<ApiException>().having((e) => e.statusCode, 'status', status));
      e as ApiException;
      expect(e.thaiMessage, sentence);
      expect(posExceptionFromApi(e, keepServerTextOn5xx: true).message, sentence);
      expect('$e', isNot(contains('<html>')));
    });
  }

  group('raw bytes (product images, backup zip)', () {
    test('sendBytes sends the bytes unencoded under its own Content-Type, with auth and extra headers',
        () async {
      tokenStorage.accessToken = 'valid-jwt-token';
      late http.Request seen;
      final client = ApiClient(
        baseUrl: 'http://example.com',
        httpClient: MockClient((req) async {
          seen = req;
          return http.Response(
              jsonEncode({'status': 'success', 'data': {'id': 'p1'}}), 200);
        }),
        tokenStorage: tokenStorage,
      );
      final bytes = [0xFF, 0xD8, 0xFF, 0x00, 0x01];
      final res = await client.sendBytes('PUT', '/api/v1/products/p1/image', bytes,
          contentType: 'image/jpeg', headers: {'Idempotency-Key': 'k1'});
      expect(res, {'id': 'p1'});
      expect(seen.method, 'PUT');
      expect(seen.bodyBytes, bytes);
      expect(seen.headers['content-type'], 'image/jpeg');
      expect(seen.headers['authorization'], 'Bearer valid-jwt-token');
      expect(seen.headers['idempotency-key'], 'k1');
    });

    test('sendBytes: a refusal is an ApiException like any write', () async {
      final client = ApiClient(
        baseUrl: 'http://example.com',
        httpClient: MockClient((req) async => http.Response(
            jsonEncode({
              'status': 'error',
              'error': {'code': 'PRODUCT_IMAGE_TOO_LARGE', 'message': 'big'}
            }),
            413)),
        tokenStorage: tokenStorage,
      );
      await expectLater(
        client.sendBytes('PUT', '/x', [1], contentType: 'image/png'),
        throwsA(isA<ApiException>()
            .having((e) => e.statusCode, 'status', 413)
            .having((e) => e.code, 'code', 'PRODUCT_IMAGE_TOO_LARGE')),
      );
    });

    test('getBytes returns the 2xx body as bytes and throws ApiException otherwise',
        () async {
      final client = ApiClient(
        baseUrl: 'http://example.com',
        httpClient: MockClient((req) async => req.url.path == '/ok'
            ? http.Response.bytes([0x50, 0x4B, 3, 4], 200)
            : http.Response(
                jsonEncode({'code': 'NOT_FOUND', 'message': 'gone'}), 404)),
        tokenStorage: tokenStorage,
      );
      expect(await client.getBytes('/ok'), [0x50, 0x4B, 3, 4]);
      await expectLater(client.getBytes('/gone'),
          throwsA(isA<ApiException>().having((e) => e.statusCode, 's', 404)));
    });
  });
}

/// Runs [onRead] inside every access-token read, before it returns — the
/// window an `await getAccessToken()` leaves open.
class _HookedTokenStorage extends InMemoryTokenStorage {
  void Function(int count)? onRead;
  int _reads = 0;

  @override
  Future<String?> getAccessToken() async {
    _reads++;
    await Future<void>.delayed(Duration.zero);
    onRead?.call(_reads);
    return accessToken;
  }
}
