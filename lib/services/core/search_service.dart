import 'dart:async';

import 'package:youtube_explode_dart/youtube_explode_dart.dart'
    hide SearchResult;
import '../../core/utils/error_helper.dart';
import '../../models/search_video_result.dart';
import 'fast_youtube_metadata_service.dart';
import 'logging_service.dart';

/// Optional yt-dlp `ytsearchN:` fallback used when youtube_explode fails.
typedef YtdlpSearchFallback = Future<List<SearchVideoResult>> Function(
  String query, {
  int limit,
});

/// Optional custom search executor for testing.
typedef ExplodeSearchFn = Future<VideoSearchList> Function(String query);

class SearchService {
  final YoutubeExplode? _ytClient;
  final bool _ownsYt;
  final ExplodeSearchFn? _explodeSearchOverride;
  final LoggingService _logger = LoggingService();
  VideoSearchList? _currentSearchPage;
  String? _currentSearchQuery;
  int _requestToken = 0;

  static final RegExp _multiSpaceRegex = RegExp(r'\s+');

  /// Injected by SearchProvider when a platform yt-dlp service is available.
  final YtdlpSearchFallback? ytdlpFallback;
  SearchService({
    this.ytdlpFallback,
    YoutubeExplode? youtubeExplode,
    ExplodeSearchFn? explodeSearchOverride,
  }) : _ytClient = explodeSearchOverride == null
           ? (youtubeExplode ?? FastYouTubeMetadataService.sharedExplode)
           : null,
       _ownsYt = false,
       _explodeSearchOverride = explodeSearchOverride;

  YoutubeExplode get _yt => _ytClient!;

  // Simple in-memory cache for VPN / repeated queries
  final Map<String, List<SearchVideoResult>> _cache = {};
  final Map<String, VideoSearchList> _pageCache = {};
  final Map<String, DateTime> _cacheTime = {};
  final Map<String, Future<List<SearchVideoResult>>> _inFlight = {};
  List<SearchVideoResult>? _cachedTrending;
  DateTime? _trendingCacheTime;
  static const Duration _cacheExpiry = Duration(minutes: 5);
  static const Duration _trendingCacheExpiry = Duration(minutes: 15);
  static const int _maxCacheEntries = 30;

  static String _normalizeKey(String query) =>
      query.trim().toLowerCase().replaceAll(_multiSpaceRegex, ' ');

  /// Default single overall deadline for a search request (explode + fallback).
  static const Duration defaultOverallBudget = Duration(seconds: 16);

  bool _isTransientNetworkError(Object e) =>
      ErrorHelper.isVpnOrNetworkError(e.toString());

  void resetPagination() {
    _requestToken++;
    _currentSearchPage = null;
    _currentSearchQuery = null;
  }

  void _evictExpired() {
    final now = DateTime.now();
    final expired = <String>[];
    _cacheTime.forEach((k, t) {
      if (now.difference(t) >= _cacheExpiry) expired.add(k);
    });
    for (final k in expired) {
      _cache.remove(k);
      _pageCache.remove(k);
      _cacheTime.remove(k);
    }
  }

  void _storeCache(
    String key,
    List<SearchVideoResult> results, {
    VideoSearchList? page,
  }) {
    _evictExpired();
    if (_cache.length >= _maxCacheEntries && !_cache.containsKey(key)) {
      final oldest = _cacheTime.entries
          .reduce((a, b) => a.value.isBefore(b.value) ? a : b)
          .key;
      _cache.remove(oldest);
      _pageCache.remove(oldest);
      _cacheTime.remove(oldest);
    }
    _cache[key] = results;
    if (page != null) {
      _pageCache[key] = page;
    } else {
      _pageCache.remove(key);
    }
    _cacheTime[key] = DateTime.now();
  }

