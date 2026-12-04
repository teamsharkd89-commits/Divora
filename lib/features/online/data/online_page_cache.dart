import 'package:looper_player/core/services/storage/local_json_store.dart';
import 'package:looper_player/features/online/data/parsers.dart';

/// On-disk cache of whole online collection pages (album / playlist
/// pages, never artist overviews), so an imported YouTube Music playlist
/// opened once online can still open offline. Only the header and the
/// song list are stored — shelves are rebuilt from the network next time
/// — under one key per browseId, with a manifest capping how many pages
/// are kept. Best-effort throughout: a cache failure never throws.
abstract final class OnlinePageCache {
  static const _manifestKey = 'online_page_manifest_v1';

  /// At most this many pages are kept; the oldest is evicted first.
  /// 100 covers a whole library of playlists plus the albums opened by
  /// hand (each page is one small song-list JSON, a few dozen KB).
  static const _maxPages = 100;

  static String _key(String browseId) => 'online_page_v1_$browseId';

  static Future<void> save(String browseId, OnlinePage page) async {
    try {
      if (browseId.isEmpty) return;
      await LocalJsonStore.write(_key(browseId), {
        't': page.title,
        's': page.subtitle,
        'th': page.thumbnail,
        'songs': [for (final s in page.songs) s.toJson()],
      });
      final raw = await LocalJsonStore.read(_manifestKey);
      final manifest = <String>[
        for (final e in (raw as List? ?? const []))
          if (e is String && e.isNotEmpty) e,
      ]..remove(browseId)..add(browseId);
      while (manifest.length > _maxPages) {
        final evicted = manifest.removeAt(0);
        await LocalJsonStore.delete(_key(evicted));
      }
      await LocalJsonStore.write(_manifestKey, manifest);
    } catch (_) {}
  }

  /// The cached page for [browseId], flagged [OnlinePage.cached], or null
  /// when it was never opened online (or the stored JSON is unusable).
  static Future<OnlinePage?> read(String browseId) async {
    try {
      if (browseId.isEmpty) return null;
      final raw = await LocalJsonStore.read(_key(browseId));
      if (raw is! Map) return null;
      final title = raw['t'];
      if (title is! String) return null;
      return OnlinePage(
        title: title,
        subtitle: raw['s'] as String?,
        thumbnail: raw['th'] as String?,
        songs: [
          for (final s in (raw['songs'] as List? ?? const []))
            ?OnlineSong.fromJson(s),
        ],
        cached: true,
      );
    } catch (_) {
      return null;
    }
  }
}
