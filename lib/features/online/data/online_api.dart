import 'dart:async';

import 'package:looper_player/core/utils/logger_helper.dart';
import 'package:looper_player/features/microg/data/account_auth.dart';
import 'package:looper_player/features/online/data/innertube.dart';
import 'package:looper_player/features/online/data/online_page_cache.dart';
import 'package:looper_player/features/online/data/parsers.dart';

/// How many of the requested videos landed in a YouTube Music playlist.
class OnlinePlaylistAddResult {
  const OnlinePlaylistAddResult({required this.added, required this.failed});
  final int added;
  final int failed;
}

/// Thrown when adding to a YouTube Music playlist fails before any video
/// could be added (not signed in, network, endpoint refusal).
class OnlinePlaylistAddException implements Exception {
  OnlinePlaylistAddException(this.message, {this.notSignedIn = false});
  final String message;
  final bool notSignedIn;
  @override
  String toString() => message;
}

/// YouTube Music reads. Search filter params verified November 2026.
/// They travel decoded in the JSON body ("%3D" is only how they look in a
/// URL): Prism sends them decoded, and an encoded value in the body is not
/// a filter YouTube recognises.
abstract final class OnlineApi {
  static const _songs = 'EgWKAQIIAWoKEAkQBRAKEAMQBA==';
  static const _albums = 'EgWKAQIYAWoKEAkQAxAEEAkQBQ==';
  static const _artists = 'EgWKAQIgAWoKEAkQChAFEAMQBA==';
  static const _playlists = 'EgeKAQQoADgBagwQDhAKEAMQBRAJEAQ=';

  /// Cap for long playlist walks (100 rows a page).
  static const _maxPages = 50;

  /// Searches go with the account for the rest of the session once the
  /// account found what the anonymous search didn't (Prism's
  /// SearchAccount). Searches and the account: they go without it, so
  /// they stay out of the account's YouTube search history; but where
  /// YouTube Music needs Premium, its song search comes back empty
  /// without the account, so such a search that comes back empty is
  /// asked once more with the account.
  static bool searchWithAccount = false;

  static InnerTube get _it => InnerTube.instance;

  static Future<(List<OnlineSong>, String?)> searchSongs(
    String query, {
    String? continuation,
    bool automatic = false,
    bool anonymous = false,
  }) async => parseSongSearch(
    await _it.music(
      'search',
      continuation == null
          ? {'query': query, 'params': _songs}
          : {'continuation': continuation},
      automatic: automatic,
      anonymous: anonymous,
    ),
  );

  /// YouTube Music's own "Top result" card and the songs on the same
  /// unfiltered search page. No filter params: the mixed page is what
  /// carries the card.
  static Future<OnlineTopPage> searchTopPage(
    String query, {
    bool automatic = false,
    bool anonymous = false,
  }) async => parseSearchTopPage(
    await _it.music(
      'search',
      {'query': query},
      automatic: automatic,
      anonymous: anonymous,
    ),
  );

  static Future<List<OnlineCollection>> searchCollections(
    String query,
    CollectionKind kind, {
    bool automatic = false,
  }) async =>
      (await searchCollectionsPage(query, kind, automatic: automatic)).$1;

  /// One page of a filtered album / artist / playlist search and its
  /// next-page token.
  static Future<(List<OnlineCollection>, String?)> searchCollectionsPage(
    String query,
    CollectionKind kind, {
    String? continuation,
    bool automatic = false,
    bool anonymous = false,
  }) async {
    final params = switch (kind) {
      CollectionKind.album => _albums,
      CollectionKind.artist => _artists,
      CollectionKind.playlist => _playlists,
    };
    final (cards, token) = parseCollectionSearchPage(
      await _it.music(
        'search',
        continuation == null
            ? {'query': query, 'params': params}
            : {'continuation': continuation},
        automatic: automatic,
        anonymous: anonymous,
      ),
    );
    return (cards.where((c) => c.kind == kind).toList(), token);
  }

  static Future<List<String>> suggestions(String input) async =>
      parseSuggestions(
        await _it.music('music/get_search_suggestions', {'input': input}),
      );