  Future<List<SearchVideoResult>> searchVideos(
    String query, {
    Duration overallBudget = defaultOverallBudget,
    bool Function()? isCancelled,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];
    final cacheKey = _normalizeKey(trimmed);

    final myToken = ++_requestToken;
    bool cancelled() => (isCancelled?.call() ?? false) || myToken != _requestToken;

    // Cache hit — also restore cached VideoSearchList so pagination works.
    final cached = _cache[cacheKey];
    if (cached != null) {
      final t = _cacheTime[cacheKey];
      if (t != null && DateTime.now().difference(t) < _cacheExpiry) {
        _logger.debug('Search cache hit for "$trimmed"', component: 'SearchService');
        _currentSearchQuery = cacheKey;
        _currentSearchPage = _pageCache[cacheKey];
        return List<SearchVideoResult>.from(cached);
      } else {
        _cache.remove(cacheKey);
        _pageCache.remove(cacheKey);
        _cacheTime.remove(cacheKey);
      }
    }

    // Deduplicate concurrent identical searches.
    final existingInFlight = _inFlight[cacheKey];
    if (existingInFlight != null) {
      return existingInFlight;
    }

    final future = _executeSearch(
      trimmed: trimmed,
      cacheKey: cacheKey,
      overallBudget: overallBudget,
      cancelled: cancelled,
    );
    _inFlight[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[cacheKey], future)) {
        _inFlight.remove(cacheKey);
      }
    }
  }

  Future<List<SearchVideoResult>> _executeSearch({
    required String trimmed,
    required String cacheKey,
    required Duration overallBudget,
    required bool Function() cancelled,
  }) async {

    final stopwatch = Stopwatch()..start();
    Duration remaining() {
      final r = overallBudget - stopwatch.elapsed;
      return r.isNegative ? Duration.zero : r;
    }

    // Bounded attempts within the single overall deadline.
    // Reserve ~6s for yt-dlp fallback when available so explode retries
    // never starve the fallback.
    const maxExplodeAttempts = 2;
    final explodeCeiling = ytdlpFallback != null
        ? Duration(
            milliseconds: (overallBudget.inMilliseconds * 0.55).round(),
          )
        : overallBudget;
    Object? lastError;
    StackTrace? lastStack;

    for (int attempt = 1; attempt <= maxExplodeAttempts; attempt++) {
      if (cancelled()) return [];
      final remExplode = explodeCeiling - stopwatch.elapsed;
      final remTotal = remaining();
      final budgetLeft = remExplode < remTotal ? remExplode : remTotal;
      if (budgetLeft <= const Duration(milliseconds: 500)) break;

      final attemptTimeout = budgetLeft < const Duration(seconds: 5)
          ? budgetLeft
          : const Duration(seconds: 5);

      try {
        _logger.info(
          'Searching videos for: $trimmed (attempt $attempt/$maxExplodeAttempts, budget=${attemptTimeout.inMilliseconds}ms)',
          component: 'SearchService',
        );
        final searchFuture = _explodeSearchOverride != null
            ? _explodeSearchOverride(trimmed)
            : _yt.search.search(trimmed);
        final searchList = await searchFuture.timeout(attemptTimeout);
        if (cancelled()) return [];

        if (searchList.isEmpty) {
          _logger.warning('No results found for query: $trimmed', component: 'SearchService');
          _currentSearchQuery = cacheKey;
          _currentSearchPage = null;
          // Empty from explode could be bot-blocking; allow fallback below.
          break;
        }

        _currentSearchQuery = cacheKey;
        _currentSearchPage = searchList;
        final mapped = _mapVideos(searchList);
        _storeCache(cacheKey, mapped, page: searchList);
        return mapped;
      } on TimeoutException catch (e, stack) {
        lastError = e;
        lastStack = stack;
        _logger.warning(
          'Search timeout for "$trimmed" attempt $attempt/$maxExplodeAttempts: $e',
          component: 'SearchService',
        );
        if (attempt < maxExplodeAttempts && !cancelled()) {
          final backoff = Duration(milliseconds: 250 * attempt);
          if (explodeCeiling - stopwatch.elapsed > backoff) {
            await Future.delayed(backoff);
            continue;
          }
        }
      } catch (e, stack) {
        lastError = e;
        lastStack = stack;
        if (_isTransientNetworkError(e) && attempt < maxExplodeAttempts && !cancelled()) {
          _logger.warning(
            'Search network error for "$trimmed" attempt $attempt: $e',
            component: 'SearchService',
          );
          final backoff = Duration(milliseconds: 300 * attempt);
          if (explodeCeiling - stopwatch.elapsed > backoff) {
            await Future.delayed(backoff);
            continue;
          }
        }
        // Non-transient error (bot check, 403, extractor break): fall back immediately.
        _logger.warning(
          'Explode search failed for "$trimmed" (non-transient or final attempt): $e',
          component: 'SearchService',
        );
        break;
      }
    }

    if (cancelled()) return [];

    // yt-dlp fallback when explode fails or is bot-blocked, bounded by remaining budget.
    final fallback = ytdlpFallback;
    final remForFallback = remaining();
    if (fallback != null && remForFallback > const Duration(seconds: 1)) {
      try {
        _logger.info(
          'Explode search failed for "$trimmed" — trying yt-dlp ytsearch fallback (budget=${remForFallback.inSeconds}s)',
          component: 'SearchService',
        );
        final results = await fallback(trimmed, limit: 15).timeout(remForFallback);
        if (cancelled()) return [];
        if (results.isNotEmpty) {
          _currentSearchQuery = cacheKey;
          _currentSearchPage = null;
          _storeCache(cacheKey, results);
          return results;
        }
      } catch (e, stack) {
        lastError ??= e;
        lastStack ??= stack;
        _logger.warning(
          'yt-dlp search fallback also failed for "$trimmed": $e',
          component: 'SearchService',
          error: e,
          stackTrace: stack,
        );
      }
    }

    if (lastError != null) {
      _logger.error(
        'Search failed for "$trimmed"',
        component: 'SearchService',
        error: lastError,
        stackTrace: lastStack,
      );
      if (lastError is TimeoutException) {
        throw lastError;
      }
    }
    return [];
  }

  Future<List<SearchVideoResult>> loadMoreVideos({
    String? expectedQuery,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final page = _currentSearchPage;
    final pageQuery = _currentSearchQuery;
    if (page == null) return [];
    if (expectedQuery != null &&
        pageQuery != null &&
        _normalizeKey(expectedQuery) != pageQuery) {
      return [];
    }
    final myToken = _requestToken;
    const maxAttempts = 2;
    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final nextPage = await page.nextPage().timeout(timeout);
        if (myToken != _requestToken) return [];
        if (expectedQuery != null &&
            _currentSearchQuery != _normalizeKey(expectedQuery)) {
          return [];
        }
        if (nextPage == null) return [];
        _currentSearchPage = nextPage;
        final mapped = _mapVideos(nextPage);
        // Update cached list & page cursor so returning to this cached query
        // preserves loaded items and pagination state.
        if (pageQuery != null && _cache.containsKey(pageQuery)) {
          final existing = _cache[pageQuery]!;
          final seen = existing.map((v) => v.id).toSet();
          final merged = [
            ...existing,
            ...mapped.where((v) => seen.add(v.id)),
          ];
          _storeCache(pageQuery, merged, page: nextPage);
        }
        return mapped;
      } on TimeoutException catch (e) {
        _logger.warning(
          'loadMore timeout attempt $attempt/$maxAttempts: $e',
          component: 'SearchService',
        );
        if (attempt < maxAttempts && myToken == _requestToken) {
          await Future.delayed(Duration(milliseconds: 250 * attempt));
          continue;
        }
        return [];
      } catch (e, stack) {
        if (_isTransientNetworkError(e) &&
            attempt < maxAttempts &&
            myToken == _requestToken) {
          await Future.delayed(Duration(milliseconds: 300 * attempt));
          continue;
        }
        _logger.error(
          'Error loading more search videos',
          component: 'SearchService',
          error: e,
          stackTrace: stack,
        );
        return [];
      }
    }
    return [];
  }

  Future<List<SearchVideoResult>> getTrendingVideos({
    bool Function()? isCancelled,
  }) async {
    // Return cached trending results within 15m TTL.
    if (_cachedTrending != null &&
        _trendingCacheTime != null &&
        DateTime.now().difference(_trendingCacheTime!) < _trendingCacheExpiry) {
      return List<SearchVideoResult>.from(_cachedTrending!);
    }

    const perTermTimeout = Duration(seconds: 5);
    try {
      _logger.info('Fetching trending videos', component: 'SearchService');

      const searchTerms = ['trending', 'popular videos', 'music'];

      for (final term in searchTerms) {
        if (isCancelled?.call() == true) return [];
        try {
          final searchList = await _yt.search
              .search(term, filter: TypeFilters.video)
              .timeout(perTermTimeout);
          if (isCancelled?.call() == true) return [];
          if (searchList.isNotEmpty) {
            final mapped = _mapVideos(searchList);
            _cachedTrending = mapped;
            _trendingCacheTime = DateTime.now();
            return mapped;
          }
        } catch (e) {
          _logger.warning(
            'Failed to fetch trending with term "$term": $e',
            component: 'SearchService',
          );
        }
      }

      // Fallback to yt-dlp if explode is bot-blocked.
      final fallback = ytdlpFallback;
      if (fallback != null && isCancelled?.call() != true) {
        try {
          final results = await fallback('trending', limit: 15)
              .timeout(const Duration(seconds: 8));
          if (results.isNotEmpty) {
            _cachedTrending = results;
            _trendingCacheTime = DateTime.now();
            return results;
          }
        } catch (e) {
          _logger.warning(
            'yt-dlp trending fallback failed: $e',
            component: 'SearchService',
          );
        }
      }

      return [];
    } catch (e, stack) {
      _logger.error('Critical error in getTrendingVideos', component: 'SearchService', error: e, stackTrace: stack);
      return [];
    }
  }

  void dispose() {
    if (_ownsYt) {
      _ytClient?.close();
    }
  }

  List<SearchVideoResult> _mapVideos(Iterable<Video> videos) {
    return videos
        .map(
          (video) => SearchVideoResult(
            id: video.id.value,
            title: video.title,
            author: video.author,
            thumbnailUrl: video.thumbnails.mediumResUrl,
            duration: video.duration,
            viewCount: video.engagement.viewCount,
            uploadDate: video.uploadDate?.toString(),
          ),
        )
        .toList();
  }
}
