import 'package:looper_player/core/motion/list_wave.dart';
import 'package:looper_player/core/motion/scroll_stage.dart';
import 'package:looper_player/core/motion/app_routes.dart';
import 'package:looper_player/core/motion/looper_scroll_physics.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/svg.dart';
import 'package:looper_player/core/utils/responsive.dart';
import 'package:looper_player/ui/android/widgets/premium_section.dart';
import 'package:looper_player/features/settings/presentation/providers/settings_notifier.dart';
import 'package:looper_player/ui/widgets/common/optimized_image.dart';
import 'package:looper_player/ui/widgets/common/home_design_kit.dart';
import 'package:looper_player/ui/widgets/common/song_favorite_button.dart';
import 'package:looper_player/ui/widgets/common/playlist_reorderable_listener.dart';
import 'package:looper_player/ui/widgets/common/song_playback_overlay.dart';
import 'package:looper_player/ui/widgets/common/collection_scroll_to_end.dart';
import 'package:looper_player/ui/widgets/collection_detail/collection_hero.dart';
import 'package:looper_player/ui/widgets/sheets/app_bottom_sheet.dart';
import 'package:looper_player/ui/widgets/sheets/sort_menu_sheet.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:looper_player/features/library/presentation/widgets/songs/songs_list.dart';
import 'package:looper_player/features/playback/presentation/providers/playback/playback_notifier.dart';
import 'package:looper_player/features/playlists/presentation/screens/playlist_view.dart';
import 'package:looper_player/features/playlists/presentation/widgets/playlist_artwork.dart';
import 'package:looper_player/features/playlists/data/services/playlist_service.dart';
import 'package:looper_player/core/services/storage/db_service.dart';
import 'package:looper_player/core/providers/navigation_provider.dart';
import 'package:looper_player/core/providers/collection_navigation.dart';
import 'package:looper_player/core/utils/logger_helper.dart';
import 'package:looper_player/l10n/app_localizations.dart';
import 'package:looper_player/core/theme/app_fonts.dart';
import 'package:looper_player/features/library/presentation/widgets/library_grids.dart';
import 'package:looper_player/features/library/domain/song_dedupe.dart';
import 'package:looper_player/ui/widgets/sheets/edit_album_sheet.dart';
import 'package:looper_player/ui/widgets/sheets/edit_artist_sheet.dart';
import 'package:looper_player/core/services/haptics/app_haptics.dart';
import 'package:looper_player/core/utils/song_metadata.dart';
import 'package:looper_player/core/utils/ui_utils.dart';
import 'package:looper_player/features/library/presentation/providers/library/library_notifier.dart';
import 'package:looper_player/ui/widgets/sheets/song_options_bottom_sheet.dart';
import 'package:looper_player/features/online/data/taste_store.dart';
import 'package:looper_player/features/online/data/online_api.dart';
import 'package:looper_player/features/online/data/parsers.dart';
import 'package:looper_player/features/online/presentation/online_providers.dart';
import 'package:looper_player/features/online/presentation/online_widgets.dart';
import 'package:looper_player/features/artwork/data/animated_artwork_service.dart';
import 'package:looper_player/features/artwork/presentation/widgets/animated_artwork_widget.dart';
part 'collection_header.dart';
part 'sort_sheet.dart';
part 'playlist_options.dart';
part 'album_groups.dart';

// Persistent collection sorting is stored in settings.collectionSortOptionIndex

enum CollectionSortOption {
  defaultOrder,
  titleAsc,
  titleDesc,
  artistAsc,
  albumAsc,
  duration,
  yearNewest,
  yearOldest,
  // Appended: the choice is saved by index.
  trackNumber,
}

/// The online artist page's Top Songs for [artistName], as online rows.
/// Only the fallback for artists with no local play history: the Top Songs
/// section maps them onto the local rows when the song is already in the
/// library (see [findArtistPageTwin]), so tapping one plays the downloaded
/// file when there is one. Empty — without any network call — when the
/// name is empty, the device is offline, or the artist is not found online.
final _artistOnlineTopSongsProvider =
    FutureProvider.autoDispose.family<List<Song>, String>((ref, name) async {
  if (name.isEmpty || !ref.watch(onlineActiveProvider)) return const [];
  try {
    final matches = await OnlineApi.searchCollections(
      name,
      CollectionKind.artist,
    );
    final lower = name.toLowerCase();
    OnlineCollection? match;
    for (final c in matches) {
      if (c.title.toLowerCase() == lower) {
        match = c;
        break;
      }
    }
    match ??= matches.isEmpty ? null : matches.first;
    if (match == null) return const [];
    final page = await ref.watch(
      onlinePageProvider(onlinePageIdOf(match)).future,
    );
    return [for (final s in page.songs) s.toSong()];
  } catch (e) {
    LoggerHelper.write('_artistOnlineTopSongs failed', e);
    return const [];
  }
});