  /// YouTube radio / mix station for any playlist id (RDAMVM, RDAMPL, RDEM, RDAO, RDTMAK).
  static Future<List<OnlineSong>> radioPlaylist(
    String playlistId, {
    String? videoId,
    bool automatic = false,
  }) async {
    final rows = parseRadio(
      await _it.music('next', {
        'playlistId': playlistId,
        'videoId': ?videoId,
        'isAudioOnly': true,
      }, automatic: automatic),
    );
    if (videoId != null) {
      return rows.where((s) => s.videoId != videoId).toList();
    }
    return rows;
  }

  /// YouTube's own "up next" radio for a song (the song itself excluded).
  static Future<List<OnlineSong>> radio(
    String videoId, {
    bool automatic = false,
  }) async =>
      radioPlaylist('RDAMVM$videoId', videoId: videoId, automatic: automatic);

  /// The music video behind a song ([videoId] an audio track), from the
  /// Song / Video toggle of its watch page; null when it has none.
  static Future<String?> videoCounterpart(
    String videoId, {
    bool automatic = true,
  }) async => parseCounterpart(
    await _it.music('next', {'videoId': videoId}, automatic: automatic),
    videoId,
  );

  /// Album, year, credits and type of one song (for downloads' tags).
  static Future<OnlineSong?> details(String videoId) async => parseSongDetails(
    await _it.music('next', {'videoId': videoId, 'isAudioOnly': true}),
    videoId,
  );

  /// YouTube Music home (or one mood of it, by [params]): its shelves in
  /// page order and the mood chips. Signed in, the personal shelves (Speed
  /// dial, Quick picks, Forgotten favourites, Albums for you...) are spread
  /// over several continuation pages, so up to [pages] are read.
  static Future<(List<OnlineShelf>, List<OnlineMood>, String?)> home({
    String? params,
    int pages = 2,
    bool automatic = false,
  }) async {
    final first = await _it.music('browse', {
      'browseId': 'FEmusic_home',
      'params': ?params,
    }, automatic: automatic);
    final shelves = parseShelves(first);
    var token = homeContinuation(first);
    for (var i = 1; i < pages && token != null; i++) {
      try {
        final next = await _it.music('browse', {
          'continuation': token,
        }, automatic: automatic);
        shelves.addAll(parseShelves(next));
        token = homeContinuation(next);
      } catch (_) {
        break; // what loaded is enough to show
      }
    }
    return (shelves, parseMoods(first), token);
  }

  /// The next page of home shelves after [home], with its own next token.
  static Future<(List<OnlineShelf>, String?)> homeMore(
    String continuation, {
    bool automatic = false,
  }) async {
    final json = await _it.music('browse', {
      'continuation': continuation,
    }, automatic: automatic);
    return (parseShelves(json), homeContinuation(json));
  }

  /// A list page walked up to [pages] pages: the account's library lists
  /// (`FEmusic_liked_playlists`, `FEmusic_liked_albums`,
  /// `FEmusic_library_corpus_artists`), Liked Music (`VLLM`) or a shelf's
  /// "More" page. Later pages are paced so bulk reads stay gentle.
  static Future<OnlineShelf> listItems(
    String browseId,
    String title, {
    String? params,
    int pages = 1,
    bool automatic = false,
  }) async {
    var json = await _it.music('browse', {
      'browseId': browseId,
      'params': ?params,
    }, automatic: automatic);
    final songs = <OnlineSong>[];
    final cards = <OnlineCollection>[];
    final seen = <String>{};
    for (var i = 0; ; i++) {
      final page = parseListItems(json, title);
      final before = seen.length;
      songs.addAll(page.songs.where((s) => seen.add(s.videoId)));
      cards.addAll(page.collections.where((c) => seen.add(c.browseId)));
      final token = listContinuation(json);
      // A page that adds nothing means YouTube is repeating itself.
      if (token == null || i + 1 >= pages || seen.length == before) break;
      await Future<void>.delayed(const Duration(milliseconds: 800));
      try {
        json = await _it.music('browse', {
          'continuation': token,
        }, automatic: automatic);
      } catch (_) {
        break;
      }
    }
    return OnlineShelf(
      title,
      songs: songs,
      collections: cards,
      moreBrowseId: browseId,
      moreParams: params,
    );
  }

