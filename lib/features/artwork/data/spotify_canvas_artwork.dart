// Spotify canvas artwork.
//
// The web player's /api/token endpoint is signed with a TOTP the web
// player computes from a secret buried in its own JS bundle (see
// kushagrasinghx/BitChord: web/extension/lib/spotify.ts and
// web/docs/spotify-and-discord.md). A bare request with only the sp_dc
// cookie is no longer answered with a token, so the mint below ports
// BitChord's flow to Dart: read the web-player bundle, extract the
// {secret, version} pair, compute the TOTP, and call /api/token with
// reason=init&productType=web-player&totp&totpServer&totpVer. The old
// unsigned request is kept only as a last-resort fallback.
//
// Track lookup and canvas lookup use the web player's own Pathfinder
// queries first (api.spotify.com/v1/search answers the web player's token
// with 429, signed in or not), with the v1 search and the canvaz cache as
// fallbacks. A Client-Token (best effort) is sent alongside the bearer:
// api.spotify.com and spclient both turn away requests that only carry
// the access token with a 429.
//
// These are Spotify's unofficial endpoints; if Spotify changes them again
// this can break. Nothing here ever logs the cookie or any token.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:looper_player/core/services/storage/local_json_store.dart';
import 'package:looper_player/core/utils/logger_helper.dart';
import 'package:looper_player/features/artwork/domain/media_match.dart';

const String _tag = 'SpotifyCanvas';
const String _userAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/120.0.0.0 Safari/537.36';
const Duration _tokenTimeout = Duration(seconds: 15);

/// What the connection test found, so the settings UI can show the exact
/// problem instead of one generic message for every failure. The test
/// verifies the whole chain, not just the token: after minting it runs a
/// search + canvas lookup for a track known to have a canvas, so a green
/// result means canvases will actually show during playback.
enum SpotifyTestResult {
  /// No sp_dc cookie is stored (or the field is empty).
  noCookie,

  /// Spotify answered 401, or minted an anonymous token: the cookie is
  /// expired or invalid.
  rejected,

  /// The request failed before Spotify answered (no internet, DNS, TLS...).
  networkError,

  /// Spotify (or the bundle CDN) did not answer in time.
  timeout,

  /// A token was minted, but no probe track was found at all: search
  /// itself is broken, not the cookie.
  searchFailed,

  /// Probe tracks were found, but no canvas URL came back for any of
  /// them.
  canvasFailed,

  /// A token was minted and at least one probe track returned a canvas:
  /// the whole chain (token, search, canvas) works.
  ok,
}

/// One stage of the probe for one track: the HTTP status that came back
/// (null when the call threw before answering) and a short detail.
class SpotifyProbeStage {
  const SpotifyProbeStage({
    required this.answered,
    this.status,
    this.detail,
  });

  /// True when the endpoint answered at all (even with a clean "no
  /// canvas"); false when the call itself failed (network, 429, ...).
  final bool answered;

  /// HTTP status, when one came back.
  final int? status;

  /// What came back, when it is worth showing (e.g. the canvas object
  /// Spotify returned without a playable URL).
  final String? detail;
}

/// The probe result for one track: which stages ran, what each answered,
/// and whether a canvas URL came back — and from which route.
class SpotifyProbeTrack {
  const SpotifyProbeTrack({
    required this.artist,
    required this.title,
    this.trackId,
    this.searchStatus,
    this.searchVia,
    required this.pathfinder,
    required this.canvazAttempted,
    required this.canvaz,
    this.canvasVia,
    this.canvasUrl,
  });

  final String artist;
  final String title;

  /// The Spotify track id the search matched, or null when no track
  /// was found.
  final String? trackId;

  /// HTTP status of the search call that found (or failed to find) it.
  final int? searchStatus;

  /// Which search route found it ('Pathfinder' or 'v1'), or null.
  final String? searchVia;

  /// The Pathfinder canvas query's answer.
  final SpotifyProbeStage pathfinder;

  /// True when the canvaz fallback was attempted at all.
  final bool canvazAttempted;

  /// The canvaz-cache call's answer (only meaningful when attempted).
  final SpotifyProbeStage canvaz;

  /// Which route the canvas URL came from ('Pathfinder' or 'canvaz').
  final String? canvasVia;

  final String? canvasUrl;

  bool get hasCanvas => canvasUrl != null;
}

/// The whole-system probe report the settings Test shows: one overall
/// status plus the per-track breakdown and the system facts, so a
/// failing Test says exactly which stage failed instead of one generic
/// line about one song.
class SpotifyTestReport {
  const SpotifyTestReport({
    required this.result,
    required this.tracks,
    required this.clientTokenMinted,
    required this.bundleComplete,
    required this.timedOut,
  });

  final SpotifyTestResult result;

  /// One entry per probe track, in probe order.
  final List<SpotifyProbeTrack> tracks;

  /// True when a client token could be minted (Pathfinder and canvaz
  /// both answer bearer-only requests with a 429 when this is false).
  final bool clientTokenMinted;

  /// True when the web-player bundle (TOTP secret, query hashes, client
  /// version) was read live; false when the mint ran on the pinned
  /// fallbacks, which go stale.
  final bool bundleComplete;

  /// True when the 120 s probe cap cut the run short (some tracks were
  /// never checked).
  final bool timedOut;

  int get withCanvas => tracks.where((t) => t.hasCanvas).length;
}

/// The web player's bundle data needed to sign /api/token requests.
///
/// Read live from open.spotify.com (cached 12 h when complete, 30 min
/// when partial) with the values BitChord published as fallbacks, so a
/// bundle read failure degrades instead of breaking the mint outright.
class SpotifyWebPlayerInfo {
  const SpotifyWebPlayerInfo({
    required this.clientVersion,
    required this.secretVersion,
    required this.secretCodes,
    required this.hashes,
    required this.complete,
  });

  /// e.g. '1.2.77.0'.
  final String clientVersion;

  /// The TOTP secret's version (sent as totpVer).
  final int secretVersion;

  /// The secret's character codes.
  final List<int> secretCodes;

  /// Pathfinder persisted-query hashes, keyed by operation name.
  final Map<String, String> hashes;

  /// True when the secret, the client version and every hash came from a
  /// live bundle read (not from the pinned fallbacks).
  final bool complete;

  Map<String, dynamic> toJson() => {
        'clientVersion': clientVersion,
        'secretVersion': secretVersion,
        'secretCodes': secretCodes,
        'hashes': hashes,
        'complete': complete,
        'at': DateTime.now().millisecondsSinceEpoch,
      };

