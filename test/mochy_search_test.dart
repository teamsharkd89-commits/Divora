import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/features/online/data/parsers.dart';
import 'package:looper_player/features/search/domain/mochy_search.dart';

/// Mochy's top pick, as verified against the real YouTube Music answers
/// (probed 2026-12-07, anonymous, es/MX): the "wiggle" summary puts
/// Jason Derulo's "Wiggle (con Snoop Dogg)" first and the parody third,
/// so the pick is Jason — not by plays, but by YouTube's order breaking
/// the 140–140 tie. The lists themselves are never re-ranked.
void main() {
  OnlineSong song(
    String title,
    String artist, {
    bool isVideo = false,
    String videoId = '',
  }) => OnlineSong(
    videoId: videoId.isEmpty ? '$title|$artist' : videoId,
    title: title,
    artist: artist,
    album: null,
    thumbnail: null,
    videoType: isVideo ? videoTypeOfficial : videoTypeAlbum,
  );

  OnlineCollection artist(String name, String subtitle) => OnlineCollection(
    browseId: 'UC$name',
    title: name,
    kind: CollectionKind.artist,
    subtitle: subtitle,
    thumbnail: null,
  );

  OnlineCollection album(String title, String subtitle) => OnlineCollection(
    browseId: 'MPRE$title',
    title: title,
    kind: CollectionKind.album,
    subtitle: subtitle,
    thumbnail: null,
  );

  MochyTopItem itemOf(Object o) {
    if (o is OnlineSong) {
      return MochyTopItem(
        title: o.title,
        credits: o.artist ?? '',
        item: o,
        isVideoSong: o.isVideo,
      );
    }
    final c = o as OnlineCollection;
    return MochyTopItem(
      title: c.title,
      credits: c.kind == CollectionKind.artist ? '' : (c.subtitle ?? ''),
      item: c,
      isArtist: c.kind == CollectionKind.artist,
    );
  }

  group('pickTopResult', () {
    test('wiggle: Jason Derulo wins the 140-140 tie with the parody', () {
      // The real summary order for "wiggle": the card (The Wiggles,
      // artist), then Jason's song, the Wiggles album, the parody.
      final items = [
        itemOf(artist('The Wiggles', 'Artista • 9,93 M usuarios mensuales')),
        itemOf(song('Wiggle (con Snoop Dogg)', 'Jason Derulo')),
        itemOf(album('The Best Of The Wiggles', 'Álbum • The Wiggles • 2023')),
        itemOf(song('Wiggle (bark fart)', 'ProdBoingo')),
        itemOf(
          song('Wiggle (con Snoop Dogg)', 'Jason Derulo', isVideo: true),
        ),
      ];
      final top = pickTopResult(items, 'wiggle');
      expect(top?.item, isA<OnlineSong>());
      expect((top?.item as OnlineSong).title, 'Wiggle (con Snoop Dogg)');
      expect((top?.item as OnlineSong).artist, 'Jason Derulo');
      expect((top?.item as OnlineSong).isVideo, isFalse);
    });

    test('an artist only called what was typed takes the top at once', () {
      final items = [
        itemOf(song('Rattlin\' Bog', 'The Wiggles')),
        itemOf(artist('The Wiggles', 'Artista • 9,93 M usuarios mensuales')),
      ];
      final top = pickTopResult(items, 'the wiggles');
      expect(top?.item, isA<OnlineCollection>());
      expect((top?.item as OnlineCollection).title, 'The Wiggles');
    });

    test('blinding lights: the song beats its own video card', () {
      // The video card scores 200 - 5; the song scores 200.
      final items = [
        itemOf(
          song('Blinding Lights', 'The Weeknd', isVideo: true),
        ),
        itemOf(song('Blinding Lights', 'The Weeknd')),
      ];
      final top = pickTopResult(items, 'blinding lights');
      expect((top?.item as OnlineSong).isVideo, isFalse);
    });

    test('a track literally titled as typed outscores a suffixed one', () {
      // Mochy's rule, stated plainly: an exact title (+100) beats a
      // title with a tail. A "Wiggle" by anyone beats Jason Derulo's
      // "Wiggle (con Snoop Dogg)" for the card; the songs list itself
      // still follows YouTube's order, where Jason is first.
      final items = [
        itemOf(song('Wiggle (con Snoop Dogg)', 'Jason Derulo')),
        itemOf(song('Wiggle', 'Massianello')),
      ];
      final top = pickTopResult(items, 'wiggle');
      expect((top?.item as OnlineSong).title, 'Wiggle');
      expect((top?.item as OnlineSong).artist, 'Massianello');
    });
  });

  group('mergeSummarySongs', () {
    test('online order stands, local twin keeps its place', () {
      final online = [
        OnlineSong(
          videoId: 'aaa',
          title: 'Wiggle (con Snoop Dogg)',
          artist: 'Jason Derulo',
        ),
        OnlineSong(
          videoId: 'bbb',
          title: 'Wiggle (bark fart)',
          artist: 'ProdBoingo',
        ),
      ];
      final local = [
        Song()
          ..path = 'yt:bbb'
          ..title = 'Wiggle (bark fart)'
          ..artist = 'ProdBoingo',
        Song()
          ..path = '/music/local-wiggle.mp3'
          ..title = 'Wiggle'
          ..artist = 'Local Band',
      ];
      final merged = mergeSummarySongs(online: online, local: local);
      expect(merged.map((s) => s.title).toList(), [
        'Wiggle (con Snoop Dogg)',
        'Wiggle (bark fart)',
        'Wiggle',
      ]);
      // The parody keeps its downloaded local row, in place.
      expect(merged[1].path, 'yt:bbb');
    });
  });

  group('sectionOrderFromSummary', () {
    test('kinds follow the summary, the rest keep the default order', () {
      final summary = <OnlineSearchSection>[
        const OnlineSearchSection(
          title: 'Top result',
          songs: [
            OnlineSong(videoId: 'a', title: 'Wiggle (con Snoop Dogg)'),
          ],
          isCard: true,
        ),
        OnlineSearchSection(
          title: '',
          collections: [
            OnlineCollection(
              browseId: 'MPREx',
              title: 'The Best Of The Wiggles',
              kind: CollectionKind.album,
            ),
          ],
        ),
      ];
      final order = sectionOrderFromSummary(summary, {
        RankSection.songs,
        RankSection.albums,
        RankSection.artists,
      });
      expect(order, [
        RankSection.songs,
        RankSection.albums,
        RankSection.artists,
      ]);
    });
  });
}
