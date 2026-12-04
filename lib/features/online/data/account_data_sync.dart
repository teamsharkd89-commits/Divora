import 'dart:async';

import 'package:looper_player/core/services/storage/local_json_store.dart';
import 'package:looper_player/core/utils/logger_helper.dart';
import 'package:looper_player/features/microg/data/account_auth.dart';
import 'package:looper_player/features/online/data/online_api.dart';
import 'package:looper_player/features/online/data/online_page_cache.dart';
import 'package:looper_player/features/online/data/parsers.dart';
import 'package:looper_player/features/online/data/taste_profile_store.dart';
import 'package:looper_player/features/online/data/taste_store.dart';

abstract final class AccountDataSync {
  static const _tag = 'AccountDataSync';
  static const accountPlaylistsCacheKey = 'online_account_playlists_v1';
  static const accountArtistsCacheKey = 'online_account_artists_v1';
  static const accountAlbumsCacheKey = 'online_account_albums_v1';
  static const accountFavoritesCacheKey = 'online_account_favorites_v1';
  static const accountHistoryCacheKey = 'online_account_history_v1';

  static bool _syncing = false;

  /// Fetches real user account data from YouTube Music when signed in:
  /// - Subscribed / followed artists (`FEmusic_library_corpus_artists`)
  /// - User and saved playlists (`FEmusic_liked_playlists`)
  /// - Saved albums (`FEmusic_liked_albums`)
  /// - Liked music / favorites (`FEmusic_liked_videos` or `LM`)
  /// - History (`FEmusic_history`)
  ///
  /// Returns the synced account artists so recommendations and taste can be
  /// updated by the caller.
  /// Pages per library list (~100 rows each, paced by [OnlineApi.listItems]).
  static const _pages = 30;

  static Future<OnlineShelf> _likedMusic() async {
    final page = await OnlineApi.page('VLLM', automatic: true);
    if (page.songs.isEmpty) throw StateError('Liked Music came back empty');
    return OnlineShelf('Liked Music', songs: page.songs);
  }

  static Future<List<TasteArtist>> sync({bool force = false}) async {
    final auth = await AccountAuth.instance.headers();
    if (auth.isEmpty) return const [];
    if (_syncing) return const [];
    _syncing = true;

    try {
      final results = await Future.wait([
        OnlineApi.listItems(
          'FEmusic_library_corpus_artists',
          'Artists',
          pages: _pages,
          automatic: true,
        ).catchError((_) => const OnlineShelf('Artists')),
        OnlineApi.listItems(
          'FEmusic_liked_playlists',
          'Playlists',
          pages: _pages,
          automatic: true,
        ).catchError((_) => const OnlineShelf('Playlists')),
        OnlineApi.listItems(
          'FEmusic_liked_albums',
          'Albums',
          pages: _pages,
          automatic: true,
        ).catchError((_) => const OnlineShelf('Albums')),
        // The Liked Music playlist is the list (and count) YouTube Music
        // shows; the library's liked-songs page leaves some out.
        _likedMusic().catchError(
          (_) => OnlineApi.listItems(
            'FEmusic_liked_videos',
            'Liked Music',
            pages: _pages,
            automatic: true,
          ).catchError((_) => const OnlineShelf('Liked Music')),
        ),
        OnlineApi.listItems(
          'FEmusic_history',
          'History',
          pages: _pages,
          automatic: true,
        ).catchError((_) => const OnlineShelf('History')),
      ]);

      final artistsShelf = results[0];
      final playlistsShelf = results[1];
      final albumsShelf = results[2];
      final favoritesShelf = results[3];
      final historyShelf = results[4];

      // Cache account collections
      if (playlistsShelf.collections.isNotEmpty) {
        await LocalJsonStore.write(accountPlaylistsCacheKey, [
          for (final c in playlistsShelf.collections) c.toJson(),
        ]);
        // Every playlist page, not just the ones opened by hand: without
        // this only the playlists the user happened to open online had a
        // cached page, so the rest would not open offline at all.
        _precachePlaylistPages(playlistsShelf.collections);
      }
      if (artistsShelf.collections.isNotEmpty) {
        await LocalJsonStore.write(accountArtistsCacheKey, [
          for (final c in artistsShelf.collections) c.toJson(),
        ]);
      }
      if (albumsShelf.collections.isNotEmpty) {
        await LocalJsonStore.write(accountAlbumsCacheKey, [
          for (final c in albumsShelf.collections) c.toJson(),
        ]);
      }
      if (favoritesShelf.songs.isNotEmpty) {
        await LocalJsonStore.write(accountFavoritesCacheKey, [
          for (final s in favoritesShelf.songs) s.toJson(),
        ]);
      }
      if (historyShelf.songs.isNotEmpty) {
        await LocalJsonStore.write(accountHistoryCacheKey, [
          for (final s in historyShelf.songs) s.toJson(),
        ]);
      }

      if (artistsShelf.collections.isNotEmpty) {
        return [
          for (final c in artistsShelf.collections)
            TasteArtist(c.title, browseId: c.browseId, thumbnail: c.thumbnail),
        ];
      }
      return const [];
    } catch (e) {
      LoggerHelper.write('$_tag: sync failed', e);
      return const [];
    } finally {
      _syncing = false;
    }
  }

