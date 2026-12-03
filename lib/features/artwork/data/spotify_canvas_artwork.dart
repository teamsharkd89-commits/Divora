import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:looper_player/core/services/storage/local_json_store.dart';
import 'package:looper_player/core/utils/logger_helper.dart';
import 'package:looper_player/features/artwork/domain/media_match.dart';

/// Spotify Canvas as a moving-artwork source (unofficial endpoints, the
/// user's own cookie — same idea as BitChord/BeDivine).
///
/// Flow: the user pastes their `sp_dc` cookie (from a logged-in
/// open.spotify.com session) once in Settings. We mint a short-lived
/// access token from it, search the Spotify Web API for the track, then
/// fetch its canvas loop from the canvaz cache. The cookie is stored in
/// LocalJsonStore and is never logged, never put in a crash report, and
/// only ever sent to Spotify's own endpoints.
abstract final class SpotifyCanvasAuth {
  static const _cookieKey = 'spotify_canvas_sp_dc_v1';
  static const _tag = 'SpotifyCanvasAuth';

  static const _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';

  static String? _cookie;
  static bool _cookieLoaded = false;
  static String? _token;
  static int _tokenExpiresMs = 0;

  /// The stored sp_dc cookie, or null when the user has not pasted one.
  static Future<String?> getCookie() async {
    if (!_cookieLoaded) {
      final raw = await LocalJsonStore.read(_cookieKey);
      if (raw is String && raw.trim().isNotEmpty) _cookie = raw.trim();
      _cookieLoaded = true;
    }
    return _cookie;
  }

  /// Stores a pasted cookie. A pasted "sp_dc=<value>" pair is accepted
  /// too, as is a trailing semicolon from a copied cookie header.
  static Future<void> setCookie(String value) async {
    var v = value.trim();
    if (v.toLowerCase().startsWith('sp_dc=')) {
      v = v.substring('sp_dc='.length).trim();
    }
    final semi = v.indexOf(';');
    if (semi >= 0) v = v.substring(0, semi).trim();
    _cookie = v.isEmpty ? null : v;
    _cookieLoaded = true;
    _token = null;
    _tokenExpiresMs = 0;
    if (_cookie == null) {
      await LocalJsonStore.delete(_cookieKey);
    } else {
      await LocalJsonStore.write(_cookieKey, _cookie);
    }
  }

  static Future<void> clearCookie() => setCookie('');

  /// A short-lived Spotify access token minted from the stored cookie,
  /// or null when there is no cookie or it is rejected. Cached in memory
  /// until shortly before it expires.
  static Future<String?> getToken({bool forceRefresh = false}) async {
    final cookie = await getCookie();
    if (cookie == null || cookie.isEmpty) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!forceRefresh &&
        _token != null &&
        now < _tokenExpiresMs - 60000) {
      return _token;
    }
    try {
      final res = await http
          .get(
            Uri.parse('https://open.spotify.com/api/token'),
            headers: {
              'Cookie': 'sp_dc=$cookie',
              'User-Agent': _userAgent,
            },
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) {
        // A rejected cookie must not be retried on every song.
        _token = null;
        _tokenExpiresMs = 0;
        return null;
      }
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map?;
      final token = data?['accessToken']?.toString();
      final expires = data?['accessTokenExpirationTimestampMs'];
      if (token == null || token.isEmpty) return null;
      _token = token;
      _tokenExpiresMs = expires is num
          ? expires.toInt()
          : now + const Duration(hours: 1).inMilliseconds;
      return _token;
    } catch (e) {
      // A network error is not proof the cookie is bad: keep the cookie
      // and let the next song try again. Never log the cookie or token.
      LoggerHelper.write('$_tag: token mint failed', e);
      return null;
    }
  }

  static void invalidateToken() {
    _token = null;
    _tokenExpiresMs = 0;
  }

  /// Minting a token is the test: the endpoint only answers 200 with a
  /// valid cookie.
  static Future<bool> testConnection() async =>
      await getToken(forceRefresh: true) != null;
}

/// Finds a track's Spotify Canvas loop (mp4 URL) for artist/title/album.
///
/// A wrong track's canvas must never play over a song: candidates go
/// through the same [strictMatch] as the Apple matcher, and the first
/// strict match wins (Spotify search already orders by relevance).
/// Clean misses are remembered for 2 days so a track without a canvas is
/// not re-fetched on every play; lookup errors are not cached.
abstract final class SpotifyCanvasArtwork {
  static const _tag = 'SpotifyCanvasArtwork';
  static const _missKey = 'spotify_canvas_misses_v1';
  static const _missTtl = Duration(days: 2);

  static Map<String, dynamic>? _misses;
  static bool _missesLoaded = false;

  static Future<Map<String, dynamic>> _loadMisses() async {
    if (!_missesLoaded) {
      final raw = await LocalJsonStore.read(_missKey);
      _misses = raw is Map ? Map<String, dynamic>.from(raw) : {};
      _missesLoaded = true;
    }
    return _misses!;
  }

  static Future<bool> _isKnownMiss(String key) async {
    final misses = await _loadMisses();
    final at = misses[key];
    if (at is! int) return false;
    if (DateTime.now().millisecondsSinceEpoch - at >
        _missTtl.inMilliseconds) {
      misses.remove(key);
      return false;
    }
    return true;
  }

  static Future<void> _recordMiss(String key) async {
    final misses = await _loadMisses();
    misses[key] = DateTime.now().millisecondsSinceEpoch;
    while (misses.length > 500) misses.remove(misses.keys.first);
    await LocalJsonStore.write(_missKey, misses);
  }

