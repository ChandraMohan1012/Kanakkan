import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';

const String gmailReadonlyScope =
    'https://www.googleapis.com/auth/gmail.readonly';

class GmailSignInCancelledException implements Exception {
  final String message;
  const GmailSignInCancelledException([this.message = 'Sign-in cancelled']);
  @override
  String toString() => message;
}

class GmailAccountInfo {
  final String email;
  final String? displayName;

  const GmailAccountInfo({
    required this.email,
    this.displayName,
  });
}

abstract class GmailAuthClient {
  bool get isConfigured;
  Future<GmailAccountInfo?> currentAccount();
  Future<GmailAccountInfo> connect();
  Future<void> disconnect();
  Future<Map<String, String>?> getAuthorizationHeaders({
    bool promptIfNecessary = false,
  });
}

class GoogleSignInGmailAuthClient implements GmailAuthClient {
  GoogleSignInGmailAuthClient({
    FlutterSecureStorage? secureStorage,
    this.serverClientId,
  }) : _storage = secureStorage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(resetOnError: false),
            );

  static const _emailStorageKey = 'kanakkan_gmail_connected_email';

  final FlutterSecureStorage _storage;
  final String? serverClientId;

  bool _initialized = false;
  GoogleSignInAccount? _account;

  @override
  bool get isConfigured => (serverClientId ?? '').trim().isNotEmpty;

  void _requireConfigured() {
    if (!isConfigured) {
      throw StateError(
        'Google OAuth is not configured. Rebuild with --dart-define=GOOGLE_WEB_CLIENT_ID=<web-client-id>.',
      );
    }
  }

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    _requireConfigured();
    await GoogleSignIn.instance.initialize(
      serverClientId: serverClientId!.trim(),
    );
    _initialized = true;
  }

  Future<String?> _safeReadEmail() async {
    try {
      final raw = await _storage.read(key: _emailStorageKey);
      final trimmed = raw?.trim().toLowerCase();
      return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    } catch (_) {
      return null;
    }
  }

  Future<void> _safeWriteEmail(String email) async {
    try {
      await _storage.write(
        key: _emailStorageKey,
        value: email.trim().toLowerCase(),
      );
    } catch (_) {}
  }

  @override
  Future<GmailAccountInfo?> currentAccount() async {
    if (_account != null) {
      return GmailAccountInfo(
        email: _account!.email.trim().toLowerCase(),
        displayName: _account!.displayName,
      );
    }
    final savedEmail = await _safeReadEmail();
    if (savedEmail == null) return null;

    // Display cached identity only. Restore credentials when sync needs them.
    return GmailAccountInfo(email: savedEmail);
  }

  @override
  Future<GmailAccountInfo> connect() async {
    await _ensureInitialized();
    try {
      final account = await GoogleSignIn.instance.authenticate(
        scopeHint: const [gmailReadonlyScope],
      );
      await account.authorizationClient.authorizeScopes(
        const [gmailReadonlyScope],
      );
      _account = account;
      final normalizedEmail = account.email.trim().toLowerCase();
      await _safeWriteEmail(normalizedEmail);
      return GmailAccountInfo(
        email: normalizedEmail,
        displayName: account.displayName,
      );
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled ||
          e.code == GoogleSignInExceptionCode.interrupted) {
        throw const GmailSignInCancelledException('Sign-in cancelled');
      }
      rethrow;
    }
  }

  @override
  Future<void> disconnect() async {
    _account = null;
    try {
      await _storage.delete(key: _emailStorageKey);
    } catch (_) {}
    if (_initialized) {
      try {
        await GoogleSignIn.instance.signOut();
      } catch (_) {}
    }
  }

  @override
  Future<Map<String, String>?> getAuthorizationHeaders({
    bool promptIfNecessary = false,
  }) async {
    if (!isConfigured) {
      if (promptIfNecessary) _requireConfigured();
      return null;
    }
    await _ensureInitialized();
    final expected = _account?.email.trim().toLowerCase() ?? await _safeReadEmail();
    if (expected == null) return null;
    if (_account == null && !promptIfNecessary) {
      // Never invoke the native account chooser on launch or resume.
      final headers = await GoogleSignIn.instance.authorizationClient
          .authorizationHeaders(const [gmailReadonlyScope], promptIfNecessary: false);
      if (headers == null) return null;
      // An unbound grant may belong to another Google account on this device.
      if (!await matchesGmailProfile(headers, expected) || await _safeReadEmail() != expected) {
        return null;
      }
      return headers;
    }
    if (_account == null) {
      final selected = await GoogleSignIn.instance.authenticate(
        scopeHint: const [gmailReadonlyScope],
      );
      if (selected.email.trim().toLowerCase() != expected) return null;
      _account = selected;
    }
    return _account!.authorizationClient.authorizationHeaders(
      const [gmailReadonlyScope],
      promptIfNecessary: promptIfNecessary,
    );
  }
}

/// Check an unbound grant before fetching any mailbox content.
Future<bool> matchesGmailProfile(Map<String, String> headers, String expected,
    {http.Client? client}) async {
  final uri = Uri.https('gmail.googleapis.com', '/gmail/v1/users/me/profile', {'fields': 'emailAddress'});
  final response = await (client == null
      ? http.get(uri, headers: headers)
      : client.get(uri, headers: headers)).timeout(const Duration(seconds: 12));
  if (response.statusCode == 401 || response.statusCode == 403) return false;
  if (response.statusCode != 200) throw StateError('Gmail temporarily unavailable');
  final profile = jsonDecode(response.body) as Map<String, dynamic>;
  final email = profile['emailAddress'] as String?;
  return expected.isNotEmpty && email?.trim().toLowerCase() == expected;
}