  static SpotifyWebPlayerInfo? fromJson(Map<String, dynamic> json) {
    try {
      final codes = (json['secretCodes'] as List?)
              ?.map((e) => (e as num).toInt())
              .toList() ??
          const <int>[];
      final hashes = (json['hashes'] as Map?)
              ?.map((k, v) => MapEntry(k.toString(), v.toString())) ??
          const <String, String>{};
      return SpotifyWebPlayerInfo(
        clientVersion: json['clientVersion']?.toString() ?? '',
        secretVersion: (json['secretVersion'] as num?)?.toInt() ?? 0,
        secretCodes: codes,
        hashes: Map<String, String>.from(hashes),
        complete: json['complete'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}

abstract final class SpotifyWebPlayer {
  static const _cacheKey = 'spotify_web_player_v1';
  static const _webPlayer = 'https://open.spotify.com';
  static const _cdn = 'https://open.spotifycdn.com/cdn/build/web-player/';
  /// Refreshed 2026-12-03 from the live bundle (the pinned values had
  /// fallen behind: secret v12, live v61). These are only fallbacks for
  /// when the bundle cannot be read; the live read replaces them.
  static const _fallbackClientVersion = '1.3.14.15.g66c4c4101131';

  /// Pinned fallback from BitChord (web/extension/lib/spotify.ts
  /// KNOWN_SECRET). The live secret is short-lived; the bundle read
  /// replaces this whenever it succeeds.
  static const _fallbackSecretVersion = 61;
  static const _fallbackSecretCodes = <int>[
    44, 55, 47, 42, 70, 40, 34, 114, 76, 74, 50, 111, 120, 97, 75, 76, 94,
    102, 43, 69, 49, 120, 118, 80, 64, 78,
  ];

  /// Pinned fallback Pathfinder hashes (BitChord KNOWN_HASHES).
  static const _fallbackHashes = <String, String>{
    'canvas':
        '575138ab27cd5c1b3e54da54d0a7cc8d85485402de26340c2145f0f6bb5e7a9f',
    'searchTracks':
        'b02683192a98dde7966b5e6655a79eeb62713eab703eda9902c932818dd52751',
  };

  static const _foundTtl = Duration(hours: 12);
  static const _missedTtl = Duration(minutes: 30);

  /// Read the bundle data, from the cache when fresh, live otherwise.
  /// With [force] the cache is ignored (used after a totpVerExpired
  /// answer, when the secret has rotated).
  static Future<SpotifyWebPlayerInfo> read({bool force = false}) async {
    if (!force) {
      final cached = await _loadCache();
      if (cached != null) return cached;
    }
    final info = await _readLive();
    await _saveCache(info);
    return info;
  }

  static Future<SpotifyWebPlayerInfo?> _loadCache() async {
    try {
      final raw = await LocalJsonStore.read(_cacheKey);
      if (raw is! Map) return null;
      final info = SpotifyWebPlayerInfo.fromJson(
        Map<String, dynamic>.from(raw),
      );
      if (info == null) return null;
      final at = (raw['at'] as num?)?.toInt() ?? 0;
      final ttl = info.complete ? _foundTtl : _missedTtl;
      if (DateTime.now().millisecondsSinceEpoch - at > ttl.inMilliseconds) {
        return null;
      }
      return info;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _saveCache(SpotifyWebPlayerInfo info) async {
    try {
      await LocalJsonStore.write(_cacheKey, info.toJson());
    } catch (_) {
      // The cache is an optimisation; a failed write must not break minting.
    }
  }

  /// The TOTP the web player computes from its secret: the secret's codes
  /// XORed with (index % 33) + 9, joined as decimal digits, used as the
  /// HMAC-SHA-1 key over the 30-second counter; the 31-bit dynamic
  /// truncation, modulo 1_000_000, zero-padded to 6 digits.
  static String totp(List<int> codes, int epochMs) {
    final keyString = codes
        .asMap()
        .entries
        .map((e) => (e.value ^ ((e.key % 33) + 9)).toString())
        .join();
    final key = utf8.encode(keyString);
    final counter = (epochMs ~/ 1000) ~/ 30;
    final counterBytes = Uint8List(8);
    ByteData.sublistView(counterBytes).setUint64(0, counter);
    final digest = Hmac(sha1, key).convert(counterBytes).bytes;
    final offset = digest[digest.length - 1] & 0x0f;
    final binary = ((digest[offset] & 0x7f) << 24) |
        (digest[offset + 1] << 16) |
        (digest[offset + 2] << 8) |
        digest[offset + 3];
    return (binary % 1000000).toString().padLeft(6, '0');
  }

  static Future<SpotifyWebPlayerInfo> _readLive() async {
    var clientVersion = '';
    var secretVersion = _fallbackSecretVersion;
    var secretCodes = List<int>.from(_fallbackSecretCodes);
    var secretFromBundle = false;
    final hashes = Map<String, String>.from(_fallbackHashes);
    final foundHashes = <String>{};
    try {
      final html = await _fetchText(_webPlayer);
      if (html != null) {
        final configMatch = RegExp(
          r'<script id="appServerConfig" type="text/plain">([^<]+)</script>',
        ).firstMatch(html);
        if (configMatch != null) {
          try {
            final decoded = jsonDecode(
              utf8.decode(base64Decode(configMatch.group(1)!)),
            ) as Map?;
            clientVersion = decoded?['clientVersion']?.toString() ?? '';
          } catch (_) {
            // Keep the fallback client version.
          }
        }
        final bundleMatch = RegExp(
          r'https://open\.spotifycdn\.com/cdn/build/web-player/web-player\.[0-9a-f]+\.js',
        ).firstMatch(html);
        if (bundleMatch != null) {
          final bundle = await _fetchText(bundleMatch.group(0)!);
          if (bundle != null) {
            final secrets = _secretsIn(bundle);
            if (secrets.isNotEmpty) {
              secretVersion = secrets.first.version;
              secretCodes = secrets.first.codes;
              secretFromBundle = true;
            }
            var searchChunk = '';
            final searchId = RegExp(r'(\d+):"xpui-routes-search"')
                .firstMatch(bundle)
                ?.group(1);
            if (searchId != null) {
              for (final m in RegExp('\\b$searchId:"([0-9a-f]{8})"')
                  .allMatches(bundle)) {
                final part = m.group(1)!;
                final chunk = await _fetchText(
                  '${_cdn}xpui-routes-search.$part.js',
                );
                if (chunk != null && chunk.isNotEmpty) {
                  searchChunk = chunk;
                  break;
                }
              }
            }
            for (final op in _fallbackHashes.keys) {
              final hash = _queryHashIn(bundle, op) ??
                  (searchChunk.isNotEmpty
                      ? _queryHashIn(searchChunk, op)
                      : null);
              if (hash != null) {
                hashes[op] = hash;
                foundHashes.add(op);
              }
            }
          }
        }
      }
    } catch (e) {
      LoggerHelper.write('$_tag: web player bundle read failed', e);
    }
    return SpotifyWebPlayerInfo(
      clientVersion:
          clientVersion.isEmpty ? _fallbackClientVersion : clientVersion,
      secretVersion: secretVersion,
      secretCodes: secretCodes,
      hashes: hashes,
      complete: secretFromBundle &&
          clientVersion.isNotEmpty &&
          foundHashes.length == _fallbackHashes.length,
    );
  }

  static Future<String?> _fetchText(String url) async {
    try {
      // The web-player bundle is ~4 MB; give it 30 s so a slow mobile
      // connection still reads the live TOTP secret instead of falling
      // back to the stale pinned one.
      final res = await http
          .get(Uri.parse(url), headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) return null;
      return utf8.decode(res.bodyBytes);
    } catch (_) {
      return null;
    }
  }

  static List<({int version, List<int> codes})> _secretsIn(String script) {
    final out = <({int version, List<int> codes})>[];
    final re = RegExp(
      r"""\{secret:(['"])((?:\\.|(?!\1).)*)\1,version:(\d+)\}""",
    );
    for (final m in re.allMatches(script)) {
      out.add((
        version: int.parse(m.group(3)!),
        codes: _unescapeJs(m.group(2)!).codeUnits.toList(),
      ));
    }
    out.sort((a, b) => b.version.compareTo(a.version));
    return out;
  }

  static String? _queryHashIn(String script, String operation) {
    final re = RegExp(
      '["\']$operation["\']\\s*,\\s*["\']query["\']\\s*,\\s*["\']([0-9a-f]{64})["\']',
    );
    return re.firstMatch(script)?.group(1);
  }

  static String _unescapeJs(String body) {
    return body.replaceAllMapped(
      RegExp(r'\\(u\{[0-9a-fA-F]+\}|u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|[\s\S])'),
      (m) {
        final esc = m.group(1)!;
        if (esc.startsWith('u')) {
          final hex = esc.replaceAll(RegExp(r'[u{}]'), '');
          return String.fromCharCode(int.parse(hex, radix: 16));
        }
        if (esc.startsWith('x')) {
          return String.fromCharCode(int.parse(esc.substring(1), radix: 16));
        }
        const simple = {
          'n': '\n',
          'r': '\r',
          't': '\t',
          'b': '\b',
          'f': '\f',
          'v': '\v',
          '0': '\0',
        };
        return simple[esc] ?? esc;
      },
    );
  }
}

/// Spotify access-token minting from the user's sp_dc cookie.
///
/// The cookie is stored in LocalJsonStore (key spotify_canvas_sp_dc_v1)
/// on the phone only. The cookie and every token are never logged.
abstract final class SpotifyCanvasAuth {
  static const _cookieKey = 'spotify_canvas_sp_dc_v1';
  static const _deviceIdKey = 'spotify_device_id_v1';

  static String? _token;
  static int _tokenExpiresMs = 0;
  static String? _clientId;
  static String? _clientToken;
  static int _clientTokenExpiresMs = 0;

  /// Set by the last mint attempt, so the connection test can tell a
  /// rejected cookie apart from a network failure.
  static bool _lastMintRejected = false;
  static bool _lastMintTimedOut = false;

  static Future<String?> getCookie() async {
    final raw = await LocalJsonStore.read(_cookieKey);
    return raw is String ? raw : null;
  }

  static Future<void> setCookie(String raw) async {
    var v = raw.trim();
    if (v.toLowerCase().startsWith('sp_dc=')) v = v.substring(6);
    final semi = v.indexOf(';');
    if (semi >= 0) v = v.substring(0, semi);
    v = v.trim();
    final old = await getCookie();
    if (old != v) {
      _token = null;
      _tokenExpiresMs = 0;
      _clientId = null;
      _clientToken = null;
      _clientTokenExpiresMs = 0;
      // A new cookie means a new session: misses recorded under the old
      // one may be stale, so blocked songs are retried at once. The last
      // test was run under the old session too.
      await SpotifyCanvasArtwork.clearMisses();
      await clearLastTest();
    }
    if (v.isEmpty) {
      await LocalJsonStore.delete(_cookieKey);
    } else {
      await LocalJsonStore.write(_cookieKey, v);
    }
  }

  static Future<void> clearCookie() async {
    _token = null;
    _tokenExpiresMs = 0;
    _clientId = null;
    _clientToken = null;
    _clientTokenExpiresMs = 0;
    await LocalJsonStore.delete(_cookieKey);
    await clearLastTest();
  }

  static Future<String?> getToken({bool forceRefresh = false}) async {
    final cookie = await getCookie();
    if (cookie == null || cookie.isEmpty) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!forceRefresh &&
        _token != null &&
        now < _tokenExpiresMs - 60000) {
      return _token;
    }
    _lastMintRejected = false;
    _lastMintTimedOut = false;
    final signed = await _mintSigned(cookie);
    if (signed != null) {
      _token = signed.token;
      _tokenExpiresMs = signed.expiresAt;
      _clientId = signed.clientId;
      return _token;
    }
    // Last resort: the old unsigned request. Spotify has stopped
    // answering it for most sessions, but keep the attempt in case a
    // session still honours it.
    final bare = await _mintBare(cookie);
    if (bare != null) {
      _token = bare.token;
      _tokenExpiresMs = bare.expiresAt;
      _clientId = bare.clientId;
      return _token;
    }
    return null;
  }

  /// A token plus its expiry and the client id the token response carries.
  static ({String token, int expiresAt, String? clientId})? _readToken(
    http.Response res,
  ) {
    final data = _parseJson(res);
    if (data == null) return null;
    final token = data['accessToken']?.toString();
    if (res.statusCode != 200 || token == null || token.isEmpty) {
      return null;
    }
    // An anonymous token can still search, but Spotify shows it no canvas
    // and no library: never accept one as a signed-in session, or the Test
    // would report the chain as working while every canvas lookup comes
    // back empty.
    if (data['isAnonymous'] == true) {
      _lastMintRejected = true;
      return null;
    }
    final expires = data['accessTokenExpirationTimestampMs'];
    return (
      token: token,
      expiresAt: expires is num
          ? expires.toInt()
          : DateTime.now().millisecondsSinceEpoch +
              const Duration(hours: 1).inMilliseconds,
      clientId: data['clientId']?.toString(),
    );
  }

  /// The signed mint: TOTP from the web-player bundle, then
  /// /api/token?reason=init&productType=web-player&totp&totpServer&totpVer.
  /// A totpVerExpired answer re-reads the bundle once and retries.
  static Future<({String token, int expiresAt, String? clientId})?>
      _mintSigned(String cookie) async {
    for (final force in [false, true]) {
      try {
        final player = await SpotifyWebPlayer.read(force: force);
        final code = SpotifyWebPlayer.totp(
          player.secretCodes,
          DateTime.now().millisecondsSinceEpoch,
        );
        final uri = Uri.parse('${SpotifyWebPlayer._webPlayer}/api/token')
            .replace(queryParameters: {
          'reason': 'init',
          'productType': 'web-player',
          'totp': code,
          'totpServer': code,
          'totpVer': player.secretVersion.toString(),
        });
        final res = await http.get(uri, headers: {
          'Cookie': 'sp_dc=$cookie',
          'User-Agent': _userAgent,
          'Referer': 'https://open.spotify.com/',
          'App-Platform': 'WebPlayer',
          'Accept': 'application/json',
        }).timeout(_tokenTimeout);
        final data = _parseJson(res);
        if (data?['totpVerExpired'] != null && !force) continue;
        if (res.statusCode == 401 || data?['isAnonymous'] == true) {
          _lastMintRejected = true;
          return null;
        }
        final minted = _readToken(res);
        if (minted != null) return minted;
        if (force) break;
      } on TimeoutException {
        _lastMintTimedOut = true;
        return null;
      } catch (e) {
        LoggerHelper.write('$_tag: signed token mint failed', e);
        return null;
      }
    }
    return null;
  }

  /// The old unsigned request (Cookie + User-Agent only). Kept as a
  /// fallback in case Spotify still answers it for some sessions.
  static Future<({String token, int expiresAt, String? clientId})?>
      _mintBare(String cookie) async {
    try {
      final res = await http.get(
        Uri.parse('${SpotifyWebPlayer._webPlayer}/api/token'),
        headers: {
          'Cookie': 'sp_dc=$cookie',
          'User-Agent': _userAgent,
          'Accept': 'application/json',
        },
      ).timeout(_tokenTimeout);
      if (res.statusCode == 401) {
        _lastMintRejected = true;
        return null;
      }
      return _readToken(res);
    } on TimeoutException {
      _lastMintTimedOut = true;
      return null;
    } catch (e) {
      LoggerHelper.write('$_tag: token mint failed', e);
      return null;
    }
  }

  /// The client token the web player sends as the Client-Token header
  /// alongside the bearer. Best effort: callers send the bearer alone
  /// when this is unavailable.
  static Future<String?> getClientToken() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_clientToken != null && now < _clientTokenExpiresMs - 30000) {
      return _clientToken;
    }
    final token = await getToken();
    if (token == null) return null;
    final clientId = _clientId;
    if (clientId == null || clientId.isEmpty) return null;
    try {
      final player = await SpotifyWebPlayer.read();
      final deviceId = await _deviceId();
      final res = await http
          .post(
            Uri.parse('https://clienttoken.spotify.com/v1/clienttoken'),
            headers: {
              'Accept': 'application/json',
              // No charset suffix: clienttoken 400s on it.
              'Content-Type': 'application/json',
              // BitChord sends its browser UA here; without any UA the
              // mint can be refused, and every Pathfinder/canvaz call
              // then goes out with the bearer alone — which api.spotify.com
              // and spclient answer with a 429.
              'User-Agent': _userAgent,
            },
            body: jsonEncode({
              'client_data': {
                'client_version': player.clientVersion,
                'client_id': clientId,
                'js_sdk_data': {
                  'device_brand': 'unknown',
                  'device_model': 'unknown',
                  'os': 'android',
                  'os_version': 'unknown',
                  'device_id': deviceId,
                  'device_type': 'smartphone',
                },
              },
            }),
          )
          .timeout(_tokenTimeout);
      if (res.statusCode != 200) return null;
      final data = _parseJson(res);
      if (data?['response_type'] != 'RESPONSE_GRANTED_TOKEN_RESPONSE') {
        return null;
      }
      final granted = data?['granted_token'] as Map?;
      final clientToken = granted?['token']?.toString();
      if (clientToken == null || clientToken.isEmpty) return null;
      final expiresAfter = granted?['expires_after_seconds'];
      _clientToken = clientToken;
      _clientTokenExpiresMs = now +
          (expiresAfter is num ? expiresAfter.toInt() : 3600) * 1000;
      return _clientToken;
    } catch (e) {
      LoggerHelper.write('$_tag: client token mint failed', e);
      return null;
    }
  }

  static Future<String> _deviceId() async {
    final stored = await LocalJsonStore.read(_deviceIdKey);
    if (stored is String && stored.length == 32) return stored;
    final random = math.Random.secure();
    final id = List<int>.generate(16, (_) => random.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    await LocalJsonStore.write(_deviceIdKey, id);
    return id;
  }

  static Map<String, dynamic>? _parseJson(http.Response res) {
    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static void invalidateToken() {
    _token = null;
    _tokenExpiresMs = 0;
    _clientToken = null;
    _clientTokenExpiresMs = 0;
  }

  /// The last connection-test summary, saved so Settings can show it
  /// after leaving the screen: the result otherwise lives only in tile
  /// state, and "it said it works" could never be checked afterwards.
  static const _lastTestKey = 'spotify_canvas_last_test_v1';

  static Future<void> _saveLastTest(
    SpotifyTestReport report,
    int withCanvas,
    int total,
  ) async {
    try {
      await LocalJsonStore.write(_lastTestKey, {
        'result': report.result.name,
        'withCanvas': withCanvas,
        'total': total,
        'clientTokenMinted': report.clientTokenMinted,
        'bundleComplete': report.bundleComplete,
        'timedOut': report.timedOut,
        'at': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  /// The saved last test, or null when no test has ever run on this phone.
  static Future<
    ({
      SpotifyTestResult result,
      int withCanvas,
      int total,
      bool clientTokenMinted,
      bool bundleComplete,
      bool timedOut,
    })?
  >
  lastTest() async {
    try {
      final raw = await LocalJsonStore.read(_lastTestKey);
      if (raw is! Map) return null;
      final result = SpotifyTestResult.values.firstWhere(
        (r) => r.name == raw['result'],
        orElse: () => SpotifyTestResult.networkError,
      );
      return (
        result: result,
        withCanvas: (raw['withCanvas'] as num?)?.toInt() ?? 0,
        total: (raw['total'] as num?)?.toInt() ?? 0,
        clientTokenMinted: raw['clientTokenMinted'] == true,
        bundleComplete: raw['bundleComplete'] == true,
        timedOut: raw['timedOut'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearLastTest() async {
    try {
      await LocalJsonStore.delete(_lastTestKey);
    } catch (_) {}
  }

  static Future<SpotifyTestReport> testConnection() async {
    const empty = SpotifyTestReport(
      result: SpotifyTestResult.networkError,
      tracks: [],
      clientTokenMinted: false,
      bundleComplete: false,
      timedOut: false,
    );
    SpotifyTestReport fail(SpotifyTestResult r) => SpotifyTestReport(
      result: r,
      tracks: const [],
      clientTokenMinted: false,
      bundleComplete: false,
      timedOut: false,
    );
    Future<SpotifyTestReport> saveAndReturn(SpotifyTestReport r) async {
      await _saveLastTest(r, r.withCanvas, r.tracks.length);
      return r;
    }

    final cookie = await getCookie();
    if (cookie == null || cookie.isEmpty) {
      return saveAndReturn(fail(SpotifyTestResult.noCookie));
    }
    try {
      final token = await getToken(forceRefresh: true);
      if (token == null) {
        if (_lastMintRejected) {
          return saveAndReturn(fail(SpotifyTestResult.rejected));
        }
        if (_lastMintTimedOut) {
          return saveAndReturn(fail(SpotifyTestResult.timeout));
        }
        return saveAndReturn(fail(SpotifyTestResult.networkError));
      }
      // A token alone proves nothing about search or canvas — that is why
      // the test used to pass while playback showed no canvas. A minted
      // token also clears misses recorded while the lookup was broken, so
      // blocked songs are retried at once instead of waiting out the TTL.
      await SpotifyCanvasArtwork.clearMisses();
      return saveAndReturn(await SpotifyCanvasArtwork.probeSystem());
    } on TimeoutException {
      return saveAndReturn(fail(SpotifyTestResult.timeout));
    } catch (_) {
      return saveAndReturn(empty);
    }
  }
}

class SpotifyCanvasArtwork {
  static const _missesKey = 'spotify_canvas_misses_v1';
  static const _missTtl = Duration(days: 2);

  /// Miss/cache key for ONE track: folded artist + title. Never the
  /// album: an album key let one track's miss block the whole album, and
  /// one track's canvas stand in for every other track of the album.
  static String trackKey(String artist, String title) =>
      'track:${titleKey(artist)}:${titleKey(title)}';

  /// Drops every recorded Spotify miss, so songs blocked by earlier
  /// failures are retried at once. Called when the cookie changes and
  /// when the connection test mints a token. The last-outcome records
  /// go with them: a reason recorded under a broken chain must not
  /// outlive the retry it was recorded for.
  static Future<void> clearMisses() async {
    try {
      await LocalJsonStore.delete(_missesKey);
    } catch (_) {}
    await clearOutcomes();
  }

  /// Last Spotify lookup outcome per track, so the song sheet can say
  /// WHY a song shows another source instead of Spotify. Values:
  /// 'ok' (a canvas was found), 'noCanvas' (Spotify cleanly answered
  /// that this track has no canvas), 'noMatch' (the track was not found
  /// on Spotify), 'noToken' (no token could be minted), 'failed' (the
  /// lookup or canvas call itself failed). Stored with the HTTP status
  /// when one came back; entries older than the miss TTL are ignored.
  static const _outcomesKey = 'spotify_canvas_last_outcome_v1';
  static const _outcomeTtl = Duration(days: 2);

  static Future<Map<String, dynamic>?> lastOutcomeFor(String key) async {
    try {
      final raw = await LocalJsonStore.read(_outcomesKey);
      if (raw is! Map) return null;
      final entry = raw[key];
      if (entry is! Map) return null;
      final at = (entry['at'] as num?)?.toInt() ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - at >
          _outcomeTtl.inMilliseconds) {
        return null;
      }
      return Map<String, dynamic>.from(entry);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _recordOutcome(
    String key,
    String outcome, [
    int? status,
  ]) async {
    try {
      final raw = await LocalJsonStore.read(_outcomesKey);
      final map = raw is Map
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{};
      final now = DateTime.now().millisecondsSinceEpoch;
      map.removeWhere((_, v) {
        final at = (v is Map ? (v['at'] as num?)?.toInt() : null) ?? 0;
        return now - at > _outcomeTtl.inMilliseconds;
      });
      map[key] = {
        'outcome': outcome,
        if (status != null) 'status': status,
        'at': now,
      };
      if (map.length > 500) {
        final keys = map.keys.toList();
        for (final k in keys.take(map.length - 500)) {
          map.remove(k);
        }
      }
      await LocalJsonStore.write(_outcomesKey, map);
    } catch (_) {}
  }

  static Future<void> clearOutcomes() async {
    try {
      await LocalJsonStore.delete(_outcomesKey);
    } catch (_) {}
  }

  /// Five tracks that all have a canvas on Spotify, probed one by one
  /// (never in parallel: five simultaneous lookups invite a 429).
  /// Judging the whole system on one song was wrong twice: a single
  /// probe track can itself be the problem (a version with no canvas, a
  /// wrong match), and then the Test condemns a working system — or, if
  /// that one track happens to work, passes a broken one. Never consults
  /// or records misses.
  static const _probeTracks = <({String artist, String title, String album})>[
    (artist: 'The Weeknd', title: 'Blinding Lights', album: 'After Hours'),
    (artist: 'Harry Styles', title: 'As It Was', album: "Harry's House"),
    (
      artist: 'Miley Cyrus',
      title: 'Flowers',
      album: 'Endless Summer Vacation',
    ),
    (artist: 'Sam Smith', title: 'Unholy', album: 'Gloria'),
    (artist: 'Dua Lipa', title: 'Levitating', album: 'Future Nostalgia'),
  ];

  /// Verifies the whole search + canvas chain against every probe track
  /// and reports, per track, which stage failed and with which HTTP
  /// status — so the next diagnosis runs on evidence, not on another
  /// guess about one song. The run is capped at 120 s: on timeout the
  /// report carries the tracks checked so far plus the timedOut flag.
  static Future<SpotifyTestReport> probeSystem() async {
    final clientToken = await SpotifyCanvasAuth.getClientToken();
    final player = await SpotifyWebPlayer.read();
    final results = <SpotifyProbeTrack>[];
    var timedOut = false;
    Future<void> run() async {
      for (final t in _probeTracks) {
        results.add(
          await _probeTrack(
            artist: t.artist,
            title: t.title,
            album: t.album,
          ),
        );
      }
    }

    await run().timeout(
      const Duration(seconds: 120),
      onTimeout: () {
        timedOut = true;
      },
    );
    final foundSearch = results.any((r) => r.trackId != null);
    final withCanvas = results.where((r) => r.hasCanvas).length;
    final result = withCanvas > 0
        ? SpotifyTestResult.ok
        : foundSearch
        ? SpotifyTestResult.canvasFailed
        : SpotifyTestResult.searchFailed;
    return SpotifyTestReport(
      result: result,
      tracks: results,
      clientTokenMinted: clientToken != null,
      bundleComplete: player.complete,
      timedOut: timedOut,
    );
  }

  /// One probe track, through the same two stages playback uses: search
  /// (Pathfinder, then v1 when it does not answer or finds nothing),
  /// then canvas (Pathfinder, then canvaz when it does not answer or
  /// answers without a playable URL).
  static Future<SpotifyProbeTrack> _probeTrack({
    required String artist,
    required String title,
    required String album,
  }) async {
    var (trackId, searchAnswered, searchStatus) =
        await _searchTrackPathfinder(
          artist: artist,
          title: title,
          album: album,
        );
    String? searchVia;
    if (!searchAnswered || trackId == null) {
      final token = await SpotifyCanvasAuth.getToken();
      if (token != null) {
        final (id2, answered2, status2) = await _searchTrackV1(
          artist: artist,
          title: title,
          album: album,
          token: token,
        );
        if (answered2) {
          trackId = id2;
          searchStatus = status2;
          searchVia = 'v1';
        } else {
          searchStatus = status2;
        }
      }
    } else {
      searchVia = 'Pathfinder';
    }
    if (trackId == null) {
      return SpotifyProbeTrack(
        artist: artist,
        title: title,
        searchStatus: searchStatus,
        searchVia: searchVia,
        pathfinder: const SpotifyProbeStage(answered: false),
        canvazAttempted: false,
        canvaz: const SpotifyProbeStage(answered: false),
      );
    }
    final (canvasUrlPf, pfAnswered, pfStatus, pfDetail) =
        await _fetchCanvasPathfinder(trackId);
    var canvasUrl = canvasUrlPf;
    String? canvasVia;
    var canvazAttempted = false;
    var canvazStage = const SpotifyProbeStage(answered: false);
    if (canvasUrl != null) {
      canvasVia = 'Pathfinder';
    } else {
      final token = await SpotifyCanvasAuth.getToken();
      if (token != null) {
        canvazAttempted = true;
        final (url2, answered2, status2) = await _fetchCanvasUrl(
          trackId,
          token,
        );
        canvazStage = SpotifyProbeStage(answered: answered2, status: status2);
        if (url2 != null) {
          canvasUrl = url2;
          canvasVia = 'canvaz';
        }
      }
    }
    return SpotifyProbeTrack(
      artist: artist,
      title: title,
      trackId: trackId,
      searchStatus: searchStatus,
      searchVia: searchVia,
      pathfinder: SpotifyProbeStage(
        answered: pfAnswered,
        status: pfStatus,
        detail: pfDetail,
      ),
      canvazAttempted: canvazAttempted,
      canvaz: canvazStage,
      canvasVia: canvasVia,
      canvasUrl: canvasUrl,
    );
  }

  static Future<bool> _isKnownMiss(String key) async {
    try {
      final misses = await LocalJsonStore.read(_missesKey);
      if (misses is! Map) return false;
      final until = misses[key];
      if (until is num &&
          DateTime.now().millisecondsSinceEpoch < until.toInt()) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  static Future<void> _recordMiss(String key) async {
    try {
      final misses = await LocalJsonStore.read(_missesKey);
      final map = misses is! Map
          ? <String, int>{}
          : Map<String, int>.from(
              misses.map((k, v) => MapEntry(k.toString(), (v as num).toInt())),
            );
      final now = DateTime.now().millisecondsSinceEpoch;
      map.removeWhere((_, v) => now > v);
      map[key] = now + _missTtl.inMilliseconds;
      if (map.length > 500) {
        final keys = map.keys.toList()..sort((a, b) => map[a]!.compareTo(map[b]!));
        for (final k in keys.take(map.length - 500)) {
          map.remove(k);
        }
      }
      await LocalJsonStore.write(_missesKey, map);
    } catch (_) {}
  }

  /// The canvas mp4 URL for the track, or null. [key] must be a per-track
  /// key ([trackKey]): an album key would let one track's miss block the
  /// whole album. A miss is recorded ONLY when the track was positively
  /// identified and the canvas query cleanly answered "no canvas for this
  /// track" — never when no track was identified, and never when a call
  /// itself failed. Set [useMissCache]/[recordMiss] false to bypass the
  /// miss logic (the connection-test probe).
  static Future<String?> findCanvasUrl({
    required String key,
    required String artist,
    required String title,
    String? album,
    Duration? duration,
    bool useMissCache = true,
    bool recordMiss = true,
  }) async {
    if (artist.trim().isEmpty || title.trim().isEmpty) return null;
    if (useMissCache && await _isKnownMiss(key)) return null;
    final token = await SpotifyCanvasAuth.getToken();
    if (token == null) {
      await _recordOutcome(key, 'noToken');
      return null;
    }

    // 1. Find the track: Pathfinder first; v1/search when Pathfinder
    // does not answer at all (a clean no-match falls through to v1 too).
    // A failed lookup proves nothing, so no miss is recorded for it.
    var (trackId, searchAnswered, searchStatus) =
        await _searchTrackPathfinder(
          artist: artist,
          title: title,
          album: album,
          duration: duration,
        );
    if (!searchAnswered) {
      int? status;
      (trackId, searchAnswered, status) = await _searchTrackV1(
        artist: artist,
        title: title,
        album: album,
        duration: duration,
        token: token,
      );
      if (!searchAnswered) {
        await _recordOutcome(key, 'failed', status ?? searchStatus);
        return null;
      }
    } else if (trackId == null) {
      int? status;
      (trackId, searchAnswered, status) = await _searchTrackV1(
        artist: artist,
        title: title,
        album: album,
        duration: duration,
        token: token,
      );
      if (!searchAnswered) {
        await _recordOutcome(key, 'failed', status ?? searchStatus);
        return null;
      }
    }
    if (trackId == null) {
      await _recordOutcome(key, 'noMatch');
      return null;
    }

    // 2. Fetch the canvas: Pathfinder first; the canvaz cache when
    // Pathfinder does not answer at all, or answers with a video canvas
    // that carries no playable mp4 URL (fileId only).
    var (canvasUrl, canvasAnswered, canvasStatus, _) =
        await _fetchCanvasPathfinder(
          trackId,
        );
    if (!canvasAnswered) {
      (canvasUrl, canvasAnswered, canvasStatus) =
          await _fetchCanvasUrl(trackId, token);
      if (!canvasAnswered) {
        await _recordOutcome(key, 'failed', canvasStatus);
        return null;
      }
    } else if (canvasUrl == null) {
      (canvasUrl, canvasAnswered, canvasStatus) =
          await _fetchCanvasUrl(trackId, token);
      if (!canvasAnswered) {
        await _recordOutcome(key, 'failed', canvasStatus);
        return null;
      }
    }
    if (canvasUrl == null) {
      if (recordMiss) await _recordMiss(key);
      await _recordOutcome(key, 'noCanvas');
      return null;
    }
    await _recordOutcome(key, 'ok');
    return canvasUrl;
  }

  /// One Pathfinder call. Returns the decoded body plus the HTTP status
  /// (null when the call threw before answering). A null body means the
  /// query could not be answered (network, 401 after one retry, or a
  /// persisted-query hash the bundle no longer knows); the status is what
  /// the probe reports, so a 429 does not look like "no canvas".
  static Future<(Map<String, dynamic>?, int?)> _gql(
    String operation,
    Map<String, dynamic> variables, {
    bool retried = false,
  }) async {
    final token = await SpotifyCanvasAuth.getToken();
    if (token == null) return (null, null);
    final player = await SpotifyWebPlayer.read();
    final clientToken = await SpotifyCanvasAuth.getClientToken();
    try {
      final res = await http
          .post(
            Uri.parse('https://api-partner.spotify.com/pathfinder/v2/query'),
            headers: {
              'Authorization': 'Bearer $token',
              'Accept': 'application/json',
              'Content-Type': 'application/json;charset=UTF-8',
              'App-Platform': 'WebPlayer',
              'User-Agent': _userAgent,
              'Referer': 'https://open.spotify.com/',
              'Accept-Language': 'en',
              if (clientToken != null) 'Client-Token': clientToken,
            },
            body: jsonEncode({
              'variables': variables,
              'operationName': operation,
              'extensions': {
                'persistedQuery': {
                  'version': 1,
                  'sha256Hash': player.hashes[operation],
                },
              },
            }),
          )
          .timeout(_tokenTimeout);
      if (res.statusCode == 401 && !retried) {
        SpotifyCanvasAuth.invalidateToken();
        return _gql(operation, variables, retried: true);
      }
      final body = SpotifyCanvasAuth._parseJson(res);
      final errors = (body?['errors'] as List?)
              ?.map((e) => (e as Map?)?['message']?.toString() ?? '')
              .toList() ??
          const <String>[];
      if (errors.any(
              (m) => m.toLowerCase().contains('persistedquerynotfound')) &&
          !retried) {
        // The pinned hashes are stale: re-read the bundle and retry once.
        await SpotifyWebPlayer.read(force: true);
        return _gql(operation, variables, retried: true);
      }
      if (res.statusCode != 200 || body == null) {
        return (null, res.statusCode);
      }
      if (errors.isNotEmpty && body['data'] == null) {
        return (null, res.statusCode);
      }
      return (body, res.statusCode);
    } catch (e) {
      LoggerHelper.write('$_tag: pathfinder $operation failed', e);
      return (null, null);
    }
  }

  /// Pathfinder searchTracks. Returns (trackId, answered, status).
  /// `answered` is false only when the query itself failed (transient);
  /// a clean answer with no strict match is (null, true, status) and
  /// becomes a miss.
  static Future<(String?, bool, int?)> _searchTrackPathfinder({
    required String artist,
    required String title,
    String? album,
    Duration? duration,
  }) async {
    final (root, status) = await _gql('searchTracks', {
      'searchTerm': '$artist $title'.trim(),
      'offset': 0,
      'limit': 10,
      'numberOfTopResults': 5,
      'includeAudiobooks': false,
      'includePreReleases': false,
      'includeAuthors': false,
    });
    if (root == null) return (null, false, status);
    final items = (root['data']?['searchV2']?['tracksV2']?['items'] as List?)
            ?.whereType<Map>() ??
        const [];
    for (final entry in items) {
      final data = entry['item']?['data'] as Map?;
      if (data == null) continue;
      final uri = data['uri']?.toString() ?? '';
      final rTitle = data['name']?.toString() ?? '';
      final artists = (data['artists']?['items'] as List?)?.whereType<Map>() ??
          const [];
      final rArtist = artists
          .map((a) => (a['profile'] as Map?)?['name']?.toString() ?? '')
          .where((s) => s.isNotEmpty)
          .join(', ');
      final rAlbum = (data['albumOfTrack'] as Map?)?['name']?.toString() ?? '';
      final durMs = (data['trackDuration']?['totalMilliseconds'] as num?) ??
          (data['duration']?['totalMilliseconds'] as num?);
      if (!strictMatch(
        wantArtist: artist,
        resultArtist: rArtist,
        wantAlbum: album,
        resultAlbum: rAlbum.isEmpty ? null : rAlbum,
        wantTitle: title,
        resultTitle: rTitle,
        wantDuration: duration,
        resultDuration: msDuration(durMs),
      )) {
        continue;
      }
      final id = uri.split(':').last;
      if (id.isNotEmpty) return (id, true, status);
    }
    return (null, true, status);
  }

  /// Pathfinder canvas query. Returns (canvasUrl, answered, status,
  /// detail). A video canvas can come back with only a fileId and no
  /// plain mp4 `url` (the web player plays those through its own video
  /// player): that is (null, true, status, detail) here, and the caller
  /// falls back to canvaz-cache, which hands out the plain `.cnvs.mp4`.
  /// The detail says what the canvas object actually contained, so the
  /// probe can tell a fileId-only canvas apart from "no canvas at all".
  static Future<(String?, bool, int?, String?)> _fetchCanvasPathfinder(
    String trackId,
  ) async {
    final (root, status) = await _gql(
      'canvas',
      {'trackUri': 'spotify:track:$trackId'},
    );
    if (root == null) return (null, false, status, null);
    final trackUnion = root['data']?['trackUnion'];
    // No track object at all is not "no canvas": the query or the token
    // was rejected downstream, and recording that as a miss would block
    // the track for two days on a failure, not on a fact.
    if (trackUnion == null) return (null, false, status, null);
    final canvas = trackUnion['canvas'];
    if (canvas is! Map) return (null, true, status, 'sin canvas');
    final url = canvas['url']?.toString();
    final detail =
        'tipo=${canvas['type']?.toString() ?? '?'} '
        'fileId=${canvas['fileId']?.toString() ?? '?'} '
        'url=${url ?? '?'}';
    if (url != null &&
        url.startsWith('https://') &&
        RegExp(r'\.mp4(?:[?#]|$)', caseSensitive: false).hasMatch(url)) {
      return (url, true, status, detail);
    }
    return (null, true, status, detail);
  }

  /// v1/search fallback (kept: it still answers some sessions, and it is
  /// what the previous release used).
  static Future<(String?, bool, int?)> _searchTrackV1({
    required String artist,
    required String title,
    String? album,
    Duration? duration,
    required String token,
  }) async {
    try {
      final clientToken = await SpotifyCanvasAuth.getClientToken();
      final res = await http
          .get(
            Uri.https('api.spotify.com', '/v1/search', {
              'q': '$artist $title'.trim(),
              'type': 'track',
              'limit': '5',
            }),
            headers: {
              'Authorization': 'Bearer $token',
              'User-Agent': _userAgent,
              'Accept': 'application/json',
              if (clientToken != null) 'Client-Token': clientToken,
            },
          )
          .timeout(_tokenTimeout);
      if (res.statusCode == 401) {
        SpotifyCanvasAuth.invalidateToken();
        final fresh = await SpotifyCanvasAuth.getToken();
        if (fresh == null) return (null, false, res.statusCode);
        return _searchTrackV1(
          artist: artist,
          title: title,
          album: album,
          duration: duration,
          token: fresh,
        );
      }
      if (res.statusCode == 429 || res.statusCode >= 500) {
        return (null, false, res.statusCode);
      }
      if (res.statusCode != 200) return (null, false, res.statusCode);
      final data = SpotifyCanvasAuth._parseJson(res);
      final items =
          (data?['tracks']?['items'] as List?)?.whereType<Map>() ?? const [];
      for (final item in items) {
        final rTitle = item['name']?.toString() ?? '';
        final artists = (item['artists'] as List?)?.whereType<Map>() ?? const [];
        final rArtist = artists
            .map((a) => a['name']?.toString() ?? '')
            .where((s) => s.isNotEmpty)
            .join(', ');
        final rAlbum = (item['album'] as Map?)?['name']?.toString() ?? '';
        if (!strictMatch(
          wantArtist: artist,
          resultArtist: rArtist,
          wantAlbum: album,
          resultAlbum: rAlbum.isEmpty ? null : rAlbum,
          wantTitle: title,
          resultTitle: rTitle,
          wantDuration: duration,
          resultDuration: msDuration(item['duration_ms']),
        )) {
          continue;
        }
        final id = item['id']?.toString() ?? '';
        if (id.isNotEmpty) return (id, true, res.statusCode);
      }
      return (null, true, res.statusCode);
    } catch (e) {
      LoggerHelper.write('$_tag: search failed', e);
      return (null, false, null);
    }
  }

  /// The iOS app user agent spclient expects: it gates canvaz-cache to
  /// Spotify's own apps by user agent and turns the web player's UA away
  /// (BitChord's SpotifyCanvas.SPOTIFY_APP_UA).
  static const _spclientUserAgent =
      'Spotify/9.0.34.593 iOS/18.4 (iPhone15,3)';

  /// Minimal protobuf varint writer (hand-rolled: the message shapes are
  /// tiny — one string in, a handful of strings out — and pulling in a
  /// protobuf dependency for them is not worth it).
  static Uint8List _protoVarint(int value) {
    final out = <int>[];
    var v = value;
    while (true) {
      final b = v & 0x7f;
      v >>= 7;
      if (v == 0) {
        out.add(b);
        break;
      }
      out.add(b | 0x80);
    }
    return Uint8List.fromList(out);
  }

  static Uint8List _protoLengthDelimited(int field, List<int> payload) {
    final tag = _protoVarint((field << 3) | 2);
    final len = _protoVarint(payload.length);
    return Uint8List.fromList([...tag, ...len, ...payload]);
  }

  /// `CanvasRequest { repeated Track tracks = 1; Track { string track_uri = 1; } }`
  static Uint8List _encodeCanvasRequest(String trackUri) {
    final inner = _protoLengthDelimited(1, utf8.encode(trackUri));
    return _protoLengthDelimited(1, inner);
  }

  /// `CanvasResponse { repeated Canvas canvases = 1; }`,
  /// `Canvas { id = 1; canvas_url = 2; ...; track_uri = 5; }` — only the
  /// fields this needs are read, everything else is skipped.
  static List<({String? id, String url, String? trackUri})>
      _decodeCanvasResponse(Uint8List bytes) {
    final hits = <({String? id, String url, String? trackUri})>[];
    try {
      final r = _ProtoReader(bytes);
      while (!r.isAtEnd) {
        final tag = r.readVarint();
        if (tag == 0) break;
        if ((tag >> 3) == 1 && (tag & 7) == 2) {
          final hit = _decodeCanvas(r.readBytes());
          if (hit != null) hits.add(hit);
        } else {
          r.skipField(tag & 7);
        }
      }
    } catch (_) {
      // A half-parsed response still yields whatever was decoded.
    }
    return hits;
  }

  static ({String? id, String url, String? trackUri})? _decodeCanvas(
    Uint8List bytes,
  ) {
    try {
      String? id;
      String? url;
      String? trackUri;
      final r = _ProtoReader(bytes);
      while (!r.isAtEnd) {
        final tag = r.readVarint();
        if (tag == 0) break;
        final field = tag >> 3;
        final wire = tag & 7;
        if (wire != 2) {
          r.skipField(wire);
          continue;
        }
        final value = utf8.decode(r.readBytes());
        switch (field) {
          case 1:
            id = value;
          case 2:
            url = value;
          case 5:
            trackUri = value;
        }
      }
      if (url == null || url.isEmpty) return null;
      return (id: id, url: url, trackUri: trackUri);
    } catch (_) {
      return null;
    }
  }

  /// canvaz-cache fallback (BitChord's SpotifyCanvas.fetchCanvasViaCanvaz).
  ///
  /// This is NOT a JSON GET: spclient wants a POST with a protobuf body
  /// (`CanvasRequest { tracks: [{track_uri}] }`) and answers protobuf
  /// (`CanvasResponse { canvases: [{id, canvas_url, track_uri}] }`), and it
  /// gates the path to Spotify's own apps by user agent — the web player's
  /// UA is turned away. The old GET with `?ids=` and the web-player UA
  /// never returned anything, so this fallback was dead: and it is the
  /// route that hands out the plain `.cnvs.mp4` for video canvases the
  /// Pathfinder query returns without a playable URL (fileId only). Returns
  /// (url, answered, status): answered is false only when the call itself
  /// failed.
  static Future<(String?, bool, int?)> _fetchCanvasUrl(
    String trackId,
    String token,
  ) async {
    try {
      final clientToken = await SpotifyCanvasAuth.getClientToken();
      final res = await http
          .post(
            Uri.https(
              'spclient.wg.spotify.com',
              '/canvaz-cache/v0/canvases',
            ),
            headers: {
              'Authorization': 'Bearer $token',
              'User-Agent': _spclientUserAgent,
              'Accept': 'application/protobuf',
              'Content-Type': 'application/protobuf',
              'Accept-Language': 'en',
              if (clientToken != null) 'Client-Token': clientToken,
            },
            body: _encodeCanvasRequest('spotify:track:$trackId'),
          )
          .timeout(_tokenTimeout);
      if (res.statusCode == 401) {
        SpotifyCanvasAuth.invalidateToken();
        final fresh = await SpotifyCanvasAuth.getToken();
        if (fresh == null) return (null, false, res.statusCode);
        return _fetchCanvasUrl(trackId, fresh);
      }
      if (res.statusCode != 200) return (null, false, res.statusCode);
      final bytes = res.bodyBytes;
      final hits = _decodeCanvasResponse(bytes);
      final wantUri = 'spotify:track:$trackId';
      for (final hit in hits) {
        if (hit.trackUri == wantUri && hit.url.isNotEmpty) {
          return (hit.url, true, res.statusCode);
        }
      }
      for (final hit in hits) {
        if (hit.url.isNotEmpty) return (hit.url, true, res.statusCode);
      }
      // Last resort: a *.cnvs.mp4 URL sitting in the raw bytes as plain
      // UTF-8, so a clip is still found if a protobuf field number above
      // turns out to be stale.
      final fallback = RegExp(
        r'https://[^\s"\x00-\x1F]+\.cnvs\.mp4',
      ).firstMatch(latin1.decode(bytes))?.group(0);
      if (fallback != null && fallback.isNotEmpty) {
        return (fallback, true, res.statusCode);
      }
      return (null, true, res.statusCode);
    } catch (e) {
      LoggerHelper.write('$_tag: canvas fetch failed', e);
      return (null, false, null);
    }
  }
}

/// Minimal protobuf reader: varints, length-delimited blobs, field
/// skipping. Throws FormatException on truncated or malformed input; callers
/// catch it and keep whatever was decoded so far.
class _ProtoReader {
  _ProtoReader(this.bytes);

  final Uint8List bytes;
  int pos = 0;

  bool get isAtEnd => pos >= bytes.length;

  int readVarint() {
    var result = 0;
    var shift = 0;
    while (pos < bytes.length) {
      final b = bytes[pos++];
      result |= (b & 0x7f) << shift;
      if ((b & 0x80) == 0) return result;
      shift += 7;
      if (shift > 63) throw const FormatException('varint too long');
    }
    throw const FormatException('truncated varint');
  }

  Uint8List readBytes() {
    final len = readVarint();
    if (len < 0 || pos + len > bytes.length) {
      throw const FormatException('truncated field');
    }
    final out = bytes.sublist(pos, pos + len);
    pos += len;
    return out;
  }

  void skipField(int wire) {
    switch (wire) {
      case 0:
        readVarint();
      case 1:
        pos += 8;
      case 2:
        pos += readVarint();
      case 5:
        pos += 4;
      default:
        throw FormatException('unknown wire type $wire');
    }
    if (pos > bytes.length) throw const FormatException('overrun');
  }
}

class SpotifyCanvasCookieNotifier extends Notifier<String?> {
  @override
  String? build() {
    SpotifyCanvasAuth.getCookie().then((v) {
      if (v != state) state = v;
    });
    return null;
  }

  Future<void> set(String raw) async {
    await SpotifyCanvasAuth.setCookie(raw);
    state = await SpotifyCanvasAuth.getCookie();
  }

  Future<void> clear() async {
    await SpotifyCanvasAuth.clearCookie();
    state = null;
  }

  Future<SpotifyTestReport> test() => SpotifyCanvasAuth.testConnection();
}

final spotifyCanvasCookieProvider =
    NotifierProvider<SpotifyCanvasCookieNotifier, String?>(
  SpotifyCanvasCookieNotifier.new,
);

/// The last recorded Spotify outcome for one track key, for the song
/// sheet (why a song shows another source instead of Spotify).
final spotifyCanvasOutcomeProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>?, String>((ref, key) async {
      return SpotifyCanvasArtwork.lastOutcomeFor(key);
    });
