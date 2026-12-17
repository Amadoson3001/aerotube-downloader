class UrlSanitizer {
  static const Set<String> _sensitiveHeaders = {
    'authorization',
    'cookie',
    'set-cookie',
    'x-api-key',
    'x-auth-token',
    'x-access-token',
    'x-csrf-token',
    // YouTube / Google-specific headers that carry identifying tokens (M4).
    'x-youtube-identity-token',
    'x-goog-api-key',
    'x-goog-authuser',
    'x-goog-visitor-id',
  };

  /// Header-name prefixes whose values should always be redacted even if the
  /// exact name isn't in [_sensitiveHeaders] (covers rotating variants like
  /// `x-youtube-*`, `x-goog-*`).
  static const List<String> _sensitiveHeaderPrefixes = [
    'x-youtube-',
    'x-goog-',
  ];

  // Precompiled regexes — avoids compiling 54+ RegExps per log call.
  static final RegExp _urlPattern = RegExp(
    r'https?://[^\s<>"{}|\\^`\[\]]+',
    caseSensitive: false,
  );

  static final RegExp _bearerPattern = RegExp(
    r'\bBearer\s+[^\s,;]+',
    caseSensitive: false,
  );

  // Longest alternatives first so `access_token` matches before `token`, etc.
  static const String _sensitiveParamsAlternation =
      'access_token|refresh_token|credentials|signature|timestamp|password|'
      'cookies|session|api_key|cookie|secret|apikey|bearer|token|oauth|nonce|'
      'auth|pass|hash|ssid|key|pwd|sid|sig';

  static final RegExp _sensitiveKeyValuePattern = RegExp(
    '((?:$_sensitiveParamsAlternation)\\s*[:=])\\s*[^\\s&,;]*',
    caseSensitive: false,
  );

  static final RegExp _sensitiveFragmentPattern = RegExp(
    '(?:$_sensitiveParamsAlternation)[:=]',
    caseSensitive: false,
  );

  static final RegExp _sensitiveKeyPattern = RegExp(
    _sensitiveParamsAlternation,
    caseSensitive: false,
  );

  static String sanitize(String input) {
    if (input.isEmpty) return input;

    // Fast path: plain log lines with no URL scheme, key=value, key:value, or Bearer.
    final hasScheme = input.contains('://');
    final hasSep = input.contains('=') || input.contains(':');
    final hasSpace = input.contains(' ') || input.contains('\t');
    if (!hasScheme && !hasSep && !hasSpace) return input;

    try {
      final sanitized = hasScheme
          ? input.replaceAllMapped(_urlPattern, (match) {
              return _sanitizeUrl(match.group(0)!);
            })
          : input;
      return _sanitizeSensitiveData(sanitized);
    } catch (e) {
      return _sanitizeSensitiveData(input);
    }
  }

  static String _sanitizeUrl(String url) {
    try {
      final uri = Uri.parse(url);

      // Detect a sensitive query parameter anywhere in the URL.
      final hasSensitiveParam = uri.queryParameters.keys.any(_isSensitiveKey);

      // Also detect a sensitive token in the URL fragment. Tokens are
      // frequently delivered in the fragment (e.g. OAuth implicit grants put
      // `#access_token=...` there), so the fragment must be inspected too (M4).
      final hasSensitiveFragment = _fragmentContainsSensitiveData(
        uri.fragment,
      );

      final hasUserInfo = uri.userInfo.isNotEmpty;
      if (!hasSensitiveParam && !hasSensitiveFragment && !hasUserInfo) return url;

      final sanitizedParams = Map<String, String>.fromEntries(
        uri.queryParameters.entries.where(
          (entry) => !_isSensitiveKey(entry.key),
        ),
      );

      // Drop the fragment entirely if it carried anything sensitive; otherwise
      // preserve it.
      final sanitizedFragment = hasSensitiveFragment ? '' : uri.fragment;

      final sanitizedUri = uri.replace(
        userInfo: '',
        queryParameters: sanitizedParams,
        fragment: sanitizedFragment,
      );
      return sanitizedUri.toString();
    } catch (e) {
      return _sanitizeSensitiveData(url);
    }
  }

  /// True when [key] (case-insensitive) matches any sensitive substring.
  static bool _isSensitiveKey(String key) => _sensitiveKeyPattern.hasMatch(key);

  /// Inspects a URL fragment for `key=value` style tokens with sensitive keys.
  /// Fragments use both `&` and `;` as separators across OAuth providers.
  static bool _fragmentContainsSensitiveData(String fragment) {
    if (fragment.isEmpty) return false;
    return _sensitiveFragmentPattern.hasMatch(fragment);
  }

  static String _sanitizeSensitiveData(String input) {
    String result = input;
    if (result.contains(' ') || result.contains('\t')) {
      result = result.replaceAll(_bearerPattern, 'Bearer [REDACTED]');
    }
    if (result.contains('=') || result.contains(':')) {
      result = result.replaceAllMapped(_sensitiveKeyValuePattern, (match) {
        return '${match.group(1)!}[REDACTED]';
      });
    }
    return result;
  }

  static String sanitizeHeaders(Map<String, String> headers) {
    final sanitized = <String, String>{};

    for (final entry in headers.entries) {
      final lower = entry.key.toLowerCase();
      final isSensitive = _sensitiveHeaders.contains(lower) ||
          _sensitiveHeaderPrefixes.any((prefix) => lower.startsWith(prefix));
      sanitized[entry.key] = isSensitive ? '[REDACTED]' : entry.value;
    }

    return sanitized.toString();
  }

  static String sanitizeJson(Map<String, dynamic> json) {
    final sanitized = <String, dynamic>{};

    for (final entry in json.entries) {
      if (_isSensitiveKey(entry.key)) {
        sanitized[entry.key] = '[REDACTED]';
      } else if (entry.value is String) {
        sanitized[entry.key] = sanitize(entry.value as String);
      } else if (entry.value is Map) {
        sanitized[entry.key] = sanitizeJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
      } else {
        sanitized[entry.key] = entry.value;
      }
    }

    return sanitized.toString();
  }

  static bool containsSensitiveData(String input) {
    if (input.isEmpty) return false;
    return _sensitiveFragmentPattern.hasMatch(input);
  }
}