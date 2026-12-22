import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';

const String gmailReadonlyScope =
    'https://www.googleapis.com/auth/gmail.readonly';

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

    if (isConfigured) {
      await _ensureInitialized();
      final attempt = GoogleSignIn.instance.attemptLightweightAuthentication();
      if (attempt != null) {
        try {
          _account = await attempt;
        } catch (_) {
          _account = null;
        }
      }
      if (_account != null) {
        return GmailAccountInfo(
          email: _account!.email.trim().toLowerCase(),
          displayName: _account!.displayName,
        );
      }
    }
    return GmailAccountInfo(email: savedEmail);
  }

  @override
  Future<GmailAccountInfo> connect() async {
    await _ensureInitialized();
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
    if (_account == null) {
      final attempt = GoogleSignIn.instance.attemptLightweightAuthentication();
      if (attempt != null) {
        try {
          _account = await attempt;
        } catch (_) {}
      }
    }
    if (_account == null && promptIfNecessary) {
      _account = await GoogleSignIn.instance.authenticate(
        scopeHint: const [gmailReadonlyScope],
      );
    }
    if (_account == null) return null;

    return _account!.authorizationClient.authorizationHeaders(
      const [gmailReadonlyScope],
      promptIfNecessary: promptIfNecessary,
    );
  }
}