  static bool _precaching = false;

  /// Fetches every playlist page in the background so all of the user's
  /// playlists open offline. Pages already cached are skipped, so later
  /// syncs cost almost nothing; each fetch is paced and a failure is
  /// logged per playlist without breaking the rest. Runs detached: the
  /// sync returns right away. Artist pages are skipped, as before, and
  /// Liked Music (a playlist-like list, not in the playlists shelf) is
  /// pre-cached too.
  static void _precachePlaylistPages(List<OnlineCollection> playlists) {
    if (_precaching) return;
    _precaching = true;
    unawaited(
      _precachePlaylistPagesAsync(playlists).whenComplete(() {
        _precaching = false;
      }),
    );
  }

  static Future<void> _precachePlaylistPagesAsync(
    List<OnlineCollection> playlists,
  ) async {
    try {
      for (final c in playlists) {
        if (c.kind != CollectionKind.playlist) continue;
        if (c.browseId.isEmpty || c.browseId.startsWith('UC')) continue;
        try {
          if (await OnlinePageCache.read(c.browseId) != null) continue;
          // page() saves the fetched page to the cache on success.
          await OnlineApi.page(c.browseId, automatic: true);
        } catch (e) {
          LoggerHelper.write('$_tag: pre-cache failed for ${c.title}', e);
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      try {
        if (await OnlinePageCache.read('VLLM') == null) {
          await OnlineApi.page('VLLM', automatic: true);
        }
      } catch (e) {
        LoggerHelper.write('$_tag: pre-cache failed for Liked Music', e);
      }
    } catch (e) {
      LoggerHelper.write('$_tag: playlist pre-cache failed', e);
    }
  }

  static Future<List<OnlineCollection>> getAccountPlaylists() async {
    final raw = await LocalJsonStore.read(accountPlaylistsCacheKey);
    if (raw is! List) return const [];
    return [for (final j in raw) ?OnlineCollection.fromJson(j)];
  }

  static Future<List<OnlineCollection>> getAccountArtists() async {
    final raw = await LocalJsonStore.read(accountArtistsCacheKey);
    if (raw is! List) return const [];
    return [for (final j in raw) ?OnlineCollection.fromJson(j)];
  }

  static Future<List<OnlineCollection>> getAccountAlbums() async {
    final raw = await LocalJsonStore.read(accountAlbumsCacheKey);
    if (raw is! List) return const [];
    return [for (final j in raw) ?OnlineCollection.fromJson(j)];
  }

  static Future<List<OnlineSong>> getAccountFavorites() async {
    final raw = await LocalJsonStore.read(accountFavoritesCacheKey);
    if (raw is! List) return const [];
    return [for (final j in raw) ?OnlineSong.fromJson(j)];
  }

  static Future<List<OnlineSong>> getAccountHistory() async {
    final raw = await LocalJsonStore.read(accountHistoryCacheKey);
    if (raw is! List) return const [];
    return [for (final j in raw) ?OnlineSong.fromJson(j)];
  }

  /// Clears account data caches when signed out.
  static Future<void> clear() async {
    await LocalJsonStore.delete(accountPlaylistsCacheKey);
    await LocalJsonStore.delete(accountArtistsCacheKey);
    await LocalJsonStore.delete(accountAlbumsCacheKey);
    await LocalJsonStore.delete(accountFavoritesCacheKey);
    await LocalJsonStore.delete(accountHistoryCacheKey);
  }
}
