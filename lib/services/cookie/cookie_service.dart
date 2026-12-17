import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import '../../core/utils/platform_utils.dart';
import '../core/logging_service.dart';

class CookieService {
  String? _cachedWebViewPath;

  bool _isLoggedIn = false;
  DateTime? _lastLoginTime;
  DateTime? _lastStatusCheck;
  Future<void>? _initFuture;
  Future<void>? _statusCheckInFlight;
  static const Duration _statusCacheTtl = Duration(seconds: 3);

  Future<void> init() {
    return _initFuture ??= _checkLoginStatus(force: true);
  }

  Future<void> _checkLoginStatus({bool force = false}) {
    if (!force &&
        _lastStatusCheck != null &&
        DateTime.now().difference(_lastStatusCheck!) < _statusCacheTtl) {
      return Future<void>.value();
    }
    final existing = _statusCheckInFlight;
    if (existing != null) return existing;

    final future = _checkLoginStatusImpl();
    _statusCheckInFlight = future;
    future.whenComplete(() {
      if (identical(_statusCheckInFlight, future)) {
        _statusCheckInFlight = null;
      }
    });
    return future;
  }

  Future<void> _checkLoginStatusImpl() async {
    if (PlatformUtils.isMobile) {
      // On mobile, check if we have YouTube cookies
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri('https://youtube.com'),
      );

      _isLoggedIn = cookies.any(
        (cookie) =>
            cookie.name == 'LOGIN_INFO' ||
            cookie.name == 'SID' ||
            cookie.name == 'HSID',
      );

      if (_isLoggedIn) {
        _lastLoginTime = DateTime.now();
      } else {
        _lastLoginTime = null;
      }
    } else {
      final userDataPath = await webViewPath;
      if (userDataPath != null) {
        // WebView2 on Windows stores cookies in Default/Network/Cookies or similar.
        // Use async I/O and short-circuit on the first entry (dir.list().isEmpty)
        // instead of blocking the UI isolate with dir.listSync() across hundreds
        // of Chromium profile files.
        final dir = Directory(userDataPath);
        if (await dir.exists() && !(await dir.list(followLinks: false).isEmpty)) {
          _isLoggedIn = true;
          _lastLoginTime = (await dir.stat()).modified;
        } else {
          _isLoggedIn = false;
          _lastLoginTime = null;
        }
      } else {
        _isLoggedIn = false;
        _lastLoginTime = null;
      }
    }
    _lastStatusCheck = DateTime.now();
  }

  Future<bool> get isLoggedIn async {
    await _checkLoginStatus();
    return _isLoggedIn;
  }

  Future<DateTime?> get lastLoginTime async {
    if (_lastLoginTime == null) await _checkLoginStatus();
    return _lastLoginTime;
  }

  Future<String?> get webViewPath async {
    if (_cachedWebViewPath != null) return _cachedWebViewPath;

    try {
      final dir = await getApplicationSupportDirectory();
      // Use a consistent path for the cookies file
      // We want a directory for the WebView user data, not just a file
      final userDataDir = Directory(p.join(dir.path, 'webview_cookies'));
      if (!await userDataDir.exists()) {
        await userDataDir.create(recursive: true);
      }
      _cachedWebViewPath = userDataDir.path;
      return _cachedWebViewPath;
    } catch (e) {
      LoggingService().error(
        'Error getting WebView cookies path: $e',
        component: 'CookieService',
        error: e,
      );
      return null;
    }
  }

  Future<String?> get userAgent async {
    // Return a default user agent or one cached from webview
    // For now hardcode a modern one similar to what we'd want
    //
    // H7: callers MUST NOT apply this UA when cookies-from-browser (or a
    // WebView profile) is the active auth source — a mismatched Chrome UA
    // plus Edge/browser cookies can make YouTube reject the session.
    // YtdlpService skips --user-agent in that case.
    return 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  }

  Future<String?> get cookieFilePath async {
    final dir = await getApplicationSupportDirectory();
    final cookieFile = File(p.join(dir.path, 'cookies.txt'));
    return await cookieFile.exists() ? cookieFile.path : null;
  }

  Future<void> clearCookies() async {
    if (PlatformUtils.isMobile) {
      await CookieManager.instance().deleteAllCookies();
    } else {
      final path = await webViewPath;
      if (path != null) {
        final dir = Directory(path);
        if (await dir.exists()) {
          try {
            await dir.delete(recursive: true);
          } catch (e) {
            LoggingService().error(
              'Error clearing cookies: $e',
              component: 'CookieService',
              error: e,
            );
          }
        }
      }
    }
    _isLoggedIn = false;
    _lastLoginTime = null;
    _lastStatusCheck = null;
  }
}