  /// The canvas mp4 URL for the track, or null: no cookie, no matching
  /// track, no canvas, or a lookup error.
  static Future<String?> findCanvasUrl({
    required String key,
    required String artist,
    required String title,
    String? album,
    Duration? duration,
  }) async {
    if (artist.trim().isEmpty || title.trim().isEmpty) return null;
    if (await _isKnownMiss(key)) return null;
    final token = await SpotifyCanvasAuth.getToken();
    if (token == null) return null; // No cookie / rejected: silent.
    final (trackId, searchAnswered) = await _searchTrack(
      token: token,
      artist: artist,
      title: title,
      album: album,
      duration: duration,
    );
    if (!searchAnswered) return null;
    if (trackId == null) {
      await _recordMiss(key);
      return null;
    }
    final (canvasUrl, canvasAnswered) = await _fetchCanvasUrl(
      trackId,
      token,
    );
    if (!canvasAnswered) return null;
    if (canvasUrl == null) {
      await _recordMiss(key);
      return null;
    }
    return canvasUrl;
  }

  /// (trackId, searchAnswered): id is null when nothing matched, and
  /// answered is false when the search itself failed.
  static Future<(String?, bool)> _searchTrack({
    required String token,
    required String artist,
    required String title,
    String? album,
    Duration? duration,
  }) async {
    try {
      final uri = Uri.parse('https://api.spotify.com/v1/search').replace(
        queryParameters: {
          'q': '$artist $title'.trim(),
          'type': 'track',
          'limit': '5',
        },
      );
      Map<String, String> headers(String t) => {
        'Authorization': 'Bearer $t',
        'User-Agent': SpotifyCanvasAuth._userAgent,
      };
      var res = await http
          .get(uri, headers: headers(token))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 401) {
        SpotifyCanvasAuth.invalidateToken();
        final fresh = await SpotifyCanvasAuth.getToken(forceRefresh: true);
        if (fresh == null) return (null, false);
        res = await http
            .get(uri, headers: headers(fresh))
            .timeout(const Duration(seconds: 8));
      }
      if (res.statusCode == 429 || res.statusCode >= 500) {
        return (null, false);
      }
      if (res.statusCode != 200) return (null, false);
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map?;
      final items =
          (data?['tracks']?['items'] as List?)?.whereType<Map>() ?? const [];
      for (final item in items) {
        final rTitle = item['name']?.toString() ?? '';
        final artists =
            (item['artists'] as List?)?.whereType<Map>().toList() ?? const [];
        final rArtist = artists
            .map((a) => a['name']?.toString() ?? '')
            .where((s) => s.isNotEmpty)
            .join(', ');
        final rAlbum = (item['album'] as Map?)?['name']?.toString() ?? '';
        final rDuration = msDuration(item['duration_ms']);
        if (!strictMatch(
          wantArtist: artist,
          resultArtist: rArtist,
          wantAlbum: album,
          resultAlbum: rAlbum.isEmpty ? null : rAlbum,
          wantTitle: title,
          resultTitle: rTitle,
          wantDuration: duration,
          resultDuration: rDuration,
        )) {
          continue;
        }
        final id = item['id']?.toString();
        if (id != null && id.isNotEmpty) return (id, true);
      }
      return (null, true);
    } catch (e) {
      LoggerHelper.write('$_tag: track search failed', e);
      return (null, false);
    }
  }

  /// (canvasUrl, answered): answered is false when the endpoint itself
  /// failed, so a transient error is not recorded as "no canvas".
  static Future<(String?, bool)> _fetchCanvasUrl(
    String trackId,
    String token,
  ) async {
    try {
      final uri = Uri.parse(
        'https://spclient.wg.spotify.com/canvaz-cache/v0/canvases',
      ).replace(queryParameters: {'ids': trackId});
      Map<String, String> headers(String t) => {
        'Authorization': 'Bearer $t',
        'User-Agent': SpotifyCanvasAuth._userAgent,
      };
      var res = await http
          .get(uri, headers: headers(token))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 401) {
        SpotifyCanvasAuth.invalidateToken();
        final fresh = await SpotifyCanvasAuth.getToken(forceRefresh: true);
        if (fresh == null) return (null, false);
        res = await http
            .get(uri, headers: headers(fresh))
            .timeout(const Duration(seconds: 8));
      }
      if (res.statusCode != 200) return (null, false);
      final data = jsonDecode(utf8.decode(res.bodyBytes));
      final list = data is Map
          ? (data['canvases'] as List?) ?? const []
          : (data is List ? data : const []);
      for (final entry in list.whereType<Map>()) {
        final url =
            entry['canvasUrl']?.toString() ?? entry['url']?.toString();
        if (url != null && url.isNotEmpty) return (url, true);
      }
      return (null, true);
    } catch (e) {
      LoggerHelper.write('$_tag: canvas fetch failed', e);
      return (null, false);
    }
  }
}

/// The stored sp_dc cookie, for the Settings field. Null while nothing is
/// stored (or while it is still loading).
class SpotifyCanvasCookieNotifier extends Notifier<String?> {
  @override
  String? build() {
    _load();
    return null;
  }

  Future<void> _load() async {
    final cookie = await SpotifyCanvasAuth.getCookie();
    if (cookie != null) state = cookie;
  }

  Future<void> set(String value) async {
    await SpotifyCanvasAuth.setCookie(value);
    state = await SpotifyCanvasAuth.getCookie();
  }

  Future<void> clear() async {
    await SpotifyCanvasAuth.clearCookie();
    state = null;
  }

  /// Minting a token proves the stored cookie works.
  Future<bool> test() => SpotifyCanvasAuth.testConnection();
}

final spotifyCanvasCookieProvider =
    NotifierProvider<SpotifyCanvasCookieNotifier, String?>(
      SpotifyCanvasCookieNotifier.new,
    );
