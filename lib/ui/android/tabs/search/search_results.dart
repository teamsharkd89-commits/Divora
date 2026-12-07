part of 'android_search_tab.dart';

/// The scrolling results for one [kind]. In [_SearchKind.all] each kind gets
/// a short preview with a "View All" that narrows to it; the other kinds
/// list their matches in full.
class _SearchResultsBody extends ConsumerWidget {
  // How many songs / rows the overview shows per kind before "View All".
  static const _previewSongs = 4;
  static const _previewRows = 3;

  final SearchResults results;
  final String query;
  final _SearchKind kind;
  final Set<String> selected;
  final ValueChanged<_SearchKind> onShowKind;
  final ValueChanged<Song> onToggle;
  final VoidCallback onSelectAll;
  final VoidCallback onRemember;

  const _SearchResultsBody({
    required this.results,
    required this.query,
    required this.kind,
    required this.selected,
    required this.onShowKind,
    required this.onToggle,
    required this.onSelectAll,
    required this.onRemember,
  });

  Widget _song(AppLocalizations l10n, Song song) => SongTile(
    key: ValueKey(song.path),
    song: song,
    l10n: l10n,
    songs: results.songs,
    searchQuery: query,
    highlightTitle: true,
    onPlay: onRemember,
    selectionMode: selected.isNotEmpty,
    selected: selected.contains(song.path),
    onToggleSelect: () => onToggle(song),
    onEnterSelection: () => onToggle(song),
  );

  Widget _artistRow(WidgetRef ref, AppLocalizations l10n, Artist artist) =>
      _ResultRow(
        thumb: _Thumb(
          path: artist.artPath,
          icon: LucideIcons.user,
          round: true,
        ),
        title: artist.name,
        subtitle: l10n.artist,
        query: query,
        onTap: () {
          onRemember();
          _openArtist(ref, l10n, artist);
        },
      );

  Widget _albumRow(WidgetRef ref, AppLocalizations l10n, Album album) =>
      _ResultRow(
        thumb: _Thumb(path: album.artPath, icon: LucideIcons.disc3),
        title: album.name,
        subtitle: album.artist ?? l10n.unknownArtist,
        query: query,
        onTap: () {
          onRemember();
          _openAlbum(ref, l10n, album);
        },
      );

  Widget _playlistRow(
    WidgetRef ref,
    AppLocalizations l10n,
    Playlist playlist,
  ) => _ResultRow(
    thumb: const _Thumb(icon: LucideIcons.listMusic, accent: true),
    title: playlist.name,
    subtitle: l10n.songsCount(playlist.songPaths.length),
    query: query,
    onTap: () {
      onRemember();
      _openPlaylist(ref, l10n, playlist);
    },
  );

  Widget _genreRow(WidgetRef ref, AppLocalizations l10n, String genre) =>
      _ResultRow(
        thumb: const _Thumb(icon: LucideIcons.tag, accent: true),
        title: genre,
        subtitle: l10n.genre,
        query: query,
        onTap: () {
          onRemember();
          _openGenre(ref, l10n, genre);
        },
      );

