import 'package:looper_player/core/providers/collection_navigation.dart';
import 'package:looper_player/ui/widgets/common/song_artist_picker.dart';
import 'package:looper_player/core/theme/app_fonts.dart';
import 'package:looper_player/core/utils/song_metadata.dart';
import 'package:flutter/material.dart';
import 'package:looper_player/features/online/presentation/online_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:looper_player/ui/widgets/common/highlighted_text.dart';
import 'package:looper_player/ui/widgets/common/optimized_image.dart';
import 'package:looper_player/ui/widgets/common/song_favorite_button.dart';
import 'package:looper_player/ui/widgets/common/playlist_reorderable_listener.dart';
import 'package:looper_player/ui/widgets/common/song_playback_overlay.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:looper_player/features/online/data/online_cache.dart';
import 'package:looper_player/features/online/data/online_downloader.dart';
import 'package:looper_player/features/online/presentation/online_providers.dart';
import 'package:looper_player/features/playback/presentation/providers/playback/playback_notifier.dart';
import 'package:looper_player/features/settings/presentation/providers/settings_notifier.dart';
import 'package:looper_player/core/providers/navigation_provider.dart';
import 'package:looper_player/core/services/storage/db_service.dart';
import 'package:isar_community/isar.dart';
import 'package:looper_player/l10n/app_localizations.dart';
import 'package:looper_player/ui/widgets/sheets/song_options_bottom_sheet.dart';
import 'package:looper_player/core/services/haptics/app_haptics.dart';
import 'package:looper_player/features/search/domain/lyric_snippet.dart'
    as search
    show lyricSnippet;

class SongTile extends ConsumerWidget {
  final Song song;
  final List<Song> songs;
  final AppLocalizations l10n;
  final String? searchQuery;
  final Playlist? playlist;
  final bool showAlbum;
  final bool selectionMode;
  final bool selected;
  final VoidCallback? onToggleSelect;
  final VoidCallback? onEnterSelection;
  // A displayed position is independent of whether sorting permits reordering.
  final int? collectionIndex;
  final int? reorderIndex;
  // Search-only extras: highlight the [searchQuery] match in the title, and
  // get told when a tap starts playback (not when it toggles a selection).
  final bool highlightTitle;
  final VoidCallback? onPlay;

  /// Top Songs rows: show the song's play count after the title area.
  /// Off everywhere else.
  final bool showPlayCount;

  /// Supplies the queue a tap plays when [songs] is only part of it - a list
  /// still loading at app start. Null plays [songs].
  final Future<List<Song>> Function()? resolveQueue;

  const SongTile({
    required this.song,
    required this.songs,
    required this.l10n,
    this.searchQuery,
    this.playlist,
    this.showAlbum = false,
    this.selectionMode = false,
    this.selected = false,
    this.onToggleSelect,
    this.onEnterSelection,
    this.collectionIndex,
    this.reorderIndex,
    this.highlightTitle = false,
    this.onPlay,
    this.resolveQueue,
    this.showPlayCount = false,
    super.key,
  });