/// The artist page's Top Songs: the 5 most played songs in this library
/// (plays, then most recently played, then title). With no play history
/// yet, the online artist page's top songs — as the local rows when the
/// song is already in the library — else the first 5 songs in the current
/// order. A top song also appearing in its album under "Todas las
/// canciones" is expected (as on Spotify); the duplicates removed by
/// [dedupeArtistSongs] are repeats inside one list, not this overlap.
List<Song> _topSongs(List<Song> songs, List<Song> onlineTop) {
  final ranked = List<Song>.from(songs)
    ..sort((a, b) {
      final plays = b.playCount.compareTo(a.playCount);
      if (plays != 0) return plays;
      final aLast = a.lastPlayed ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bLast = b.lastPlayed ?? DateTime.fromMillisecondsSinceEpoch(0);
      final last = bLast.compareTo(aLast);
      if (last != 0) return last;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
  if (ranked.any((s) => s.playCount > 0)) return ranked.take(5).toList();
  final online = [
    for (final online in onlineTop)
      findArtistPageTwin(songs, online) ?? online,
  ];
  if (online.isNotEmpty) return online.take(5).toList();
  return songs.take(5).toList();
}

/// Splits the artist's album groups into the release sections, by the
/// tracks actually in the library: 1 track = single, 2–6 = EP, 7+ = album.
/// Songs without an album stay out of the card rows — they have no release
/// to show — and are listed under "Sencillos" in "Todas las canciones".
/// The same release never lands in two sections.
List<({String title, List<_AlbumGroup> groups})> _releaseSections(
  List<_AlbumGroup> groups,
  AppLocalizations l10n,
) {
  final albums = <_AlbumGroup>[];
  final eps = <_AlbumGroup>[];
  final singles = <_AlbumGroup>[];
  for (final g in groups) {
    if (g.album == null) continue;
    if (g.songs.length >= 7) {
      albums.add(g);
    } else if (g.songs.length >= 2) {
      eps.add(g);
    } else {
      singles.add(g);
    }
  }
  return [
    if (albums.isNotEmpty) (title: l10n.albums, groups: albums),
    if (eps.isNotEmpty) (title: l10n.eps, groups: eps),
    if (singles.isNotEmpty) (title: l10n.singles, groups: singles),
  ];
}

class CollectionDetailView extends ConsumerWidget {
  final String title;
  final String? subtitle;
  final String? artPath;
  final String? imageUrl;
  final List<Song> songs;
  final Playlist? playlist;
  final Album? album;
  final Artist? artist;

  /// Anchor of the "Todas las canciones" section: "Ver todas" in Top Songs
  /// scrolls to it.
  final GlobalKey _allSongsKey = GlobalKey();

  CollectionDetailView({
    super.key,
    required this.title,
    this.subtitle,
    this.artPath,
    this.imageUrl,
    required this.songs,
    this.playlist,
    this.album,
    this.artist,
  });

  /// Whether this page shows an artist (as opposed to an album, playlist or
  /// other song list).
  bool _isArtistPage(AppLocalizations l10n) =>
      playlist == null &&
      album == null &&
      (artist != null ||
          subtitle == l10n.artist ||
          subtitle == l10n.artists ||
          subtitle?.toLowerCase() == 'artist');

  String _durationLabel(List<Song> songs, AppLocalizations l10n) {
    if (songs.any((song) => (song.duration ?? 0) <= 0)) return l10n.unknown;
    final totalMs = songs.fold<int>(
      0,
      (sum, song) => sum + (song.duration ?? 0),
    );
    final minutes = (totalMs / 60000).round();
    return minutes >= 60
        ? l10n.durationHoursMinutes(minutes ~/ 60, minutes % 60)
        : l10n.minutesShort(minutes);
  }

  String _metaText(
    String? label,
    List<Song> songs,
    AppLocalizations l10n, {
    bool songsLoading = false,
  }) {
    final hasLabel = label?.trim().isNotEmpty == true;
    return '${hasLabel ? '$label • ' : ''}${l10n.songsCount(songs.length)} • ${songsLoading ? l10n.unknown : _durationLabel(songs, l10n)}';
  }

  Widget _buildCollectionSubtitle(
    String? label,
    List<Song> songs,
    AppLocalizations l10n, {
    bool songsLoading = false,
    required double fontSize,
    required Color color,
  }) {
    // Keep all of the metadata readable when the header is narrow or text is
    // enlarged. A single Text wraps within the column's available width.
    return Text(
      _metaText(label, songs, l10n, songsLoading: songsLoading),
      style: AppFonts.jostStyle(fontSize: fontSize, color: color),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeSong = ref.watch(playbackProvider.select((s) => s.currentSong));

    // Reactively watch the playlist object if it is passed, so the title updates when renamed
    final reactivePlaylist = playlist != null
        ? ref.watch(
            playlistProvider.select(
              (list) => list.firstWhere(
                (p) => p.id == playlist!.id,
                orElse: () => playlist!,
              ),
            ),
          )
        : null;

    // Reactively watch the album object if it is passed, so the header
    // (name/artist/artwork) updates live when the album is edited.
    // albumsProvider is a StreamProvider (AsyncValue), unlike playlistProvider
    // above which is a plain StateNotifierProvider<..., List<Playlist>>.
    final reactiveAlbum = album != null
        ? (ref
                  .watch(albumsProvider)
                  .value
                  ?.firstWhere(
                    (a) => a.id == album!.id,
                    orElse: () => album!,
                  ) ??
              album)
        : null;

    // Same for an artist, so a picture changed in the edit sheet shows here
    // straight away.
    final reactiveArtist = artist != null && album == null
        ? (ref
                  .watch(artistsProvider)
                  .value
                  ?.firstWhere(
                    (a) => a.id == artist!.id,
                    orElse: () => artist!,
                  ) ??
              artist)
        : null;
    final artistImage = reactiveArtist?.artistImageUrl;
    final artistImageIsUrl = artistImage?.startsWith('http') ?? false;

    final titleToRender =
        reactivePlaylist?.name ?? reactiveAlbum?.name ?? title;
    // Fall back to the static nav-args only when there is no reactive album at
    // all - once one is present its own (possibly now-null) fields are the
    // source of truth, so clearing the artwork/artist in the edit sheet is
    // reflected instead of being masked by the stale value passed at nav time.
    final artToRender = reactiveAlbum != null
        ? reactiveAlbum.artPath
        : reactiveArtist != null
        ? (artistImage != null && !artistImageIsUrl
              ? artistImage
              : reactiveArtist.artPath)
        : artPath;
    final imageUrlToRender = reactiveArtist != null
        ? (artistImageIsUrl ? artistImage : null)
        : imageUrl;
    final subtitleToRender = reactiveAlbum != null
        ? reactiveAlbum.artist
        : subtitle;

    // Reactively watch songs of this playlist/album using their respective providers
    final playlistSongsAsync = playlist != null
        ? ref.watch(playlistSongsProvider(playlist!.id))
        : null;
    final albumSongsAsync = reactiveAlbum != null
        ? ref.watch(songsForAlbumProvider(reactiveAlbum.name))
        : null;

    final songsLoading = playlistSongsAsync != null
        ? !playlistSongsAsync.hasValue
        : albumSongsAsync != null && !albumSongsAsync.hasValue;

    final songsToRender = playlistSongsAsync != null
        ? (playlistSongsAsync.value ?? <Song>[])
        : albumSongsAsync != null
        ? (albumSongsAsync.value ?? <Song>[])
        : songs;

    final sortOptionIndex = ref.watch(
      settingsProvider.select((s) => s.collectionSortOptionIndex),
    );
    final sortOption =
        CollectionSortOption.values[sortOptionIndex.clamp(
          0,
          CollectionSortOption.values.length - 1,
        )];
    var sortedSongs = List<Song>.from(songsToRender);
    switch (sortOption) {
      case CollectionSortOption.defaultOrder:
        break;
      case CollectionSortOption.titleAsc:
        sortedSongs.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
        break;
      case CollectionSortOption.titleDesc:
        sortedSongs.sort(
          (a, b) => b.title.toLowerCase().compareTo(a.title.toLowerCase()),
        );
        break;
      case CollectionSortOption.artistAsc:
        sortedSongs.sort(
          (a, b) => (a.artist ?? '').toLowerCase().compareTo(
            (b.artist ?? '').toLowerCase(),
          ),
        );
        break;
      case CollectionSortOption.albumAsc:
        sortedSongs.sort(
          (a, b) => (a.album ?? '').toLowerCase().compareTo(
            (b.album ?? '').toLowerCase(),
          ),
        );
        break;
      case CollectionSortOption.duration:
        sortedSongs.sort(
          (a, b) => (a.duration ?? 0).compareTo(b.duration ?? 0),
        );
        break;
      case CollectionSortOption.yearNewest:
        sortedSongs.sort((a, b) => (b.year ?? 0).compareTo(a.year ?? 0));
        break;
      case CollectionSortOption.yearOldest:
        sortedSongs.sort((a, b) => (a.year ?? 0).compareTo(b.year ?? 0));
        break;
      case CollectionSortOption.trackNumber:
        // The file's track tag; untagged songs last, by title.
        sortedSongs.sort((a, b) {
          final ta = a.trackNumber ?? 1 << 30;
          final tb = b.trackNumber ?? 1 << 30;
          if (ta != tb) return ta.compareTo(tb);
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
        });
        break;
    }

    final canReorderPlaylist =
        reactivePlaylist != null &&
        sortOption == CollectionSortOption.defaultOrder;

    final isArtistPage = _isArtistPage(AppLocalizations.of(context)!);
    // Artist pages: one row per song even when the same track lives on its
    // album AND as a single — otherwise the page lists it twice, once
    // under each (see dedupeArtistSongs).
    if (isArtistPage && sortedSongs.isNotEmpty) {
      sortedSongs = dedupeArtistSongs(sortedSongs);
    }

    // Artist pages can list their songs under album headers. The flattened
    // grouped order is also the play order.
    final groupByAlbum =
        ref.watch(settingsProvider.select((s) => s.artistGroupByAlbum)) &&
        isArtistPage;
    // Groups are computed for artist pages even when the flat list is
    // shown: the Albums / EPs / Singles card rows need them.
    final groupsForSections = isArtistPage && sortedSongs.isNotEmpty
        ? _groupByAlbum(sortedSongs, sortOption)
        : null;
    final albumGroups = groupByAlbum ? groupsForSections : null;
    if (albumGroups != null) {
      sortedSongs = [for (final g in albumGroups) ...g.songs];
    }
    // Header or song index, in display order.
    final groupedItems = albumGroups == null
        ? null
        : <Object>[
            for (final g in albumGroups) ...[
              g,
              for (var i = 0; i < g.songs.length; i++) g.start + i,
            ],
          ];

    final l10n = AppLocalizations.of(context)!;
    final isArtist = isArtistPage;
    final meta = _metaText(
      reactivePlaylist != null ? l10n.playlist : subtitleToRender,
      sortedSongs,
      l10n,
      songsLoading: songsLoading,
    );
    final thumbnail = imageUrlToRender ?? artToRender;

    // Top Songs for the artist page. The online list is watched on every
    // collection page, but its provider returns [] without any network
    // call when the name is empty or the device is offline.
    final onlineTopSongsAsync = ref.watch(
      _artistOnlineTopSongsProvider(isArtist ? titleToRender : ''),
    );
    final topSongs = isArtist && sortedSongs.isNotEmpty
        ? _topSongs(sortedSongs, onlineTopSongsAsync.value ?? const [])
        : const <Song>[];

    return Scaffold(
      // Not Colors.transparent - see the comment on CategoryDetailWrapper's
      // Scaffold in library_categories_views.dart for why.
      backgroundColor: Theme.of(context).colorScheme.surface,
      // The hero runs under the status bar.
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isLandscape = Responsive.isLandscape(
              MediaQuery.sizeOf(context),
            );
            Widget songRow(int index, {int? reorderIndex}) => SongTile(
              key: ValueKey((sortedSongs[index].path, index)),
              song: sortedSongs[index],
              l10n: l10n,
              songs: sortedSongs,
              playlist: reactivePlaylist,
              collectionIndex: index,
              reorderIndex: reorderIndex,
            );
            final songDelegate = SliverChildBuilderDelegate(
              waveItems((context, index) => songRow(index)),
              childCount: sortedSongs.length,
            );
            Widget buildScrollView(ScrollController controller) => Stack(
              children: [
                ListWave(
                  child: CustomScrollView(
                    controller: controller,
                    physics: const LooperScrollPhysics(),
                    slivers: [
                      SliverToBoxAdapter(
                        child: CollectionHero(
                          isArtist: isArtist,
                          title: titleToRender,
                          meta: meta,
                          albumArtist: reactiveAlbum?.artist,
                          album: reactiveAlbum?.name,
                          still: _heroStill(
                            reactivePlaylist,
                            artToRender,
                            imageUrlToRender,
                          ),
                          actions: _heroActions(
                            context,
                            ref,
                            isArtist: isArtist,
                            title: titleToRender,
                            songs: sortedSongs,
                            thumbnail: thumbnail,
                            playlist: reactivePlaylist,
                            album: reactiveAlbum,
                            artist: reactiveArtist,
                            canReorder:
                                canReorderPlaylist && sortedSongs.length > 1,
                          ),
                        ),
                      ),
                      if (isArtist && sortedSongs.isNotEmpty) ...[
                        SliverToBoxAdapter(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              HomeSectionHeader(
                                title: l10n.topSongs,
                                padding: const EdgeInsets.fromLTRB(
                                  21,
                                  15,
                                  16,
                                  12,
                                ),
                                trailing: HomeViewAllPill(
                                  label: l10n.viewAll,
                                  onTap: () {
                                    final ctx = _allSongsKey.currentContext;
                                    if (ctx != null) {
                                      Scrollable.ensureVisible(
                                        ctx,
                                        duration: const Duration(
                                          milliseconds: 450,
                                        ),
                                        curve: Curves.easeOutCubic,
                                      );
                                    }
                                  },
                                ),
                              ),
                              for (var i = 0; i < topSongs.length; i++)
                                SongTile(
                                  key: ValueKey(
                                    ('top', topSongs[i].path, i),
                                  ),
                                  song: topSongs[i],
                                  songs: topSongs,
                                  l10n: l10n,
                                  collectionIndex: i,
                                  showPlayCount: true,
                                ),
                            ],
                          ),
                        ),
                        if (groupsForSections != null)
                          for (final section in _releaseSections(
                            groupsForSections,
                            l10n,
                          ))
                            SliverToBoxAdapter(
                              child: _ArtistReleaseRow(
                                title: section.title,
                                groups: section.groups,
                                artistName: titleToRender,
                              ),
                            ),
                        SliverToBoxAdapter(
                          key: _allSongsKey,
                          child: HomeSectionHeader(
                            title: l10n.allSongs,
                            padding: const EdgeInsets.fromLTRB(
                              21,
                              24,
                              16,
                              4,
                            ),
                          ),
                        ),
                      ],
                      if (groupedItems != null)
                        SliverList(
                          delegate: SliverChildBuilderDelegate((context, i) {
                            final item = groupedItems[i];
                            return item is _AlbumGroup
                                ? _AlbumGroupHeader(
                                    group: item,
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      20,
                                      8,
                                      8,
                                    ),
                                  )
                                : songRow(item as int);
                          }, childCount: groupedItems.length),
                        )
                      else if (sortedSongs.isNotEmpty)
                        // Dragging to reorder only makes sense while sortedSongs is
                        // actually the playlist's own saved order - once a sort
                        // option (title/artist/duration/...) is applied, a row's
                        // on-screen position no longer corresponds to a slot in
                        // playlist.songPaths that dragging could sensibly write to.
                        if (canReorderPlaylist)
                          SliverReorderableList(
                            // Equal-height rows let Flutter jump without laying out
                            // every intervening song. Measure one for text scaling.
                            prototypeItem: TickerMode(
                              enabled: false,
                              child: songRow(0),
                            ),
                            itemBuilder: (context, index) =>
                                songRow(index, reorderIndex: index),
                            itemCount: sortedSongs.length,
                            onReorderStart: (_) => AppHaptics.medium(),
                            onReorder: (oldIndex, newIndex) {
                              PlaylistService.reorderSong(
                                reactivePlaylist,
                                oldIndex,
                                newIndex,
                              );
                            },
                          )
                        else
                          SliverPrototypeExtentList(
                            prototypeItem: TickerMode(
                              enabled: false,
                              child: songRow(0),
                            ),
                            delegate: songDelegate,
                          ),
                      if (isArtist && ref.watch(onlineActiveProvider))
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                            child: _ExploreOnlineArtistCard(
                              artistName: titleToRender,
                              thumbnail: thumbnail,
                            ),
                          ),
                        ),
                      const SliverToBoxAdapter(
                        child: SizedBox(
                          height: 200,
                        ), // Added padding to fix navbar overlap
                      ),
                    ],
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: CollectionHeroBar(
                    controller: controller,
                    title: titleToRender,
                    meta: meta,
                    cover: _miniCover(
                      reactivePlaylist,
                      artToRender,
                      imageUrlToRender,
                    ),
                    onBack: () =>
                        ref.read(appNavigationProvider.notifier).goBack(),
                    trailing: isArtist
                        ? _ArtistFollowButton(
                            artistName: titleToRender,
                            thumbnail: thumbnail,
                            height: 40,
                          )
                        : null,
                    action: reactivePlaylist != null
                        ? HeroRoundButton(
                            icon: LucideIcons.plus,
                            size: 40,
                            onTap: () => _showAddSongsHint(context),
                          )
                        : null,
                  ),
                ),
              ],
            );
            // In landscape, cap the reading width and center it instead of
            // stretching the song list edge-to-edge across the whole window.
            // One tree for both orientations, only the cap changes: swapping
            // the parent on rotation remounted the scroll view, the shared
            // controller briefly had two positions, and the hero bar's
            // `offset` threw (white screen on rotate).
            return CollectionScrollToEnd(
              bottomPadding: activeSong != null ? 100 : 16,
              builder: (controller) => Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isLandscape ? 700 : double.infinity,
                  ),
                  child: buildScrollView(controller),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// One horizontal card row of an artist page's releases: Albums, EPs or
/// Singles. Cards are 140 px with cover, name and year + track count.
class _ArtistReleaseRow extends ConsumerWidget {
  const _ArtistReleaseRow({
    required this.title,
    required this.groups,
    required this.artistName,
  });

  final String title;
  final List<_AlbumGroup> groups;
  final String artistName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HomeSectionHeader(
          title: title,
          padding: const EdgeInsets.fromLTRB(21, 20, 16, 12),
        ),
        SizedBox(
          height: 196,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: groups.length,
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (context, i) => _ArtistReleaseCard(
              group: groups[i],
              artistName: artistName,
            ),
          ),
        ),
      ],
    );
  }
}

