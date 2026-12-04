import 'dart:async';

import 'package:looper_player/core/motion/app_routes.dart';
import 'package:looper_player/core/motion/looper_scroll_physics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:isar_community/isar.dart';
import 'package:looper_player/core/services/haptics/app_haptics.dart';
import 'package:looper_player/core/services/storage/db_service.dart';
import 'package:looper_player/core/theme/app_fonts.dart';
import 'package:looper_player/core/utils/l10n.dart';
import 'package:looper_player/features/online/data/account_data_sync.dart';
import 'package:looper_player/features/online/data/online_api.dart';
import 'package:looper_player/features/online/data/online_page_cache.dart';
import 'package:looper_player/features/online/data/parsers.dart';
import 'package:looper_player/features/online/presentation/online_providers.dart';
import 'package:looper_player/features/playlists/data/services/playlist_service.dart';
import 'package:looper_player/features/playlists/presentation/screens/playlist_view.dart';
import 'package:looper_player/features/playlists/presentation/widgets/playlist_artwork.dart';
import 'package:looper_player/ui/android/widgets/premium_section.dart';
import 'package:looper_player/ui/widgets/common/optimized_image.dart';
import 'package:looper_player/ui/widgets/sheets/app_bottom_sheet.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Picks a playlist for [songs] from a bottom sheet — local playlists on
/// this device and the account's YouTube Music playlists, each with its
/// cover and song count, plus a button to create a new local one — and
/// adds them. Returns the playlist's name, or null if the sheet was
/// dismissed or the add failed.
///
/// [suggestedName] pre-fills the new-playlist name field.
Future<String?> showAddToPlaylistSheet(
  BuildContext context,
  List<Song> songs, {
  String suggestedName = '',
}) async {
  if (songs.isEmpty) return null;
  final choice = await showModalBottomSheet<Object>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _AddToPlaylistSheet(songs: songs),
  );
  if (choice == null || !context.mounted) return null;

  if (choice is Playlist) {
    final already =
        songs.where((song) => choice.songPaths.contains(song.path)).length;
    if (await _cancelDuplicateAdd(context, choice.name, already)) {
      return null;
    }
    await PlaylistService.addSongsToPlaylist(
      choice,
      songs,
      allowDuplicates: already > 0,
    );
    return choice.name;
  }

  if (choice is OnlineCollection) {
    return _addToOnlinePlaylist(context, choice, songs);
  }

  final name = await _askPlaylistName(context, suggestedName);
  if (name == null || !context.mounted) return null;
  // Playlist names are unique, so "new" with a name already in use adds to
  // that playlist instead of failing.
  final sameName = await DbService.isar.playlists
      .filter()
      .nameEqualTo(name)
      .findFirst();
  if (sameName != null) {
    final already =
        songs.where((song) => sameName.songPaths.contains(song.path)).length;
    if (await _cancelDuplicateAdd(context, sameName.name, already)) {
      return null;
    }
    await PlaylistService.addSongsToPlaylist(
      sameName,
      songs,
      allowDuplicates: already > 0,
    );
  } else {
    await PlaylistService.createWithSongs(name, songs);
  }
  return name;
}

/// Adds [songs] to a YouTube Music playlist and refreshes the account data
/// so the Library shows the new song right away. Returns the playlist's
/// name on success, null otherwise (with a snackbar explaining why).
Future<String?> _addToOnlinePlaylist(
  BuildContext context,
  OnlineCollection collection,
  List<Song> songs,
) async {
  final l10n = context.l10n;
  // Only songs with a YouTube Music video id can join a YouTube Music
  // playlist; local-only files are skipped, never matched by title.
  final videoIds = <String>{
    for (final song in songs)
      if (song.videoId != null) song.videoId!,
  }.toList();
  final skipped = songs.length - videoIds.length;
  if (videoIds.isEmpty) {
    _showSnack(context, l10n.ytNoVideoIds);
    return null;
  }
  // The cached page of this list, if it was ever opened online, says
  // which songs it already holds — a free check, no network. Without a
  // cached page there is nothing to check against and the add goes ahead
  // unwarned (YouTube itself may still dedupe server-side).
  final cachedPage = await OnlinePageCache.read(collection.browseId);
  if (cachedPage != null) {
    final cachedIds = {for (final song in cachedPage.songs) song.videoId};
    final already = videoIds.where(cachedIds.contains).length;
    if (await _cancelDuplicateAdd(context, collection.title, already)) {
      return null;
    }
  }
  OnlinePlaylistAddResult result;
  try {
    result = await OnlineApi.addToPlaylist(collection, videoIds);
  } on OnlinePlaylistAddException catch (e) {
    if (!context.mounted) return null;
    _showSnack(
      context,
      e.notSignedIn
          ? l10n.ytPlaylistNotSignedIn
          : l10n.ytPlaylistAddFailed(collection.title),
    );
    return null;
  } catch (_) {
    if (!context.mounted) return null;
    _showSnack(context, l10n.ytPlaylistAddFailed(collection.title));
    return null;
  }
  if (!context.mounted) return null;
  // The playlist's own page refetches its songs at once; the account
  // lists (with their song counts) refresh from a background sync.
  final container = ProviderScope.containerOf(context);
  container.invalidate(onlinePageProvider(collection.browseId));
  unawaited(
    AccountDataSync.sync().then(
      (_) => container.read(accountDataRevisionProvider.notifier).bump(),
    ),
  );
  final failed = result.failed + skipped;
  _showSnack(
    context,
    failed > 0
        ? l10n.addedToYtPlaylistSkipped(result.added, collection.title, failed)
        : l10n.addedToYtPlaylist(result.added, collection.title),
  );
  return collection.title;
}