  /// A titled preview of [items] for the overview: the first few rows, and a
  /// "View All" that switches to [kind] when there are more.
  List<Widget> _previewSection<T>({
    required AppLocalizations l10n,
    required String title,
    required _SearchKind kind,
    required List<T> items,
    required Widget Function(T item) row,
  }) {
    if (items.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: _SectionHeader(
          label: l10n.searchMatchingEyebrow,
          title: title,
          actionLabel: items.length > _previewRows ? l10n.viewAll : null,
          onAction: () => onShowKind(kind),
        ),
      ),
      searchCardSliver(
        SliverList.list(
          children: [for (final item in items.take(_previewRows)) row(item)],
        ),
      ),
    ];
  }

  List<Widget> _overview(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    // The ranked best match: YouTube Music's own card, or the best of the
    // ranked songs and collections when there is no card. A downloaded
    // twin shows its local row, not a second copy.
    final topSong = results.topSong;
    final topCollection = results.topCollection;
    final Song? topSongRow = topSong == null
        ? null
        : results.songs
                .where((s) => s.path == 'yt:${topSong.videoId}')
                .firstOrNull ??
            topSong.toSong();
    // The song the top card shows: the ranked top when there is one, the
    // first song otherwise. The songs preview skips it, so it is never
    // shown twice.
    final topRowSong =
        topSongRow ?? (results.songs.isEmpty ? null : results.songs.first);
    final previewSongs = results.songs
        .where((s) => s != topRowSong)
        .take(_previewSongs)
        .toList();
    final widgets = <Widget>[
      if (topSongRow != null || topCollection != null) ...[
        SliverToBoxAdapter(
          child: _SectionHeader(
            label: l10n.searchTopEyebrow,
            title: l10n.searchResultTitle,
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: topCollection != null
                ? _TopResultCollectionCard(
                    collection: topCollection,
                    query: query,
                    onOpen: onRemember,
                  )
                : _TopResultCard(
                    song: topSongRow!,
                    query: query,
                    onPlay: onRemember,
                  ),
          ),
        ),
      ] else if (results.songs.isNotEmpty) ...[
        // Offline (or no card): the first song is the top result, as before.
        SliverToBoxAdapter(
          child: _SectionHeader(
            label: l10n.searchTopEyebrow,
            title: l10n.searchResultTitle,
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _TopResultCard(
              song: results.songs.first,
              query: query,
              onPlay: onRemember,
            ),
          ),
        ),
      ],
    ];
    // Sections, best-matching first (see search_rank.dart); genres are
    // local only and always last.
    for (final section in results.sectionOrder) {
      switch (section) {
        case RankSection.songs:
          widgets.addAll(_songsPreview(l10n, previewSongs));
        case RankSection.artists:
          widgets.addAll(_artistsPreview(context, ref, l10n));
        case RankSection.albums:
          widgets.addAll(_albumsPreview(context, ref, l10n));
        case RankSection.playlists:
          widgets.addAll(_playlistsPreview(context, ref, l10n));
      }
    }
    widgets.addAll(
      _previewSection(
        l10n: l10n,
        title: l10n.genres,
        kind: _SearchKind.genres,
        items: results.genres,
        row: (genre) => _genreRow(ref, l10n, genre),
      ),
    );
    return widgets;
  }

  List<Widget> _songsPreview(AppLocalizations l10n, List<Song> previewSongs) {
    if (previewSongs.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: _SectionHeader(
          label: l10n.searchMatchingEyebrow,
          title: l10n.songs,
          actionLabel: results.songs.length > _previewSongs + 1
              ? l10n.viewAll
              : null,
          onAction: () => onShowKind(_SearchKind.songs),
        ),
      ),
      searchCardSliver(
        SliverList.list(
          children: [for (final song in previewSongs) _song(l10n, song)],
        ),
      ),
    ];
  }

  /// One online artist / album / playlist row, as in the kind tabs.
  Widget _onlineCollectionRow(
    BuildContext context,
    AppLocalizations l10n,
    OnlineCollection c,
  ) => _ResultRow(
    thumb: _Thumb(
      url: c.thumbnail,
      icon: c.kind == CollectionKind.artist
          ? LucideIcons.user
          : LucideIcons.disc3,
      round: c.kind == CollectionKind.artist,
    ),
    title: c.title,
    subtitle:
        c.subtitle ??
        switch (c.kind) {
          CollectionKind.artist => l10n.artist,
          CollectionKind.album => l10n.albums,
          CollectionKind.playlist => l10n.playlists,
        },
    query: query,
    onTap: () {
      onRemember();
      openOnlineCollection(context, c);
    },
  );

  List<Widget> _artistsPreview(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    final online = results.onlineArtists;
    final local = results.artists;
    if (online.isEmpty && local.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: _SectionHeader(
          label: l10n.searchMatchingEyebrow,
          title: l10n.artists,
          actionLabel: online.length + local.length > 4 ? l10n.viewAll : null,
          onAction: () => onShowKind(_SearchKind.artists),
        ),
      ),
      if (online.isNotEmpty)
        searchCardSliver(
          SliverList.list(
            children: [
              for (final c in online.take(_previewRows))
                _onlineCollectionRow(context, l10n, c),
            ],
          ),
        ),
      if (local.isNotEmpty)
        SliverToBoxAdapter(
          child: SizedBox(
            height: 132,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemCount: local.length,
              itemBuilder: (context, index) {
                final artist = local[index];
                return _ArtistBubble(
                  artist: artist,
                  onTap: () {
                    onRemember();
                    _openArtist(ref, l10n, artist);
                  },
                );
              },
            ),
          ),
        ),
    ];
  }

  List<Widget> _albumsPreview(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    final online = results.onlineAlbums;
    final local = results.albums;
    if (online.isEmpty && local.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: _SectionHeader(
          label: l10n.searchMatchingEyebrow,
          title: l10n.albums,
          actionLabel: online.length + local.length > 3 ? l10n.viewAll : null,
          onAction: () => onShowKind(_SearchKind.albums),
        ),
      ),
      if (online.isNotEmpty)
        searchCardSliver(
          SliverList.list(
            children: [
              for (final c in online.take(_previewRows))
                _onlineCollectionRow(context, l10n, c),
            ],
          ),
        ),
      if (local.isNotEmpty)
        SliverToBoxAdapter(
          child: SizedBox(
            height: 184,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemCount: local.length,
              itemBuilder: (context, index) {
                final album = local[index];
                return _AlbumCard(
                  album: album,
                  onTap: () {
                    onRemember();
                    _openAlbum(ref, l10n, album);
                  },
                );
              },
            ),
          ),
        ),
    ];
  }

  List<Widget> _playlistsPreview(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    final online = results.onlinePlaylists;
    final local = results.playlists;
    if (online.isEmpty && local.isEmpty) return const [];
    final total = online.length + local.length;
    return [
      SliverToBoxAdapter(
        child: _SectionHeader(
          label: l10n.searchMatchingEyebrow,
          title: l10n.playlists,
          actionLabel: total > _previewRows ? l10n.viewAll : null,
          onAction: () => onShowKind(_SearchKind.playlists),
        ),
      ),
      searchCardSliver(
        SliverList.list(
          children: [
            for (final c in online.take(_previewRows))
              _onlineCollectionRow(context, l10n, c),
            if (online.length < _previewRows)
              for (final playlist
                  in local.take(_previewRows - online.length))
                _playlistRow(ref, l10n, playlist),
          ],
        ),
      ),
    ];
  }

  List<Widget> _allSongs(AppLocalizations l10n) => [
    if (results.songs.isNotEmpty)
      SliverToBoxAdapter(
        child: _SectionHeader(
          title: l10n.songsCount(results.songs.length),
          quiet: true,
          actionLabel: l10n.selectAll,
          onAction: onSelectAll,
        ),
      ),
    searchCardSliver(
      SliverList.builder(
        itemCount: results.songs.length,
        itemBuilder: (context, index) => _song(l10n, results.songs[index]),
      ),
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final slivers = switch (kind) {
      _SearchKind.all => _overview(context, ref, l10n),
      _SearchKind.songs => _allSongs(l10n),
      _SearchKind.artists => [
        const SliverToBoxAdapter(child: SizedBox(height: 4)),
        searchCardSliver(
          SliverList.builder(
            itemCount: results.artists.length,
            itemBuilder: (context, index) =>
                _artistRow(ref, l10n, results.artists[index]),
          ),
        ),
      ],
      _SearchKind.albums => [
        const SliverToBoxAdapter(child: SizedBox(height: 4)),
        searchCardSliver(
          SliverList.builder(
            itemCount: results.albums.length,
            itemBuilder: (context, index) =>
                _albumRow(ref, l10n, results.albums[index]),
          ),
        ),
      ],
      _SearchKind.playlists => [
        const SliverToBoxAdapter(child: SizedBox(height: 4)),
        searchCardSliver(
          SliverList.builder(
            itemCount: results.playlists.length,
            itemBuilder: (context, index) =>
                _playlistRow(ref, l10n, results.playlists[index]),
          ),
        ),
      ],
      _SearchKind.genres => [
        const SliverToBoxAdapter(child: SizedBox(height: 4)),
        searchCardSliver(
          SliverList.builder(
            itemCount: results.genres.length,
            itemBuilder: (context, index) =>
                _genreRow(ref, l10n, results.genres[index]),
          ),
        ),
      ],
    };

    return CustomScrollView(
      // A fresh scroll position per kind, so switching chips starts at the
      // top instead of wherever the previous list was left.
      key: ValueKey(kind),
      physics: const LooperScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        ...slivers,
        if (kind == _SearchKind.all || kind == _SearchKind.songs)
          OnlineSearchSliver(
            query: query,
            hideIds: {for (final s in results.songs) s.path},
            songsOnly: kind == _SearchKind.songs,
          ),
        if (switch (kind) {
              _SearchKind.artists => CollectionKind.artist,
              _SearchKind.albums => CollectionKind.album,
              _SearchKind.playlists => CollectionKind.playlist,
              _ => null,
            }
            case final cardKind?)
          _OnlineCardsSliver(
            query: query,
            kind: cardKind,
            onRemember: onRemember,
          ),
        // Clears the mini player and navigation bar.
        const SliverToBoxAdapter(child: SizedBox(height: 180)),
      ],
    );
  }
}

