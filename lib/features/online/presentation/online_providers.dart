import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:looper_player/core/utils/refresh_slot.dart';
import 'package:looper_player/core/services/storage/db_service.dart';
import 'package:looper_player/core/services/storage/local_json_store.dart';
import 'package:looper_player/core/motion/scroll_settler.dart';
import 'package:looper_player/core/utils/logger_helper.dart';
import 'package:looper_player/features/microg/domain/auth_state.dart';
import 'package:looper_player/features/microg/presentation/providers/auth_provider.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/library/domain/song_dedupe.dart';
import 'package:looper_player/features/search/domain/artist_credits.dart';
import 'package:looper_player/features/search/domain/mochy_search.dart';
import 'package:looper_player/features/online/data/account_data_sync.dart';
import 'package:looper_player/features/online/data/guest_feed_service.dart';
import 'package:looper_player/features/online/data/innertube.dart';
import 'package:looper_player/features/online/data/offline_online_resolver.dart';
import 'package:looper_player/features/online/data/online_api.dart';
import 'package:looper_player/features/online/data/online_downloader.dart';
import 'package:looper_player/features/online/data/online_page_cache.dart';
import 'package:looper_player/features/online/data/online_playback.dart';
import 'package:looper_player/features/online/data/online_settings.dart';
import 'package:looper_player/features/online/data/parsers.dart';
import 'package:looper_player/features/online/data/recommendation_engine.dart';
import 'package:looper_player/features/online/data/stream_resolver.dart';
import 'package:looper_player/features/online/data/taste_store.dart';
import 'package:looper_player/features/online/data/taste_profile_store.dart';
import 'package:looper_player/features/settings/presentation/providers/settings_notifier.dart';
import 'package:isar_community/isar.dart';

/// Online surfaces show only on the GitHub/desktop build, with online
/// music switched on and the app's Internet mode allowed.
final onlineActiveProvider = Provider<bool>(
  (ref) =>
      onlineAvailable &&
      ref.watch(onlineSettingsProvider.select((s) => s.enabled)) &&
      ref.watch(settingsProvider.select((s) => s.enableInternet)),
);

class OnlineStatusNotifier extends Notifier<OnlineStatus> {
  @override
  OnlineStatus build() {
    final notifier = StreamResolver.instance.statusNotifier;
    void listener() => state = notifier.value;
    notifier.addListener(listener);
    ref.onDispose(() => notifier.removeListener(listener));
    return notifier.value;
  }
}

final onlineStatusProvider =
    NotifierProvider<OnlineStatusNotifier, OnlineStatus>(
      OnlineStatusNotifier.new,
    );

/// Shelf titles that are ours, not YouTube's, localized at display.
const discoverShelf = '@discover';

class OnlineHomeState {
  const OnlineHomeState({
    this.shelves = const [],
    this.forYou = const [],
    this.moods = const [],
    this.activeMood,
    this.loading = false,
    this.error,
    this.continuation,
    this.loadingMore = false,
    this.moreFailed = false,
  });
  final List<OnlineShelf> shelves;
  final List<OnlineSong> forYou;
  final List<OnlineMood> moods;
  final OnlineMood? activeMood;
  final bool loading;
  final Object? error;

  /// Cursor for more YouTube home shelves (load on scroll).
  final String? continuation;
  final bool loadingMore;

  /// The last more-shelves load failed; the footer shows a retry button.
  final bool moreFailed;

  OnlineHomeState copyWith({
    List<OnlineShelf>? shelves,
    List<OnlineSong>? forYou,
    List<OnlineMood>? moods,
    OnlineMood? activeMood,
    bool? loading,
    Object? error,
    bool? loadingMore,
    bool? moreFailed,
  }) => OnlineHomeState(
    shelves: shelves ?? this.shelves,
    forYou: forYou ?? this.forYou,
    moods: moods ?? this.moods,
    activeMood: activeMood ?? this.activeMood,
    loading: loading ?? this.loading,
    error: error,
    continuation: continuation,
    loadingMore: loadingMore ?? this.loadingMore,
    moreFailed: moreFailed ?? this.moreFailed,
  );
}

/// Helper to sort shelves in descending personal/mood relevance:
/// 1. Speed dial
/// 2. For you / Discover / Quick picks / Listen again
/// 3. Trending songs for you
/// 4. Active mood shelves
/// 5. Mixes / My Supermix
/// 6. Forgotten favourites
/// 7. Trending community playlists
/// 8. Albums for you
/// 9. Remaining shelves
int _shelfRelevanceRank(OnlineShelf s, bool hasActiveMood) {
  final t = s.title.toLowerCase().trim();
  if (t.contains('speed dial')) return 0;
  if (s.title == discoverShelf ||
      t.contains('for you') ||
      t.contains('quick picks') ||
      t.contains('listen again')) {
    return 1;
  }
  if (t.contains('radio: inspired') ||
      t.contains('trending song') ||
      (t.contains('trending') && t.contains('for you'))) {
    return 2;
  }
  if (hasActiveMood &&
      !t.contains('community') &&
      !t.contains('album') &&
      !t.contains('forgotten')) {
    return 3;
  }
  if (t.contains('because you listen') ||
      t.contains('supermix') ||
      t.contains('mixes') ||
      t.contains('mix')) {
    return 4;
  }
  if (t.contains('similar to')) {
    return 5;
  }
  if (t.contains('forgotten')) {
    return 6;
  }
  if (t.contains('community playlist') || t.contains('community')) {
    return 7;
  }
  if (t.contains('album')) {
    return 8;
  }
  return 9;
}

