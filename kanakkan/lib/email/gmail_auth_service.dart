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
  }) : _storage = secureStorage ?? const FlutterSecureStorage();

  static const _emailStorageKey = 'kanakkan_gmail_connected_email';

  final FlutterSecureStorage _storage;
  final String? serverClientId;

  bool _initialized = false;
  GoogleSignInAccount? _account;

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    await GoogleSignIn.instance.initialize(serverClientId: serverClientId);
    _initialized = true;
  }

  @override
  Future<GmailAccountInfo?> currentAccount() async {
    if (_account != null) {
      return GmailAccountInfo(
        email: _account!.email,
        displayName: _account!.displayName,
      );
    }
    final savedEmail = await _storage.read(key: _emailStorageKey);
    if (savedEmail == null || savedEmail.trim().isEmpty) {
      return null;
    }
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
        email: _account!.email,
        displayName: _account!.displayName,
      );
    }
    return GmailAccountInfo(email: savedEmail.trim());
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
    await _storage.write(key: _emailStorageKey, value: account.email);
    return GmailAccountInfo(
      email: account.email,
      displayName: account.displayName,
    );
  }

  @override
  Future<void> disconnect() async {
    await _ensureInitialized();
    _account = null;
    await _storage.delete(key: _emailStorageKey);
    try {
      await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }

  @override
  Future<Map<String, String>?> getAuthorizationHeaders({
    bool promptIfNecessary = false,
  }) async {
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