  /// One page of a list or shelf "More" page with its continuation token.
  static Future<(OnlineShelf shelf, String? continuation)> listPage(
    String? browseId,
    String title, {
    String? params,
    String? continuation,
    bool automatic = false,
  }) async {
    final body = <String, dynamic>{
      if (continuation != null)
        'continuation': continuation
      else ...{
        'browseId': ?browseId,
        'params': ?params,
      },
    };
    final json = await _it.music('browse', body, automatic: automatic);
    final shelf = parseListItems(json, title);
    final token = listContinuation(json);
    return (shelf, token);
  }

  /// An album, playlist or artist page, with a long playlist walked to its
  /// end (or [_maxPages]). A failed later page keeps what was loaded.
  /// A successfully fetched page with songs is also saved to
  /// [OnlinePageCache] (except artist overviews, whose browseId starts
  /// with `UC`), so it can open offline later. Caching never breaks the
  /// fetch: it runs unawaited and swallows its own errors.
  static Future<OnlinePage> page(
    String browseId, {
    bool automatic = false,
  }) async {
    final result = await _fetchPage(browseId, automatic: automatic);
    if (result.songs.isNotEmpty && !browseId.startsWith('UC')) {
      unawaited(OnlinePageCache.save(browseId, result).catchError((_) {}));
    }
    return result;
  }

  static Future<OnlinePage> _fetchPage(
    String browseId, {
    bool automatic = false,
  }) async {
    final page = parsePage(
      await _it.music('browse', {'browseId': browseId}, automatic: automatic),
    );
    var token = page.continuation;
    if (browseId.startsWith('UC')) {
      // For artists: YouTube Music only puts 5 songs on the overview shelf.
      // Fetch the "Top songs" playlist from bottomEndpoint to load the full list.
      if (page.moreSongsBrowseId != null) {
        try {
          final moreShelf = await listItems(
            page.moreSongsBrowseId!,
            page.title,
            params: page.moreSongsParams,
            pages: _maxPages,
            automatic: true,
          );
          if (moreShelf.songs.isNotEmpty) {
            final seen = {for (final s in page.songs) s.videoId};
            final allSongs = [
              ...page.songs,
              ...moreShelf.songs.where((s) => seen.add(s.videoId)),
            ];
            return OnlinePage(
              title: page.title,
              subtitle: page.subtitle,
              thumbnail: page.thumbnail,
              songs: allSongs,
              shelves: page.shelves,
              continuation: page.continuation,
              moreSongsBrowseId: page.moreSongsBrowseId,
              moreSongsParams: page.moreSongsParams,
            );
          }
        } catch (_) {}
      }
      return page;
    }
    if (token == null) return page;
    final songs = [...page.songs];
    final seen = {for (final s in songs) s.videoId};
    for (var i = 0; i < _maxPages && token != null; i++) {
      try {
        final (more, next) = parsePageContinuation(
          await _it.music('browse', {
            'continuation': token,
          }, automatic: automatic),
          thumbFallback: page.thumbnail,
        );
        // Mixes repeat themselves forever; stop when a page adds nothing.
        final fresh = more.where((s) => seen.add(s.videoId)).toList();
        if (fresh.isEmpty || next == token) break;
        songs.addAll(fresh);
        token = next;
      } catch (_) {
        break;
      }
    }
    return OnlinePage(
      title: page.title,
      subtitle: page.subtitle,
      thumbnail: page.thumbnail,
      songs: songs,
      shelves: page.shelves,
    );
  }

  /// Who YouTube thinks is signed in: a name (null when the call went
  /// through as signed out) and the account's photo URL.
  static Future<({String? name, String? photo})> account() async {
    final json = await _it.music('account/account_menu', {});
    return (name: parseAccountName(json), photo: parseAccountPhoto(json));
  }