/// "Novedades" must feel new, not a repeat of "Para ti" or of songs the
/// user already owns: drop anything that is the same track (cleaned title
/// + credited artist + duration, the same rule the artist page uses) as a
/// For you song or a library song. Known songs go first, so a discover
/// twin of one is dropped, never kept. When fewer than 3 fresh songs
/// would remain, the shelf stays as the engine built it — a familiar shelf
/// beats a wrong or empty one.
Future<List<OnlineSong>> _freshDiscoverSongs(
  List<OnlineSong> discover,
  List<OnlineSong> forYou,
) async {
  if (discover.isEmpty) return discover;
  final known = <Song>[for (final o in forYou) o.toSong()];
  try {
    known.addAll(await DbService.isar.songs.where().findAll());
  } catch (e) {
    LoggerHelper.write('Online home: library read for Novedades failed', e);
  }
  final byPath = {for (final o in discover) o.path: o};
  final merged = dedupeSameSongs([
    ...known,
    for (final o in discover) o.toSong(),
  ]);
  final fresh = [
    for (final s in merged)
      if (byPath.containsKey(s.path)) byPath[s.path]!,
  ];
  return fresh.length >= 3 ? fresh : discover;
}

/// Fallback for "Novedades" when the engine has nothing new (or there is
/// no connection at all): recently added library songs by the user's own
/// artists (played + stated), newest first. Only library rows that came
/// from YouTube (a videoId) can ride in an online shelf; local files stay
/// out. Needs at least 3 songs, or there is no shelf.
Future<List<OnlineSong>> _recentSongsByTopArtists(
  List<String> topArtists,
) async {
  if (topArtists.isEmpty) return const [];
  final recent = await DbService.isar.songs
      .where()
      .sortByDateAddedDesc()
      .limit(200)
      .findAll();
  final mine = <Song>[];
  for (final s in recent) {
    if (s.videoId == null || s.videoId!.isEmpty) continue;
    if (!topArtists.any((a) => songCreditsArtist(s, a))) continue;
    mine.add(s);
  }
  final unique = dedupeSameSongs(mine);
  return [
    for (final s in unique.take(15))
      OnlineSong(
        videoId: s.videoId!,
        title: s.title,
        artist: s.artist,
        album: s.album,
        durationMs: s.duration,
        thumbnail: s.artPath,
        year: s.year,
      ),
  ];
}

/// Online home: "For you" (for Quick picks) and "Discover" from the suggestion
/// analyser, then YouTube Music's own home shelves. Shown from a disk cache at
/// once; refetched automatically at most once each morning, afternoon and
/// evening (Koda: repeated home reloads preceded YouTube's bot check).
class OnlineHomeNotifier extends Notifier<OnlineHomeState> {
  static const _cacheKey = 'online_home_cache';
  static const _loadedAtKey = 'online_home_loaded_at';
  DateTime? _loadedAt;
  bool _built = false;
  Future<void>? _running;

  /// The taste profile relearned since For you was fetched: the next load
  /// may replace it instead of keeping what is on screen.
  bool _tasteChanged = false;

  @override
  OnlineHomeState build() {
    // Riverpod 3 reuses this notifier when the provider is invalidated
    // ("Not interested", taste edits). The state below starts loading, so
    // the next load must really run: a kept _loadedAt skipped it and left
    // the loading line on forever.
    // Only the first build trusts the saved time.
    final savedAt = _built ? null : LocalJsonStore.readSync(_loadedAtKey);
    _built = true;
    _loadedAt = null;
    void onTaste() => unawaited(_applyTaste());
    TasteProfileStore.revision.addListener(onTaste);
    ref.onDispose(() => TasteProfileStore.revision.removeListener(onTaste));
    ref.listen(tasteProvider, (previous, next) {
      if (previous != null && !identical(previous, next)) {
        TasteProfileStore.invalidate();
        LocalJsonStore.delete('online_artists_for_you_v1');
        ref.invalidate(onlineArtistsForYouProvider);
        if (ref.read(onlineActiveProvider)) {
          unawaited(load(force: true));
        }
      }
    });
    final syncCached = _parseCached(LocalJsonStore.readSync(_cacheKey));
    if (syncCached != null && savedAt is int) {
      _loadedAt = DateTime.fromMillisecondsSinceEpoch(savedAt);
    }
    // After build returns: _boot reads state, which throws while the first
    // build runs, and that silently skipped the first load (endless line).
    unawaited(Future.microtask(_boot));
    return syncCached ?? const OnlineHomeState(loading: true);
  }

  OnlineHomeState? _parseCached(dynamic raw) {
    if (raw is List) {
      final cached = [for (final s in raw) ?OnlineShelf.fromJson(s)];
      if (cached.isNotEmpty) {
        return OnlineHomeState(shelves: cached, loading: true);
      }
    } else if (raw is Map) {
      final cachedShelves = [
        for (final s in (raw['shelves'] as List? ?? const []))
          if (s is Map) ?OnlineShelf.fromJson(s),
      ];
      final cachedForYou = [
        for (final s in (raw['forYou'] as List? ?? const []))
          if (s is Map) ?OnlineSong.fromJson(s),
      ];
      final cachedMoods = [
        for (final m in (raw['moods'] as List? ?? const []))
          if (m is Map) ?OnlineMood.fromJson(m),
      ];
      if (cachedShelves.isNotEmpty ||
          cachedForYou.isNotEmpty ||
          cachedMoods.isNotEmpty) {
        return OnlineHomeState(
          shelves: cachedShelves,
          forYou: cachedForYou,
          moods: cachedMoods,
          loading: true,
        );
      }
    }
    return null;
  }