/// Warns when [alreadyCount] of the songs are already in [playlistName]
/// and asks whether to add them again. Returns true when the add must NOT
/// proceed (the user picked Cancel or dismissed the dialog), false when
/// there is nothing to warn about or the user confirmed adding again.
/// Cancel is the default: dismissing the dialog and the back gesture both
/// leave the playlist untouched.
Future<bool> _cancelDuplicateAdd(
  BuildContext context,
  String playlistName,
  int alreadyCount,
) async {
  if (alreadyCount <= 0) return false;
  final l10n = context.l10n;
  final confirmed = await showTaskDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: Theme.of(dialogContext).colorScheme.surfaceContainer,
      title: Text(
        alreadyCount == 1
            ? l10n.duplicateSongAlreadyInPlaylist(playlistName)
            : l10n.duplicateSongsAlreadyInPlaylist(
                alreadyCount,
                playlistName,
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(l10n.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(l10n.addAnyway),
        ),
      ],
    ),
  );
  return confirmed != true;
}

void _showSnack(BuildContext context, String message) {
  try {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  } catch (_) {
    // No scaffold above: the add itself already succeeded or failed
    // silently, nothing else to do.
  }
}

/// Popped from the sheet when "New Playlist" is tapped.
const _createNew = Object();

Future<String?> _askPlaylistName(BuildContext context, String suggested) {
  final l10n = context.l10n;
  final controller = TextEditingController(text: suggested)
    ..selection = TextSelection(baseOffset: 0, extentOffset: suggested.length);
  return showTaskDialog<String>(
    context: context,
    builder: (dialogContext) {
      void submit() {
        final name = controller.text.trim();
        if (name.isNotEmpty) Navigator.pop(dialogContext, name);
      }

      return AlertDialog(
        backgroundColor: Theme.of(dialogContext).colorScheme.surfaceContainer,
        title: Text(l10n.newPlaylist),
        content: TextField(
          controller: controller,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => submit(),
          decoration: InputDecoration(hintText: l10n.playlistNameHint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          TextButton(onPressed: submit, child: Text(l10n.create)),
        ],
      );
    },
  ).whenComplete(controller.dispose);
}

class _AddToPlaylistSheet extends ConsumerWidget {
  final List<Song> songs;

  const _AddToPlaylistSheet({required this.songs});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final playlists = ref.watch(playlistProvider);
    final onlineAsync = ref.watch(onlineAccountPlaylistsProvider);
    final onlinePlaylists = onlineAsync.value ?? const <OnlineCollection>[];
    final connected = ref.watch(isOnlineConnectedProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final paths = {for (final song in songs) song.path};
    final addingVideoIds = {
      for (final song in songs)
        if (song.videoId != null) song.videoId!,
    };
    final showBoth = playlists.isNotEmpty && onlinePlaylists.isNotEmpty;
    final isEmpty =
        playlists.isEmpty && onlinePlaylists.isEmpty && !onlineAsync.isLoading;

    return AppBottomSheetContainer(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.addToPlaylists,
            textAlign: TextAlign.center,
            style: AppFonts.jostStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 16),
          PremiumSection(
            borderRadius: BorderRadius.circular(16),
            height: 56,
            useExpanded: false,
            onTap: () {
              AppHaptics.light();
              Navigator.pop(context, _createNew);
            },
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(LucideIcons.plus, size: 20, color: accent),
                const SizedBox(width: 8),
                Text(
                  l10n.newPlaylist,
                  style: AppFonts.jostStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // Grows with the lists up to about half the screen, then scrolls.
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.5,
            ),
            child: SingleChildScrollView(
              physics: const LooperScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (onlineAsync.isLoading && playlists.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Text(
                        l10n.noPlaylistsCreated,
                        textAlign: TextAlign.center,
                        style: AppFonts.jostStyle(
                          color: Colors.white.withValues(alpha: 0.5),
                        ),
                      ),
                    )
                  else ...[
                    if (playlists.isNotEmpty) ...[
                      if (showBoth) _SectionLabel(l10n.onDevicePlaylists),
                      for (final playlist in playlists)
                        _LocalRow(
                          playlist: playlist,
                          hasAll: paths.every(
                            playlist.songPaths.contains,
                          ),
                          accent: accent,
                        ),
                    ],
                    if (onlinePlaylists.isNotEmpty) ...[
                      if (showBoth) _SectionLabel(l10n.ytMusic),
                      for (final collection in onlinePlaylists)
                        _OnlineRow(
                          collection: collection,
                          addingVideoIds: addingVideoIds,
                        ),
                    ],
                  ],
                  if (!connected)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        l10n.ytMusicListsHint,
                        textAlign: TextAlign.center,
                        style: AppFonts.jostStyle(
                          fontSize: 13,
                          color: Colors.white.withValues(alpha: 0.5),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;

  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
      child: Text(
        text,
        style: AppFonts.jostStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Colors.white.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}

class _LocalRow extends StatelessWidget {
  final Playlist playlist;
  final bool hasAll;
  final Color accent;

  const _LocalRow({
    required this.playlist,
    required this.hasAll,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () {
        AppHaptics.light();
        Navigator.pop(context, playlist);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Row(
          children: [
            PlaylistArtwork(
              songPaths: playlist.songPaths,
              coverPath: playlist.coverPath,
              size: 52,
              borderRadius: BorderRadius.circular(10),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    playlist.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.jostStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.songsCount(playlist.songPaths.length),
                    style: AppFonts.jostStyle(
                      fontSize: 13,
                      color: Colors.white.withValues(alpha: 0.5),
                    ),
                  ),
                ],
              ),
            ),
            // Already holds every song being added.
            if (hasAll)
              Icon(
                LucideIcons.checkCircle2,
                size: 20,
                color: accent,
              ),
          ],
        ),
      ),
    );
  }
}

class _OnlineRow extends StatefulWidget {
  final OnlineCollection collection;

  /// Video ids of the songs being added, for the "already in this list"
  /// check below.
  final Set<String> addingVideoIds;

  const _OnlineRow({required this.collection, required this.addingVideoIds});

  @override
  State<_OnlineRow> createState() => _OnlineRowState();
}

class _OnlineRowState extends State<_OnlineRow> {
  /// Read once: the cached page of this list, if it was ever opened
  /// online. Lists without a cached page get no check mark — fetching
  /// every list's page over the network just to render the sheet would
  /// be far too heavy, and the warning dialog still guards the add.
  late final Future<OnlinePage?> _cachedPage =
      OnlinePageCache.read(widget.collection.browseId);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final collection = widget.collection;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () {
        AppHaptics.light();
        Navigator.pop(context, collection);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 52,
                height: 52,
                child: OptimizedImage(
                  imageUrl: collection.thumbnail,
                  fit: BoxFit.cover,
                  placeholder: Container(
                    color: Colors.white.withValues(alpha: 0.05),
                    child: const Center(
                      child: Icon(
                        LucideIcons.listMusic,
                        size: 24,
                        color: Colors.white38,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          collection.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppFonts.jostStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              LucideIcons.cloud,
                              size: 10,
                              color: Colors.white70,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              l10n.ytMusic,
                              style: AppFonts.jostStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    collection.subtitle ?? l10n.ytMusic,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.jostStyle(
                      fontSize: 13,
                      color: Colors.white.withValues(alpha: 0.5),
                    ),
                  ),
                ],
              ),
            ),
            // Already holds every song being added (cached page only;
            // lists never opened online show no mark).
            FutureBuilder<OnlinePage?>(
              future: _cachedPage,
              builder: (context, snapshot) {
                final cached = snapshot.data;
                if (cached == null || widget.addingVideoIds.isEmpty) {
                  return const SizedBox.shrink();
                }
                final cachedIds = {
                  for (final song in cached.songs) song.videoId,
                };
                if (!widget.addingVideoIds.every(cachedIds.contains)) {
                  return const SizedBox.shrink();
                }
                return Icon(
                  LucideIcons.checkCircle2,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