/// One release card: tapping opens the album page — the stored Album row
/// when one exists (same path as the Albums grid), else a collection page
/// with exactly this group's songs.
class _ArtistReleaseCard extends ConsumerWidget {
  const _ArtistReleaseCard({required this.group, required this.artistName});

  final _AlbumGroup group;
  final String artistName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final name = group.album ?? l10n.singles;
    final details = [
      if (group.year != null) '${group.year}',
      l10n.songsCount(group.songs.length),
    ].join(' • ');
    return InkWell(
      onTap: () async {
        AppHaptics.light();
        final albums = ref.read(albumsProvider).value ?? const <Album>[];
        Album? album;
        for (final a in albums) {
          if (a.name.toLowerCase() == name.toLowerCase()) {
            album = a;
            break;
          }
        }
        final navigation = ref.read(appNavigationProvider.notifier);
        if (album != null) {
          await navigation.showAlbum(
            album,
            unknownArtist: l10n.unknownArtist,
          );
        } else {
          navigation.showCollection(
            title: name,
            subtitle: artistName,
            art: group.artPath,
            songs: group.songs,
          );
        }
      },
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 140,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: OptimizedImage(
                imagePath: group.artPath,
                width: 140,
                height: 140,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppFonts.jostStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              details,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppFonts.jostStyle(
                color: Colors.white.withValues(alpha: 0.5),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExploreOnlineArtistCard extends ConsumerWidget {
  const _ExploreOnlineArtistCard({required this.artistName, this.thumbnail});

  final String artistName;
  final String? thumbnail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return PremiumSection(
      useExpanded: false,
      borderRadius: BorderRadius.circular(16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      onTap: () => openArtistOnline(context, artistName),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Theme.of(
                context,
              ).colorScheme.primary.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(
              LucideIcons.sparkles,
              size: 20,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${l10n.onlineDiscover} $artistName',
                  style: AppFonts.jostStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.onlineEnabledDesc,
                  style: AppFonts.jostStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: 0.6),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            LucideIcons.chevronRight,
            size: 18,
            color: Colors.white.withValues(alpha: 0.5),
          ),
        ],
      ),
    );
  }
}