  /// A new taste profile (a few plays, a liked song, a new time of day):
  /// re-order For you right away, then fetch fresh picks once allowed.
  Future<void> _applyTaste() async {
    if (!ref.read(onlineActiveProvider)) return;
    _tasteChanged = true;
    final current = state.forYou;
    if (current.isNotEmpty) {
      try {
        final ranked = await RecommendationEngine.rerank(current);
        if (identical(state.forYou, current)) {
          state = state.copyWith(forYou: ranked);
        }
      } catch (e) {
        LoggerHelper.write('Online home: re-rank failed', e);
      }
    }
    unawaited(load());
  }

  Future<void> _boot() async {
    if (state.shelves.isEmpty) {
      final raw = await LocalJsonStore.read(_cacheKey);
      final cached = _parseCached(raw);
      if (cached != null) {
        state = cached;
      }
    }
    // Turned off since the last run: _load clears the saved shelves.
    if (!ref.read(onlineActiveProvider)) _loadedAt = null;
    if (_loadedThisSlot) {
      state = state.copyWith(loading: false);
      return;
    }
    await load();
  }

  bool get _loadedThisSlot {
    final at = _loadedAt;
    return at != null && refreshSlot(at) == refreshSlot(DateTime.now());
  }

  Future<void> selectMood(OnlineMood? mood) async {
    final newMood = state.activeMood == mood ? null : mood;
    if (newMood != null) await TasteProfileStore.recordMoodPick(newMood.title);
    state = state.copyWith(activeMood: newMood, loading: true);
    // A mood only changes the YouTube shelves: reuse saved searches instead
    // of redoing every For you / Discover search, but still a user request.
    await _load(false, mood: newMood, user: true);
  }

  /// When an automatic load last came back with nothing: the next one waits
  /// a minute instead of redoing every failing search on each trigger.
  DateTime? _failedAt;

  Future<void> load({bool force = false}) {
    if (!force && _loadedThisSlot) return Future.value();
    final failed = _failedAt;
    if (!force &&
        failed != null &&
        DateTime.now().difference(failed) < const Duration(minutes: 1)) {
      state = state.copyWith(loading: false);
      return Future.value();
    }
    return _running ??= _load(
      force,
      mood: state.activeMood,
    ).whenComplete(() => _running = null);
  }

  Future<void> _load(bool force, {OnlineMood? mood, bool? user}) async {
    final automatic = !(user ?? force);
    final active = ref.read(onlineActiveProvider);
    if (!active) {
      state = state.copyWith(
        loading: false,
        shelves: const [],
        forYou: const [],
      );
      return;
    }

    state = state.copyWith(loading: true, activeMood: mood);
    try {
      final isConnected = ref.read(isOnlineConnectedProvider);
      List<OnlineShelf> rawShelves;
      List<OnlineSong> forYouSongs = const [];
      List<OnlineMood> youtubeMoods = const [];
      String? homeToken;

      if (!isConnected && mood == null) {
        // Guest mode: Synthesize home feed from offline library signals
        // Both at once: neither needs the other.
        final ytF = OnlineApi.home(automatic: automatic, pages: 1);
        unawaited(ytF.then((_) {}, onError: (_) {}));
        final guestShelves = await GuestFeedService().buildGuestFeed(
          force: force,
        );
        List<OnlineShelf> ytShelves = const [];
        try {
          final yt = await ytF;
          ytShelves = yt.$1;
          youtubeMoods = yt.$2;
          homeToken = yt.$3;
        } catch (_) {}
        // Exploration shelves from public YouTube home (fixes B18, §7.2)
        rawShelves = [...guestShelves, ...ytShelves];
        // The guest feed has no Discover shelf: offline "Novedades" is
        // recently added library songs by his own artists.
        try {
          final guestProfile = await RecommendationEngine.buildProfile();
          final fresh = await _recentSongsByTopArtists(
            guestProfile.topArtists,
          );
          if (fresh.length >= 3) {
            rawShelves = [
              ...rawShelves,
              OnlineShelf(discoverShelf, songs: fresh),
            ];
          }
        } catch (e) {
          LoggerHelper.write('Online home: offline Novedades failed', e);
        }
      } else {
        // Pull-to-refresh wants new songs; background reloads reuse saved
        // searches longer.
        RecommendationEngine.searchMaxAge = force
            ? const Duration(minutes: 30)
            : const Duration(hours: 6);
        // YouTube home doesn't need the taste profile: start it first so
        // its pages load while the recommendation searches run.
        final ytF = OnlineApi.home(
          params: mood?.params,
          pages: 3,
          automatic: automatic,
        );
        unawaited(ytF.then((_) {}, onError: (_) {}));
        final profile = await RecommendationEngine.buildProfile(force: force);
        final results = await Future.wait([
          RecommendationEngine.forYou(profile),
          RecommendationEngine.discover(profile),
          RecommendationEngine.buildMixShelves(profile.profiles),
        ]);
        List<OnlineShelf> youtubeShelves = const [];
        try {
          final yt = await ytF;
          youtubeShelves = yt.$1;
          youtubeMoods = yt.$2;
          homeToken = yt.$3;
        } catch (e) {
          LoggerHelper.write('Online home: YouTube shelves failed', e);
        }
        forYouSongs = results[0] as List<OnlineSong>;
        var discoverSongs = await _freshDiscoverSongs(
          results[1] as List<OnlineSong>,
          forYouSongs,
        );
        if (discoverSongs.isEmpty) {
          // The engine came back with nothing new: fall back to recently
          // added library songs by his own artists instead of no shelf.
          try {
            discoverSongs = await _recentSongsByTopArtists(
              profile.topArtists,
            );
          } catch (e) {
            LoggerHelper.write('Online home: Novedades fallback failed', e);
          }
        }
        final mixShelves = results[2] as List<OnlineShelf>;

        rawShelves = [
          if (discoverSongs.isNotEmpty)
            OnlineShelf(discoverShelf, songs: discoverSongs),
          ...mixShelves,
          ...youtubeShelves,
        ];
      }

      // Sort shelves in descending order of personal relevance and mood relation
      final hasActiveMood = mood != null;
      final indexed = [
        for (var i = 0; i < rawShelves.length; i++) (i, rawShelves[i]),
      ];
      indexed.sort((a, b) {
        final rankA = _shelfRelevanceRank(a.$2, hasActiveMood);
        final rankB = _shelfRelevanceRank(b.$2, hasActiveMood);
        if (rankA != rankB) return rankA.compareTo(rankB);
        return a.$1.compareTo(b.$1);
      });
      final rankedShelves = [for (final entry in indexed) entry.$2];

      // Dedup first (Doc 22 §6.4): it drops shelves, which would break the
      // style spacing the layout pass sets up (Doc 22 §6.3).
      final shelves = applyFeedLayoutPass(deduplicateShelves(rankedShelves));

      final nextMoods = youtubeMoods.isNotEmpty ? youtubeMoods : state.moods;

      if (shelves.isEmpty && forYouSongs.isEmpty) {
        // Keep what is on screen; an empty answer never replaces it.
        _failedAt = DateTime.now();
        LoggerHelper.write(
          'Online home: nothing loaded (network: ${await networkInfo()})',
        );
        state = state.copyWith(
          loading: false,
          error: StreamUnavailableException('nothing loaded'),
        );
        return;
      }
      _failedAt = null;
      _loadedAt = DateTime.now();
      // Keep visible Quick Picks stable during background refresh: if we
      // already have items showing, don't swap them out under the user's
      // fingers. Explicit pull-to-refresh (force: true) still applies right away.
      final keepForYou = !force && !_tasteChanged && state.forYou.isNotEmpty;
      final effectiveForYou = keepForYou
          ? state.forYou
          : (forYouSongs.isNotEmpty ? forYouSongs : state.forYou);
      if (forYouSongs.isNotEmpty) _tasteChanged = false;

      await ScrollSettler.waitUntilIdle();
      state = OnlineHomeState(
        shelves: shelves,
        forYou: effectiveForYou,
        moods: nextMoods,
        activeMood: mood,
        loading: false,
        continuation: homeToken,
      );
      // Mood shelves are not the home feed: the next launch must reload.
      await LocalJsonStore.write(
        _loadedAtKey,
        mood == null ? _loadedAt!.millisecondsSinceEpoch : 0,
      );
      await LocalJsonStore.write(_cacheKey, {
        'shelves': [for (final s in shelves) s.toJson()],
        'forYou': [
          for (final s
              in (forYouSongs.isNotEmpty ? forYouSongs : effectiveForYou))
            s.toJson(),
        ],
        'moods': [for (final m in nextMoods) m.toJson()],
      });
    } catch (e) {
      LoggerHelper.write(
        'Online home failed (network: ${await networkInfo()})',
        e,
      );
      _failedAt = DateTime.now();
      state = state.copyWith(loading: false, error: e);
    }
  }

