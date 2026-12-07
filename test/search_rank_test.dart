import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/features/online/data/parsers.dart';
import 'package:looper_player/features/search/domain/search_rank.dart';

/// The search ranker, Prism's way: the song a title is known for leads,
/// not the parody or the trending track of the same name. Mirrors the
/// cases in Prism's SearchAccuracyLiveTest, plus the "wiggle" case that
/// v3.2.20 got wrong on Daniel's phone.
void main() {
  OnlineSong song(String title, String artist, {int? plays}) => OnlineSong(
    videoId: '$title|$artist',
    title: title,
    artist: artist,
    album: null,
    thumbnail: null,
    plays: plays,
  );

  OnlineCollection artist(String name, String subtitle) => OnlineCollection(
    browseId: 'UC$name',
    title: name,
    kind: CollectionKind.artist,
    subtitle: subtitle,
    thumbnail: null,
  );

  group('rankTopSearch', () {
    test('wiggle: Jason Derulo first, parody below', () {
      final ranked = rankTopSearch(
        query: 'wiggle',
        // YouTube's signed order put the parody first; the most played
        // song of the title is Jason Derulo's.
        songs: [
          song('Wiggle (bark fart)', 'ProdBoingo', plays: 12000),
          song('Wiggle', 'Massianello', plays: 8000),
          song('Wiggle (con Snoop Dogg)', 'Jason Derulo', plays: 189000000),
          song('Wiggle', 'Zoe Osama', plays: 5000),
        ],
        artists: [artist('Jason Derulo', 'Artist • 444M monthly audience')],
        albums: const [],
        playlists: const [],
      );
      expect(ranked.topSong?.title, 'Wiggle (con Snoop Dogg)');
      expect(ranked.topSong?.artist, 'Jason Derulo');
      expect(ranked.songs.first.title, 'Wiggle (con Snoop Dogg)');
      expect(ranked.songs[1].title, isNot('Wiggle (con Snoop Dogg)'));
    });

    test('wiggle: YouTube\'s own top card is Jason Derulo', () {
      final ranked = rankTopSearch(
        query: 'wiggle',
        songs: [
          song('Wiggle (bark fart)', 'ProdBoingo', plays: 12000),
          song('Wiggle (con Snoop Dogg)', 'Jason Derulo', plays: 189000000),
        ],
        artists: const [],
        albums: const [],
        playlists: const [],
        cardSong: song(
          'Wiggle (con Snoop Dogg)',
          'Jason Derulo',
          plays: 189000000,
        ),
      );
      expect(ranked.topSong?.artist, 'Jason Derulo');
      expect(ranked.songs.first.artist, 'Jason Derulo');
    });

    test('upside down: Jack Johnson over Diana Ross and the trending one', () {
      final ranked = rankTopSearch(
        query: 'upside down',
        songs: [
          song('Upside Down', 'Diana Ross', plays: 45000000),
          song('Upside Down', 'Jack Johnson', plays: 189000000),
          song('Upside Down', 'Hazbin Hotel', plays: 30000000),
        ],
        artists: const [],
        albums: const [],
        playlists: const [],
      );
      expect(ranked.topSong?.artist, 'Jack Johnson');
    });

    test('halo: Beyoncé\'s song joins from the unfiltered page', () {
      final ranked = rankTopSearch(
        query: 'halo',
        songs: [
          song('Halo (Original Soundtrack)', 'Various Artists', plays: 2000000),
          song('Halo (Live)', 'LP', plays: 900000),
        ],
        artists: const [],
        albums: const [],
        playlists: const [],
        pageSongs: [song('Halo', 'Beyoncé', plays: 2700000000)],
      );
      expect(ranked.topSong?.artist, 'Beyoncé');
      expect(ranked.topSong?.title, 'Halo');
    });

    test('creep: Radiohead\'s song over TLC\'s', () {
      final ranked = rankTopSearch(
        query: 'creep',
        songs: [
          song('Creep', 'TLC', plays: 900000000),
          song('Creep', 'Radiohead', plays: 1800000000),
        ],
        artists: [artist('Radiohead', 'Artist • 444M monthly audience')],
        albums: const [],
        playlists: const [],
      );
      expect(ranked.topSong?.artist, 'Radiohead');
    });

    test('after hours: The Weeknd over the instrumental cover', () {
      final ranked = rankTopSearch(
        query: 'after hours',
        songs: [
          song('After Hours (Instrumental)', 'Cover Band', plays: 3000000),
          song('After Hours', 'The Weeknd', plays: 1200000000),
        ],
        artists: const [],
        albums: const [],
        playlists: const [],
      );
      expect(ranked.topSong?.artist, 'The Weeknd');
    });

    test('blinding lights: a knock-off card does not take the top', () {
      final ranked = rankTopSearch(
        query: 'blinding lights',
        songs: [
          song('Blinding Lights', 'The Weeknd', plays: 4200000000),
        ],
        artists: const [],
        albums: const [],
        playlists: const [],
        cardSong: song(
          'Blinding Lights (Reggae Flip)',
          'DJ Cover',
          plays: 400000,
        ),
      );
      expect(ranked.topSong?.artist, 'The Weeknd');
    });

    test('roar: Katy Perry\'s song over the artist called ROAR', () {
      final ranked = rankTopSearch(
        query: 'roar',
        songs: [
          song('Roar', 'ROAR', plays: 50000000),
          song('Roar', 'Katy Perry', plays: 3900000000),
        ],
        artists: [artist('ROAR', 'Artist • 12M monthly audience')],
        albums: const [],
        playlists: const [],
      );
      expect(ranked.topSong?.artist, 'Katy Perry');
    });
  });

  group('matchScore', () {
    test('a same-title parody scores like the hit; plays break the tie', () {
      expect(matchScore('wiggle', 'Wiggle (bark fart)', ''), 0.97);
      expect(matchScore('wiggle', 'Wiggle (con Snoop Dogg)', ''), 0.97);
    });

    test('a knock-off version scores below the real one', () {
      expect(
        matchScore('after hours', 'After Hours (Instrumental)', ''),
        0.7,
      );
      expect(matchScore('after hours', 'After Hours', ''), 1.0);
    });
  });
}