  /// The plain lyrics YouTube Music shows for [videoId], or null.
  static Future<String?> lyrics(String videoId) async {
    final browseId = parseLyricsBrowseId(
      await _it.music('next', {
        'videoId': videoId,
        'isAudioOnly': true,
      }, automatic: true),
    );
    if (browseId == null) return null;
    return parseLyrics(
      await _it.music('browse', {'browseId': browseId}, automatic: true),
    );
  }

  /// Adds [videoIds] to a YouTube Music playlist ([collection] as shown in
  /// the library). Only video ids are ever sent, never a fuzzy title match,
  /// so the wrong song can never land in the playlist. Returns how many
  /// videos were added and how many failed.
  ///
  /// Liked Music (`VLLM`/`LM`) is a system playlist that `edit_playlist`
  /// cannot write: liking each video is what adds it there.
  static Future<OnlinePlaylistAddResult> addToPlaylist(
    OnlineCollection collection,
    List<String> videoIds,
  ) async {
    if (videoIds.isEmpty) {
      return const OnlinePlaylistAddResult(added: 0, failed: 0);
    }
    // The write must ride the linked Google account; an unsigned call
    // would only fail at YouTube, so refuse early with a clear error.
    if ((await AccountAuth.instance.headers()).isEmpty) {
      throw OnlinePlaylistAddException(
        'not signed in',
        notSignedIn: true,
      );
    }
    final browseId = collection.browseId;
    if (browseId == 'VLLM' || browseId == 'LM') {
      return _likeVideos(videoIds);
    }
    // User playlists arrive as "VLPL...": the endpoint wants the id
    // without the "VL" prefix.
    final playlistId =
        browseId.startsWith('VL') ? browseId.substring(2) : browseId;
    return _addVideosToPlaylist(playlistId, videoIds);
  }

  /// One `edit_playlist` call with an action per video; if the batch is
  /// refused, retry video by video so one bad video does not lose the rest.
  static Future<OnlinePlaylistAddResult> _addVideosToPlaylist(
    String playlistId,
    List<String> videoIds,
  ) async {
    try {
      final res = await _it.music('browse/edit_playlist', {
        'playlistId': playlistId,
        'actions': [
          for (final id in videoIds)
            {'action': 'ACTION_ADD_VIDEO', 'addedVideoId': id},
        ],
      });
      _checkEditStatus(res);
      return OnlinePlaylistAddResult(added: videoIds.length, failed: 0);
    } catch (e) {
      LoggerHelper.write('OnlineApi: batch add to playlist failed', e);
    }
    var added = 0;
    var failed = 0;
    for (final id in videoIds) {
      try {
        final res = await _it.music('browse/edit_playlist', {
          'playlistId': playlistId,
          'actions': [
            {'action': 'ACTION_ADD_VIDEO', 'addedVideoId': id},
          ],
        });
        _checkEditStatus(res);
        added++;
      } catch (e) {
        LoggerHelper.write('OnlineApi: add to playlist failed', e);
        failed++;
      }
    }
    if (added == 0) {
      throw OnlinePlaylistAddException('add to playlist failed');
    }
    return OnlinePlaylistAddResult(added: added, failed: failed);
  }

  /// `edit_playlist` answers 200 even when it refuses: only an explicit
  /// STATUS_SUCCEEDED counts as added.
  static void _checkEditStatus(Map<String, dynamic> res) {
    final status = res['status'];
    if (status is String && status != 'STATUS_SUCCEEDED') {
      throw InnerTubeException('edit_playlist: $status');
    }
  }

  /// Likes each video, which is how a song joins the Liked Music playlist.
  static Future<OnlinePlaylistAddResult> _likeVideos(
    List<String> videoIds,
  ) async {
    var added = 0;
    var failed = 0;
    for (final id in videoIds) {
      try {
        await _it.music('like/like', {
          'target': {'videoId': id},
          'likeStatus': 'LIKE',
        });
        added++;
      } catch (e) {
        LoggerHelper.write('OnlineApi: like failed', e);
        failed++;
      }
    }
    if (added == 0) {
      throw OnlinePlaylistAddException('like failed');
    }
    return OnlinePlaylistAddResult(added: added, failed: failed);
  }
}