  /// More YouTube home shelves, appended as the user scrolls to the end.
  Future<void> loadMore() async {
    final token = state.continuation;
    if (token == null || state.loadingMore || state.loading) return;
    state = state.copyWith(loadingMore: true, moreFailed: false);
    try {
      final (more, next) = await OnlineApi.homeMore(token);
      // A reload while this was in flight owns the list now.
      if (state.continuation != token) return;
      final old = state.shelves;
      // Old shelves are already deduped, so they come back unchanged.
      final fresh = applyFeedLayoutPass(
        deduplicateShelves([...old, ...more]).skip(old.length).toList(),
      );
      await ScrollSettler.waitUntilIdle();
      if (state.continuation != token) return;
      state = OnlineHomeState(
        shelves: [...old, ...fresh],
        forYou: state.forYou,
        moods: state.moods,
        activeMood: state.activeMood,
        // Nothing new means YouTube is repeating; stop here.
        continuation: fresh.isEmpty ? null : next,
      );
    } catch (e) {
      if (state.continuation != token) return;
      LoggerHelper.write('Online home: more shelves failed', e);
      state = state.copyWith(loadingMore: false, moreFailed: true);
    }
  }

  /// The Refresh button: when online music stops working, start over with
  /// a fresh identity, no cached URLs and no throttle hold, then reload.
  Future<void> refresh() async {
    await StreamResolver.instance.reset();
    await OfflineOnlineResolver.clearNegativeCache();
    await load(force: true);
  }
}

final onlineHomeProvider =
    NotifierProvider<OnlineHomeNotifier, OnlineHomeState>(
      OnlineHomeNotifier.new,
    );

class OnlineSearchState {
  const OnlineSearchState({
    this.query = '',
    this.songs = const [],
    this.artists = const [],
    this.albums = const [],
    this.playlists = const [],
    this.loading = false,
    this.loadingMore = false,
    this.error,
    this.continuation,
    this.cardTokens = const {},
    this.cardsLoading = const {},
    this.topSong,
    this.topCollection,
    this.sectionOrder = const [
      RankSection.songs,
      RankSection.artists,
      RankSection.albums,
      RankSection.playlists,
    ],
  });
  final String query;

  /// All online songs in YouTube's order: the filtered songs search's
  /// first page, then the continuation pages [loadMore] appends.
  final List<OnlineSong> songs;
  final List<OnlineCollection> artists;
  final List<OnlineCollection> albums;
  final List<OnlineCollection> playlists;
  final bool loading;
  final bool loadingMore;
  final Object? error;
  final String? continuation;