  Future<void> _openArtist(BuildContext context, WidgetRef ref) async {
    if (song.artist == null || song.artist!.trim().isEmpty) return;
    // A song by several artists asks which one to open.
    final artistName = await pickSongArtist(context, song);
    if (artistName == null || !context.mounted) return;
    final navigation = ref.read(appNavigationProvider.notifier);
    openArtistOnline(
      context,
      artistName,
      offline: () => navigation.showArtistNamed(
        artistName,
        subtitle: l10n.artists,
        fallbackArt: song.artPath,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isCurrent = ref.watch(
      playbackProvider.select((s) => s.currentSong?.path == song.path),
    );
    final isPlaying =
        isCurrent && ref.watch(playbackProvider.select((s) => s.isPlaying));
    final isCollection = collectionIndex != null || playlist != null;
    final songSubtitle = artistAlbumLabel(
      song,
      l10n,
      showAlbum: (showAlbum || isCollection) && watchShowAlbum(ref),
    );

    final isUncachedOnline =
        song.isOnline &&
        !ref.watch(onlineActiveProvider) &&
        !OnlineCache.instance.isCached(song.videoId ?? '');

    // Downloaded badge: for online rows the persisted videoId set survives
    // a restart (the live downloads state covers this session); for local
    // file rows there is no videoId, so a file inside a download folder
    // counts as downloaded instead. Without this a downloaded song shows
    // as two rows on its artist page — the `yt:` row with the badge and
    // the file row without it — see song_dedupe.dart.
    final videoId = song.videoId;
    final downloadItem = videoId == null
        ? null
        : ref.watch(downloadsProvider.select((m) => m[videoId]));
    final isDownloadingSong =
        downloadItem?.status == DownloadStatus.queued ||
        downloadItem?.status == DownloadStatus.downloading;
    final downloadDirs =
        ref.watch(downloadFoldersProvider).value ?? const <String>{};
    final isDownloadedSong =
        (song.isOnline &&
            videoId != null &&
            (downloadItem?.status == DownloadStatus.completed ||
                ref.watch(downloadedVideoIdsProvider).contains(videoId))) ||
        (!song.isRemote && DownloadFolders.contains(song.path, downloadDirs));

    // The ListTile subtitle fills its column. Loosen those constraints so the
    // link only covers the smaller text, leaving row taps around it for Play.
    final subtitle = Align(
      alignment: Alignment.centerLeft,
      heightFactor: 1,
      child: InkWell(
        onTap: !selectionMode && song.artist?.trim().isNotEmpty == true
            ? () => _openArtist(context, ref)
            : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isUncachedOnline) ...[
              const Icon(LucideIcons.cloudOff, size: 12, color: Colors.white54),
              const SizedBox(width: 4),
            ],
            if (isDownloadedSong) ...[
              Icon(
                LucideIcons.check,
                size: 12,
                color: Theme.of(context).colorScheme.primary,
                semanticLabel: l10n.downloaded,
              ),
              const SizedBox(width: 4),
            ] else if (isDownloadingSong) ...[
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: Colors.white54,
                ),
              ),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                songSubtitle,
                style: AppFonts.jostStyle(
                  color: Colors.white.withValues(alpha: 0.5),
                  fontSize: 14,
                  height: 1.2,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );

    String? lyricSnippet;
    if (searchQuery != null && searchQuery!.isNotEmpty && song.lyrics != null) {
      lyricSnippet = search.lyricSnippet(song.lyrics!, searchQuery!);
    }

    final tile = Material(
      type: selected ? MaterialType.canvas : MaterialType.transparency,
      color: selected
          ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.08)
          : null,
      child: Opacity(
        opacity: isUncachedOnline ? 0.45 : 1.0,
        child: _SongTileBouncyTap(
          onTap: () {
            if (selectionMode) {
              onToggleSelect?.call();
              return;
            }
            if (isUncachedOnline) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Online music is turned off')),
              );
              return;
            }
            onPlay?.call();
            // A search result, with Search Plays Only That Song on.
            if ((searchQuery?.isNotEmpty ?? false) &&
                ref.read(settingsProvider).searchPlaysOnlySong) {
              ref.read(playbackProvider.notifier).playOnly(song);
              return;
            }
            final resolve = resolveQueue;
            if (resolve != null) {
              final notifier = ref.read(playbackProvider.notifier);
              resolve().then((queue) {
                final at = queue.indexWhere((s) => s.path == song.path);
                if (at == -1) {
                  notifier.play(song, sourcePlaylistId: playlist?.id);
                } else {
                  notifier.setPlaylist(
                    queue,
                    initialIndex: at,
                    sourcePlaylistId: playlist?.id,
                  );
                }
              });
              return;
            }
            final isCollection = collectionIndex != null || playlist != null;
            if (song.isOnline && !isCollection) {
              ref.read(playbackProvider.notifier).playOnlineWithRadio(song);
              return;
            }
            final index =
                collectionIndex ?? songs.indexWhere((s) => s.path == song.path);
            if (index != -1) {
              ref
                  .read(playbackProvider.notifier)
                  .setPlaylist(
                    songs,
                    initialIndex: index,
                    sourcePlaylistId: playlist?.id,
                  );
            } else {
              ref
                  .read(playbackProvider.notifier)
                  .play(song, sourcePlaylistId: playlist?.id);
            }
          },
          // A long-press on any row starts a selection (with that row already
          // checked) instead of requiring a separate "select" mode button -
          // there's nowhere else in this list a batch action could live.
          onLongPress: selectionMode ? null : onEnterSelection,
          child: ListTile(
            contentPadding: EdgeInsets.only(
              left: collectionIndex != null ? 8 : 24,
              right: 4,
              top: 0,
              bottom: 0,
            ),
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (collectionIndex != null)
                  // The number's 20 px plus the 12 px gap: a bigger tap
                  // target with the row's layout unchanged. The number is
                  // just a number now: queueing moved to the swipe gesture
                  // (see the Dismissible below), so there is no button here.
                  SizedBox(
                    width: 32,
                    height: 52,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: 20,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.center,
                          child: Text(
                            '${collectionIndex! + 1}',
                            maxLines: 1,
                            style: AppFonts.jostStyle(
                              color: Colors.white.withValues(alpha: 0.5),
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: Stack(
                    children: [
                      OptimizedImage(
                        imagePath: song.artPath,
                        width: 52,
                        height: 52,
                        fit: BoxFit.cover,
                      ),
                      if (isCurrent)
                        Positioned.fill(
                          child: SongPlaybackOverlay(isPlaying: isPlaying),
                        ),
                      if (selectionMode)
                        Positioned.fill(
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            curve: Curves.easeOutCubic,
                            color: selected
                                ? Colors.black.withValues(alpha: 0.35)
                                : Colors.transparent,
                            child: selected
                                ? Icon(
                                    LucideIcons.checkCircle2,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                    size: 24,
                                  )
                                : null,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            title: highlightTitle && !isCurrent
                ? highlightedText(
                    text: song.title,
                    query: searchQuery ?? '',
                    baseStyle: AppFonts.jostStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                    highlightStyle: AppFonts.jostStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  )
                : Text(
                    song.title,
                    style: AppFonts.jostStyle(
                      color: isCurrent
                          ? Theme.of(context).colorScheme.primary
                          : Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            subtitle: lyricSnippet != null
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      subtitle,
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.primary.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Theme.of(
                              context,
                            ).colorScheme.primary.withValues(alpha: 0.12),
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.quote,
                              size: 9,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: highlightedText(
                                text: lyricSnippet,
                                query: searchQuery ?? '',
                                baseStyle: AppFonts.jostStyle(
                                  color: Colors.white.withValues(alpha: 0.75),
                                  fontSize: 11,
                                  fontStyle: FontStyle.italic,
                                ),
                                highlightStyle: AppFonts.jostStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  )
                : subtitle,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showPlayCount && song.playCount > 0) ...[
                  Text(
                    l10n.playsCount(song.playCount),
                    style: AppFonts.jostStyle(
                      color: Colors.white.withValues(alpha: 0.5),
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                if (isCollection) SongFavoriteButton(song: song),
                IconButton(
                  padding: isCollection ? EdgeInsets.zero : null,
                  constraints: isCollection
                      ? const BoxConstraints.tightFor(width: 32, height: 36)
                      : null,
                  style: isCollection
                      ? IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        )
                      : null,
                  icon: Icon(
                    Icons.more_vert,
                    size: isCollection ? 20 : 24,
                    color: Colors.grey,
                  ),
                  onPressed: () => showSongOptionsBottomSheet(
                    context: context,
                    ref: ref,
                    song: song,
                    playlist: playlist,
                    showEqualizerAndTechnicalInfoOptions: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final Widget row = reorderIndex == null
        ? tile
        : PlaylistReorderableListener(
            index: reorderIndex!,
            enabled: !selectionMode,
            child: tile,
          );
    // Queueing by swipe, only on collection rows (playlists, albums,
    // artist pages — the same SongTile everywhere else keeps its own
    // behaviour): the row stays in place, the swipe only queues the song.
    // Right adds it to the END of the up-next queue — after the song
    // playing now and after any songs swiped in before it, in swipe
    // order. Left adds it to the FRONT — it plays right after the current
    // song, before the ones already queued. Reordering (long-press drag)
    // needs an 800 ms hold, so a quick swipe never starts it; selection
    // mode and uncached online rows never swipe.
    if (!isCollection || selectionMode || isUncachedOnline) return row;
    return Dismissible(
      key: ValueKey('queue-swipe-${collectionIndex ?? -1}-${song.path}'),
      direction: DismissDirection.horizontal,
      // A quarter-width flick is enough: the row is a queue action, not
      // a delete, so it should not need a full-width drag.
      dismissThresholds: const {
        DismissDirection.startToEnd: 0.25,
        DismissDirection.endToStart: 0.25,
      },
      confirmDismiss: (direction) async {
        AppHaptics.light();
        final notifier = ref.read(playbackProvider.notifier);
        final messenger = ScaffoldMessenger.of(context);
        if (direction == DismissDirection.startToEnd) {
          notifier.addToQueue(song);
          messenger.showSnackBar(
            SnackBar(
              content: Text(l10n.queueSwipeAddedToQueue(song.title)),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
            ),
          );
        } else {
          notifier.addNext(song);
          messenger.showSnackBar(
            SnackBar(
              content: Text(l10n.queueSwipePlayNext(song.title)),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
            ),
          );
        }
        // False: the row never leaves the list.
        return false;
      },
      background: _QueueSwipeBackground(
        alignment: Alignment.centerLeft,
        icon: LucideIcons.listPlus,
        label: l10n.queueSwipeAddLabel,
      ),
      secondaryBackground: _QueueSwipeBackground(
        alignment: Alignment.centerRight,
        icon: LucideIcons.skipForward,
        label: l10n.queueSwipeFirstLabel,
      ),
      child: row,
    );
  }
}

/// The coloured wash revealed while a collection row is swiped toward the
/// queue: an icon and a label on the side the finger is dragging from.
class _QueueSwipeBackground extends StatelessWidget {
  const _QueueSwipeBackground({
    required this.alignment,
    required this.icon,
    required this.label,
  });

  final Alignment alignment;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Theme.of(context).colorScheme.primary,
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 22),
          const SizedBox(width: 8),
          Text(
            label,
            style: AppFonts.jostStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _SongTileBouncyTap extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const _SongTileBouncyTap({
    required this.child,
    required this.onTap,
    this.onLongPress,
  });

  @override
  State<_SongTileBouncyTap> createState() => _SongTileBouncyTapState();
}

class _SongTileBouncyTapState extends State<_SongTileBouncyTap>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 90),
    );
    _scaleAnimation = Tween<double>(
      begin: 1.0,
      end: 0.97,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) => _controller.forward(),
      onTapUp: (_) {
        _controller.reverse();
        widget.onTap();
      },
      onTapCancel: () => _controller.reverse(),
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              AppHaptics.medium();
              widget.onLongPress!();
            },
      behavior: HitTestBehavior.opaque,
      // ScaleTransition builds a Transform, which always needs its own
      // compositing layer whenever it has a child -- even sitting still at
      // scale 1.0. With a long list of these tiles that's a permanent extra
      // layer per visible row for the ~99% of the time nothing's being
      // pressed, on top of the churn of allocating one per tile as
      // ListView.builder recycles rows during a fling. Only pay for that
      // layer while the press animation is actually running; otherwise
      // render the row directly with no Transform at all.
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          if (_controller.value == 0.0) return child!;
          return Transform.scale(scale: _scaleAnimation.value, child: child);
        },
        child: widget.child,
      ),
    );
  }
}
