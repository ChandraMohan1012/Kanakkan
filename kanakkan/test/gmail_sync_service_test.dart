import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kanakkan/data/local/app_database.dart';
import 'package:kanakkan/data/local/daos/ledger_dao.dart';
import 'package:kanakkan/email/gmail_auth_service.dart';
import 'package:kanakkan/email/gmail_sync_service.dart';

class _InMemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> data = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      data[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

class _FakeAuth implements GmailAuthClient {
  _FakeAuth(this.email);
  final String email;

  @override
  bool get isConfigured => true;

  @override
  Future<GmailAccountInfo> connect() async => GmailAccountInfo(email: email);

  @override
  Future<GmailAccountInfo?> currentAccount() async =>
      GmailAccountInfo(email: email);

  @override
  Future<void> disconnect() async {}

  @override
  Future<Map<String, String>?> getAuthorizationHeaders({
    bool promptIfNecessary = false,
  }) async {
    expect(promptIfNecessary, isFalse);
    return const {'Authorization': 'Bearer tok'};
  }
}

void main() {
  test('silent Gmail grant must match the saved mailbox', () async {
    Future<bool> check(int code, String email) => matchesGmailProfile(
      const {'Authorization': 'Bearer test'}, 'bank@example.com',
      client: MockClient((request) async {
        expect(request.url.path, '/gmail/v1/users/me/profile');
        expect(request.url.queryParameters['fields'], 'emailAddress');
        return http.Response(jsonEncode({'emailAddress': email}), code);
      }),
    );
    expect(await check(200, 'BANK@example.com'), isTrue);
    expect(await check(200, 'other@example.com'), isFalse);
    expect(await check(401, 'bank@example.com'), isFalse);
    await expectLater(check(503, ''), throwsStateError);
  });

  test('a list of two messages takes one multipart detail request', () async {
    var requests = 0;
    final client = MockClient((req) async {
      requests++;
      if (req.url.path.endsWith('/messages')) {
        return http.Response('{"messages":[{"id":"a"},{"id":"b"}]}', 200);
      }
      expect(req.method, 'POST');
      expect(req.url.path, '/batch/gmail/v1');
      expect(req.body, contains('/messages/a?format=full'));
      expect(req.body, contains('/messages/b?format=full'));
      final body = ['a', 'b'].map((id) =>
          '--reply\r\nContent-Type: application/http\r\n\r\n'
          'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n'
          '{"id":"$id","payload":{"headers":[]},"snippet":"Hello"}\r\n').join();
      return http.Response('$body--reply--\r\n', 200, headers: {
        'content-type': 'multipart/mixed; boundary=reply',
      });
    });
    final service = GmailSyncService(authClient: _FakeAuth('a@example.com'), httpClient: client);
    final result = await service.fetchBankAlertEmailsPaged();
    expect(result.messages.map((m) => m.id), ['a', 'b']);
    expect(result.failedCount, 0);
    expect(requests, 2);
  });

  late AppDatabase db;
  late LedgerDao dao;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = LedgerDao(db);
    await dao.completeOnboarding(
      userName: 'Test User',
      cashBalancePaise: 0,
      banks: const [
        BankSetupInput(
          name: 'HDFC Bank',
          last4: '1234',
          balancePaise: 50000,
        ),
      ],
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('OAuth requires non-empty serverClientId before connect', () async {
    final unconfigured = GoogleSignInGmailAuthClient(serverClientId: '');
    expect(unconfigured.isConfigured, isFalse);
    await expectLater(unconfigured.connect(), throwsStateError);
  });

  test('follows nextPageToken, retries 429, and keeps watermark intact on partial failure',
      () async {
    final storage = _InMemorySecureStorage();
    var msg2Attempts = 0;

    final body1 = base64Url.encode(
      utf8.encode(
        'Rs. 50.00 debited from A/c **1234 at Tea on 21-12-2026 at 10:30 AM. UPI Ref 100000000001.',
      ),
    );
    final body2 = base64Url.encode(
      utf8.encode(
        'Rs. 60.00 debited from A/c **1234 at Bus on 21-12-2026 at 10:30 AM. UPI Ref 100000000002.',
      ),
    );

    final mockHttp = MockClient((req) async {
      if (req.url.path.endsWith('/messages')) {
        final pt = req.url.queryParameters['pageToken'];
        if (pt == null || pt.isEmpty) {
          return http.Response(
            jsonEncode({
              'messages': [
                {'id': 'm1'}
              ],
              'nextPageToken': 'page2',
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'messages': [
              {'id': 'm2'}
            ]
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/messages/m1')) {
        return http.Response(
          jsonEncode({
            'id': 'm1',
            'internalDate': '1797831000000',
            'payload': {
              'mimeType': 'text/plain',
              'headers': [
                {'name': 'From', 'value': 'alerts@hdfcbank.net'},
                {'name': 'Subject', 'value': 'Alert'},
                {
                  'name': 'Authentication-Results',
                  'value': 'mx.google.com; dmarc=pass header.from=hdfcbank.net',
                },
              ],
              'body': {'data': body1},
            },
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/messages/m2')) {
        msg2Attempts++;
        if (msg2Attempts == 1) {
          return http.Response('Rate limited', 429);
        }
        return http.Response(
          jsonEncode({
            'id': 'm2',
            'internalDate': '1797831060000',
            'payload': {
              'mimeType': 'text/plain',
              'headers': [
                {'name': 'From', 'value': 'alerts@hdfcbank.net'},
                {'name': 'Subject', 'value': 'Alert'},
                {
                  'name': 'Authentication-Results',
                  'value': 'mx.google.com; dmarc=pass header.from=hdfcbank.net',
                },
              ],
              'body': {'data': body2},
            },
          }),
          200,
        );
      }
      return http.Response('Not found', 404);
    });

    final service = GmailSyncService(
      authClient: _FakeAuth('user1@gmail.com'),
      httpClient: mockHttp,
      secureStorage: storage,
      clock: () => DateTime.utc(2026, 12, 22, 10, 0),
      delayFn: (_) async {},
    );

    // Disabled by default until explicit opt-in
    await expectLater(
      service.syncToLedger(
        dao: dao,
        kanakkanUserId: 'user-a',
        minTrackingAt: DateTime.utc(2026, 12, 20),
      ),
      throwsStateError,
    );

    // Dry-run preview works without opt-in and does NOT mutate ledger or checkpoint
    final preview = await service.syncToLedger(
      dao: dao,
      kanakkanUserId: 'user-a',
      minTrackingAt: DateTime.utc(2026, 12, 20),
      dryRun: true,
    );
    expect(preview.importedCount, 2);
    final keyA = GmailSyncService.cursorKeyForAccount(
      kanakkanUserId: 'user-a',
      gmailEmail: 'user1@gmail.com',
    );
    expect(storage.data[keyA], isNull);
    expect(
      (await dao.watchAccounts().first)
          .firstWhere((a) => a.name == 'HDFC Bank')
          .balancePaise,
      50000,
    );

    // Enable opt-in and run live sync
    await service.setAutoImportEnabled(
      kanakkanUserId: 'user-a',
      gmailEmail: 'user1@gmail.com',
      enabled: true,
    );
    final summary = await service.syncToLedger(
      dao: dao,
      kanakkanUserId: 'user-a',
      minTrackingAt: DateTime.utc(2026, 12, 20),
    );
    expect(summary.fetchedCount, 2);
    expect(summary.importedCount, 2);
    expect(summary.failedCount, 0);
    expect(summary.isComplete, isTrue);

    final keyB = GmailSyncService.cursorKeyForAccount(
      kanakkanUserId: 'user-a',
      gmailEmail: 'user2@gmail.com',
    );
    expect(keyA, isNot(equals(keyB)));
    expect(storage.data[keyA], isNotNull);
    expect(storage.data[keyB], isNull);
  });

  test('does not advance cursor on individual message failure and throws on 401',
      () async {
    final storage = _InMemorySecureStorage();
    final mockFailItem = MockClient((req) async {
      if (req.url.path.endsWith('/messages')) {
        return http.Response(
          jsonEncode({
            'messages': [
              {'id': 'bad-1'}
            ]
          }),
          200,
        );
      }
      return http.Response('Server error', 500);
    });

    final svc1 = GmailSyncService(
      authClient: _FakeAuth('user1@gmail.com'),
      httpClient: mockFailItem,
      secureStorage: storage,
      delayFn: (_) async {},
    );

    final partial = await svc1.syncToLedger(
      dao: dao,
      kanakkanUserId: 'user-a',
      minTrackingAt: DateTime.utc(2026, 12, 20),
      requireOptIn: false,
    );
    expect(partial.failedCount, 1);
    expect(partial.isComplete, isFalse);
    expect(storage.data, isEmpty);

    final mock401 = MockClient((_) async => http.Response('Unauthorized', 401));
    final svc2 = GmailSyncService(
      authClient: _FakeAuth('user1@gmail.com'),
      httpClient: mock401,
      secureStorage: storage,
      delayFn: (_) async {},
    );
    await expectLater(
      svc2.syncToLedger(
        dao: dao,
        kanakkanUserId: 'user-a',
        requireOptIn: false,
      ),
      throwsA(isA<GmailAuthException>()),
    );
  });
}