  /// Next-page cursors of the artist / album / playlist searches.
  final Map<CollectionKind, String> cardTokens;
  final Set<CollectionKind> cardsLoading;

  /// Mochy's top pick over the summary (see mochy_search.dart). Only
  /// one of [topSong] and [topCollection] is ever set.
  final OnlineSong? topSong;

  /// Mochy's top pick over the summary, when it is an artist, album or
  /// playlist.
  final OnlineCollection? topCollection;

  /// Non-empty sections, in the summary's order (see mochy_search.dart).
  final List<RankSection> sectionOrder;

  List<OnlineCollection> cardsOf(CollectionKind kind) => switch (kind) {
    CollectionKind.artist => artists,
    CollectionKind.album => albums,
    CollectionKind.playlist => playlists,
  };

  bool get isEmpty =>
      songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty;

  OnlineSearchState copyWith({
    List<OnlineSong>? songs,
    bool? loadingMore,
    Object? error,
    String? continuation,
    List<OnlineCollection>? artists,
    List<OnlineCollection>? albums,
    List<OnlineCollection>? playlists,
    Map<CollectionKind, String>? cardTokens,
    Set<CollectionKind>? cardsLoading,
    OnlineSong? topSong,
    OnlineCollection? topCollection,
    List<RankSection>? sectionOrder,
  }) => OnlineSearchState(
    query: query,
    songs: songs ?? this.songs,
    artists: artists ?? this.artists,
    albums: albums ?? this.albums,
    playlists: playlists ?? this.playlists,
    loading: loading,
    loadingMore: loadingMore ?? this.loadingMore,
    error: error,
    continuation: continuation,
    cardTokens: cardTokens ?? this.cardTokens,
    cardsLoading: cardsLoading ?? this.cardsLoading,
    topSong: topSong ?? this.topSong,
    topCollection: topCollection ?? this.topCollection,
    sectionOrder: sectionOrder ?? this.sectionOrder,
  );
}

/// Online search, debounced 400 ms. A late answer for an old query is
/// dropped. Results are kept 5 minutes per query.
class OnlineSearchNotifier extends Notifier<OnlineSearchState> {
  Timer? _debounce;
  final _cache = <String, (DateTime, OnlineSearchState)>{};

  @override
  OnlineSearchState build() {
    ref.onDispose(() => _debounce?.cancel());
    return const OnlineSearchState();
  }

  void search(String raw) {
    final query = raw.trim();
    if (query == state.query) return;
    _debounce?.cancel();
    if (query.length < 2) {
      state = OnlineSearchState(query: query);
      return;
    }
    final hit = _cache[query];
    if (hit != null &&
        DateTime.now().difference(hit.$1) < const Duration(minutes: 5)) {
      state = hit.$2;
      return;
    }
    state = OnlineSearchState(query: query, loading: true);
    _debounce = Timer(
      const Duration(milliseconds: 400),
      () => unawaited(_run(query)),
    );
  }

  /// Same query again (Retry).
  Future<void> retry() => _run(state.query);

  /// The search, Mochy's way: one unfiltered summary call (YouTube's
  /// own top-result card and flat rows, in backend order) and the filtered
  /// per-kind calls, all signed on the transport v3.2.20 proved — the one
  /// that loaded 237 songs for "wiggle". Every call is guarded on its
  /// own: a failed summary still shows the songs, a failed songs call
  /// still shows the summary, and a failed kind call falls back to the
  /// summary's rows for that kind. v3.2.21 did the opposite — one throw
  /// in the new parser killed the whole search, so the screen showed the
  /// error banner with zero online songs. Only when every call fails
  /// does the state carry an error, and the screen keeps the local
  /// matches.
  Future<void> _run(String query) async {
    state = OnlineSearchState(query: query, loading: true);
    final tokens = <CollectionKind, String>{};

    /// A call that answers nothing instead of throwing: a failure here
    /// is an empty list, never the whole search.
    Future<T> guard<T>(Future<T> call, T fallback) async {
      try {
        return await call;
      } catch (_) {
        return fallback;
      }
    }

    Future<List<OnlineCollection>> cards(CollectionKind k) async {
      try {
        final (list, token) = await OnlineApi.searchCollectionsPage(query, k);
        if (token != null) tokens[k] = token;
        return list;
      } catch (_) {
        return const [];
      }
    }

    final songsF = guard(
      OnlineApi.searchSongs(query),
      (const <OnlineSong>[], null),
    );
    final summaryF = guard(
      OnlineApi.searchSummary(query),
      const <OnlineSearchSection>[],
    );
    final artistsF = cards(CollectionKind.artist);
    final albumsF = cards(CollectionKind.album);
    final playlistsF = cards(CollectionKind.playlist);
    final (songs, token) = await songsF;
    final summary = await summaryF;
    final artists = await artistsF;
    final albums = await albumsF;
    final playlists = await playlistsF;
    if (state.query != query) return;

    // Mochy's top pick over the summary's flat items, in backend order.
    final top = pickTopResult(flattenSummary(summary), query);
    // A kind whose filtered call failed falls back to the summary's rows
    // for that kind, so a failure never empties a tab the summary filled.
    List<OnlineCollection> summaryKind(CollectionKind kind) => [
      for (final sec in summary)
        for (final c in sec.collections)
          if (c.kind == kind) c,
    ];
    final nextArtists = artists.isNotEmpty
        ? artists
        : summaryKind(CollectionKind.artist);
    final nextAlbums = albums.isNotEmpty
        ? albums
        : summaryKind(CollectionKind.album);
    final nextPlaylists = playlists.isNotEmpty
        ? playlists
        : summaryKind(CollectionKind.playlist);
    final withContent = {
      if (songs.isNotEmpty) RankSection.songs,
      if (nextArtists.isNotEmpty) RankSection.artists,
      if (nextAlbums.isNotEmpty) RankSection.albums,
      if (nextPlaylists.isNotEmpty) RankSection.playlists,
    };
    final hasAnything =
        songs.isNotEmpty ||
        nextArtists.isNotEmpty ||
        nextAlbums.isNotEmpty ||
        nextPlaylists.isNotEmpty ||
        top != null;
    if (!hasAnything) {
      state = OnlineSearchState(
        query: query,
        error: Exception('online search failed'),
      );
      return;
    }
    final next = OnlineSearchState(
      query: query,
      songs: songs,
      artists: nextArtists,
      albums: nextAlbums,
      playlists: nextPlaylists,
      continuation: token,
      cardTokens: tokens,
      topSong: top?.item is OnlineSong ? top!.item as OnlineSong : null,
      topCollection: top?.item is OnlineCollection
          ? top!.item as OnlineCollection
          : null,
      sectionOrder: sectionOrderFromSummary(summary, withContent),
    );
    state = next;
    _cache[query] = (DateTime.now(), next);
    if (_cache.length > 30) _cache.remove(_cache.keys.first);
  }

  /// Next page of songs; the cursor belongs to this query only.
  Future<void> loadMore() async {
    final token = state.continuation;
    if (token == null || state.loadingMore) return;
    final query = state.query;
    state = state.copyWith(loadingMore: true, continuation: token);
    try {
      final (more, next) = await OnlineApi.searchSongs(
        query,
        continuation: token,
      );
      if (state.query != query) return;
      final seen = {for (final s in state.songs) s.videoId};
      state = state.copyWith(
        songs: [...state.songs, ...more.where((s) => seen.add(s.videoId))],
        loadingMore: false,
        continuation: next,
      );
    } catch (e) {
      if (state.query != query) return;
      // Keep the cursor so the user can try again.
      state = state.copyWith(loadingMore: false, continuation: token);
    }
  }

  /// Next page of one card kind (the Artists / Albums / Playlists filters).
  /// Returns false when the load failed, so the caller can offer a retry.
  Future<bool> loadMoreCards(CollectionKind kind) async {
    final token = state.cardTokens[kind];
    if (token == null || state.cardsLoading.contains(kind)) return true;
    final query = state.query;
    state = state.copyWith(
      continuation: state.continuation,
      cardsLoading: {...state.cardsLoading, kind},
    );
    try {
      final (more, next) = await OnlineApi.searchCollectionsPage(
        query,
        kind,
        continuation: token,
      );
      if (state.query != query) return true;
      final seen = {for (final c in state.cardsOf(kind)) c.browseId};
      final merged = [
        ...state.cardsOf(kind),
        ...more.where((c) => seen.add(c.browseId)),
      ];
      final tokens = {...state.cardTokens}..remove(kind);
      // A page that adds nothing means YouTube is repeating; stop.
      if (next != null && merged.length > state.cardsOf(kind).length) {
        tokens[kind] = next;
      }
      state = state.copyWith(
        continuation: state.continuation,
        artists: kind == CollectionKind.artist ? merged : null,
        albums: kind == CollectionKind.album ? merged : null,
        playlists: kind == CollectionKind.playlist ? merged : null,
        cardTokens: tokens,
        cardsLoading: {...state.cardsLoading}..remove(kind),
      );
      _cache[query] = (DateTime.now(), state);
      return true;
    } catch (_) {
      if (state.query != query) return true;
      state = state.copyWith(
        continuation: state.continuation,
        cardsLoading: {...state.cardsLoading}..remove(kind),
      );
      return false;
    }
  }
}

final onlineSearchProvider =
    NotifierProvider<OnlineSearchNotifier, OnlineSearchState>(
      OnlineSearchNotifier.new,
    );

/// Reachability probe for the YouTube Music API host: a plain TCP
/// connect with a short timeout. The InnerTube fetch burns up to ~60 s
/// (visitor mint + retries, 20 s each) before the provider falls back
/// to the cached page, so offline the screen spins far longer than any
/// user waits. Probing first lets an offline open skip the network
/// entirely and show the cached page (or the error + hint) at once.
/// Online the probe is one fast TCP connect to a host the fetch would
/// contact anyway.
Future<bool> _musicReachable() async {
  try {
    final socket = await Socket.connect(
      'music.youtube.com',
      443,
      timeout: const Duration(seconds: 3),
    );
    socket.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

/// An album, playlist or artist page. When the network fetch fails and
/// the page was opened online before, the cached page ([OnlinePage.cached])
/// is returned instead, so the screen can still open offline; otherwise
/// the error is rethrown. With no route to the API the fetch is skipped
/// outright (it would only burn its timeouts): the cached page or the
/// error + hint shows in ~3 s instead of after a minute of spinner.
/// Every step is bounded, so the screen can never spin forever: the
/// reachability probe is capped at 5 s (a DNS stall must not hold it
/// past that), and the page fetch at 20 s (a half-up network — probe
/// says yes, the API never answers — used to burn visitor mint +
/// retries, ~40 s of spinner, before the fallback ran).
final onlinePageProvider = FutureProvider.autoDispose
    .family<OnlinePage, String>((ref, browseId) async {
      try {
        final reachable = await _musicReachable().timeout(
          const Duration(seconds: 5),
          onTimeout: () => false,
        );
        if (!reachable) {
          throw const SocketException('offline');
        }
        return await OnlineApi.page(browseId).timeout(
          const Duration(seconds: 20),
          onTimeout: () => throw TimeoutException(
            'playlist page fetch timed out',
            const Duration(seconds: 20),
          ),
        );
      } catch (_) {
        final cached = await OnlinePageCache.read(browseId);
        if (cached != null) return cached;
        rethrow;
      }
    });

/// The downloaded local rows for a cached (offline) playlist page, in
/// the playlist's own order: each cached song whose videoId is downloaded
/// is resolved to its local library twin via [OnlinePlayback.localTwin].
/// Songs with no downloaded twin are skipped. Never throws — [] on any
/// failure, including no cached page at all.
final offlinePageSongsProvider = FutureProvider.autoDispose
    .family<List<Song>, String>((ref, browseId) async {
      try {
        // Watch first, synchronously: ref.watch after an await is not
        // safe inside a provider build.
        final downloaded = ref.watch(downloadedVideoIdsProvider);
        final cached = await OnlinePageCache.read(browseId);
        if (cached == null || cached.songs.isEmpty) return const [];
        final seenPaths = <String>{};
        final local = <Song>[];
        for (final online in cached.songs) {
          if (!downloaded.contains(online.videoId)) continue;
          final twin = await OnlinePlayback.localTwin(online.toSong());
          if (twin != null && seenPaths.add(twin.path)) local.add(twin);
        }
        return local;
      } catch (_) {
        return const [];
      }
    });

class OnlineArtistForYou {
  const OnlineArtistForYou({
    required this.name,
    required this.browseId,
    this.thumbnail,
  });

  final String name;
  final String browseId;
  final String? thumbnail;

  Map<String, dynamic> toJson() => {
    'name': name,
    'browseId': browseId,
    'thumbnail': thumbnail,
  };

  factory OnlineArtistForYou.fromJson(Map j) => OnlineArtistForYou(
    name: j['name'] as String? ?? '',
    browseId: j['browseId'] as String? ?? '',
    thumbnail: j['thumbnail'] as String?,
  );
}

final onlineArtistsForYouProvider = FutureProvider<List<OnlineArtistForYou>>((
  ref,
) async {
  if (!ref.watch(onlineActiveProvider)) return const [];
  final taste = ref.watch(tasteProvider);
  const cacheKey = 'online_artists_for_you_v1';
  final raw =
      LocalJsonStore.readSync(cacheKey) ?? await LocalJsonStore.read(cacheKey);
  if (raw is Map) {
    final savedAt = raw['savedAt'] as int? ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - savedAt < 7 * 86400 * 1000) {
      final list = raw['artists'] as List? ?? const [];
      final cached = [
        for (final a in list)
          if (a is Map) OnlineArtistForYou.fromJson(a),
      ];
      final cachedNames = cached.map((c) => c.name.toLowerCase()).toSet();
      final tasteNames = taste.artists.map((a) => a.name.toLowerCase()).toSet();
      if (cached.isNotEmpty && tasteNames.every(cachedNames.contains)) {
        return cached;
      }
    }
  }

  final profile = await RecommendationEngine.buildProfile();
  // Include subscribed account artists first, then top profile artists up to 20
  final tasteByName = {
    for (final a in taste.artists)
      if (a.browseId != null) a.name.toLowerCase(): a,
  };

  final candidateNames = <String>[];
  for (final a in taste.artists) {
    if (a.browseId != null && !candidateNames.contains(a.name)) {
      candidateNames.add(a.name);
    }
  }
  for (final name in profile.topArtists) {
    if (!candidateNames.any((c) => c.toLowerCase() == name.toLowerCase())) {
      candidateNames.add(name);
    }
  }
  final topArtists = candidateNames.take(20).toList();
  if (topArtists.isEmpty) return const [];

  final resolved = <OnlineArtistForYou>[];
  for (final name in topArtists) {
    final lower = name.toLowerCase();
    final fromTaste = tasteByName[lower];
    if (fromTaste != null) {
      resolved.add(
        OnlineArtistForYou(
          name: fromTaste.name,
          browseId: fromTaste.browseId!,
          thumbnail: fromTaste.thumbnail,
        ),
      );
      continue;
    }

    try {
      final collections = await OnlineApi.searchCollections(
        name,
        CollectionKind.artist,
      );
      final match = collections
          .where((c) => c.title.toLowerCase() == lower)
          .firstOrNull;
      if (match != null) {
        resolved.add(
          OnlineArtistForYou(
            name: match.title,
            browseId: match.browseId,
            thumbnail: match.thumbnail,
          ),
        );
      }
    } catch (_) {}
  }

  if (resolved.isNotEmpty) {
    await LocalJsonStore.write(cacheKey, {
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'artists': [for (final a in resolved) a.toJson()],
    });
  }

  return resolved;
});

final onlineGenresProvider = FutureProvider<List<String>>((ref) async {
  if (!ref.watch(onlineActiveProvider)) return const [];
  final taste = ref.watch(tasteProvider);
  final profile = await RecommendationEngine.buildProfile();

  final picked = taste.genres;
  final localTags = <String>[];
  try {
    final isar = DbService.isar;
    final tags = await isar.songs
        .where()
        .filter()
        .genreIsNotNull()
        .genreProperty()
        .findAll();
    for (final t in tags) {
      if (t != null && t.trim().isNotEmpty) localTags.add(t.trim());
    }
  } catch (_) {}

  final seen = <String>{};
  final result = <String>[];
  for (final g in [...picked, ...profile.genres, ...localTags]) {
    final lower = g.trim().toLowerCase();
    if (lower.isEmpty || seen.contains(lower)) continue;
    seen.add(lower);
    result.add(g.trim());
    if (result.length >= 10) break;
  }
  return result;
});

final onlineGenrePageProvider = FutureProvider.family<OnlinePage, String>((
  ref,
  genre,
) async {
  final results = await Future.wait([
    OnlineApi.searchSongs('$genre songs'),
    OnlineApi.searchCollections(genre, CollectionKind.playlist),
  ]);
  final songs = results[0] as List<OnlineSong>;
  final playlists = results[1] as List<OnlineCollection>;
  return OnlinePage(
    title: genre,
    songs: songs,
    shelves: [
      if (playlists.isNotEmpty) OnlineShelf(genre, collections: playlists),
    ],
  );
});

/// Personalized search autocompletions & query suggestions from YouTube Music.
final onlineSuggestionsProvider = FutureProvider.autoDispose
    .family<List<String>, String>((ref, input) async {
      if (!ref.watch(onlineActiveProvider) || input.trim().isEmpty) {
        return const [];
      }
      try {
        return await OnlineApi.suggestions(input.trim());
      } catch (_) {
        return const [];
      }
    });

/// True only when online features are enabled AND the user has a signed-in Google account.
final isOnlineConnectedProvider = Provider<bool>((ref) {
  final active = ref.watch(onlineActiveProvider);
  final auth = ref.watch(authProvider);
  final useAccount = ref.watch(
    onlineSettingsProvider.select((s) => s.useAccount),
  );
  return active && useAccount && auth.status == AuthStatus.signedIn;
});

/// Revision counter bumped whenever account data sync writes new cache entries.
class AccountDataRevisionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final accountDataRevisionProvider =
    NotifierProvider<AccountDataRevisionNotifier, int>(
      AccountDataRevisionNotifier.new,
    );

final onlineAccountPlaylistsProvider = FutureProvider<List<OnlineCollection>>((
  ref,
) async {
  if (!ref.watch(isOnlineConnectedProvider)) return const [];
  ref.watch(accountDataRevisionProvider);
  return AccountDataSync.getAccountPlaylists();
});

final onlineAccountArtistsProvider = FutureProvider<List<OnlineCollection>>((
  ref,
) async {
  if (!ref.watch(isOnlineConnectedProvider)) return const [];
  ref.watch(accountDataRevisionProvider);
  return AccountDataSync.getAccountArtists();
});

final onlineAccountAlbumsProvider = FutureProvider<List<OnlineCollection>>((
  ref,
) async {
  if (!ref.watch(isOnlineConnectedProvider)) return const [];
  ref.watch(accountDataRevisionProvider);
  return AccountDataSync.getAccountAlbums();
});

final onlineAccountFavoritesProvider = FutureProvider<List<OnlineSong>>((
  ref,
) async {
  if (!ref.watch(isOnlineConnectedProvider)) return const [];
  ref.watch(accountDataRevisionProvider);
  return AccountDataSync.getAccountFavorites();
});

final onlineAccountHistoryProvider = FutureProvider<List<OnlineSong>>((
  ref,
) async {
  if (!ref.watch(isOnlineConnectedProvider)) return const [];
  ref.watch(accountDataRevisionProvider);
  return AccountDataSync.getAccountHistory();
});

/// Follows [TasteProfileStore.revision]: bumps whenever the profile relearns.
class _TasteRevision extends Notifier<int> {
  @override
  int build() {
    final revision = TasteProfileStore.revision;
    void listener() => state = revision.value;
    revision.addListener(listener);
    ref.onDispose(() => revision.removeListener(listener));
    return revision.value;
  }
}

final _tasteRevisionProvider = NotifierProvider<_TasteRevision, int>(
  _TasteRevision.new,
);

/// The home hero in online mode: For you as Today Mix, and a pool of online
/// songs (For you, the home shelves and the user's own online plays from the
/// last month, with play counts) for the artist pick, Weekly and Surprise
/// Me. Null when online mode is off. Refreshes as the taste profile relearns.
final homeHeroOnlineProvider =
    FutureProvider<({List<Song> mix, List<Song> pool})?>((ref) async {
      if (!ref.watch(onlineActiveProvider)) return null;
      final (forYou, shelves) = ref.watch(
        onlineHomeProvider.select((h) => (h.forYou, h.shelves)),
      );
      ref.watch(_tasteRevisionProvider);

      final pool = <String, Song>{};
      void add(OnlineSong o) => pool.putIfAbsent(o.path, o.toSong);
      forYou.forEach(add);
      for (final shelf in shelves) {
        shelf.songs.forEach(add);
      }

      try {
        final since = DateTime.now().subtract(const Duration(days: 30));
        final events = await DbService.isar.playEvents
            .filter()
            .songPathStartsWith('yt:')
            .playedAtGreaterThan(since)
            .findAll();
        for (final e in events) {
          // Skips are not plays.
          if ((e.durationMs ?? 0) > 0 && e.listenedMs < 30000) continue;
          final s = pool.putIfAbsent(
            e.songPath,
            () => Song()
              ..path = e.songPath
              ..title = e.songTitle
              ..artist = e.artist
              ..album = e.album
              ..duration = e.durationMs
              ..artPath =
                  'https://i.ytimg.com/vi/${e.songPath.substring(3)}/hqdefault.jpg'
              ..dateAdded = e.playedAt,
          );
          s.playCount++;
          final last = s.lastPlayed;
          if (last == null || e.playedAt.isAfter(last)) {
            s.lastPlayed = e.playedAt;
          }
        }
      } catch (e) {
        LoggerHelper.write('Home hero: online plays failed', e);
      }

      return (
        // Guests have no For you: the shelves' songs make the mix instead.
        mix: forYou.isNotEmpty
            ? [for (final o in forYou) pool[o.path]!]
            : pool.values.take(30).toList(),
        pool: pool.values.toList(),
      );
    });

