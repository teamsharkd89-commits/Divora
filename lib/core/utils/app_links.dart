/// Centralized repository for all external URLs, API endpoints, developer social links,
/// support links, and provider URLs used throughout Divora.
class AppLinks {
  AppLinks._();

  // App GitHub & Releases Links
  static const String githubRepo = 'https://github.com/teamsharkd89-commits/Divora';
  static const String githubReleasesApi =
      'https://api.github.com/repos/teamsharkd89-commits/Divora/releases/latest';

  /// Hand-uploaded builds, checked alongside the releases (see UpdateService).
  static const String githubMediaBuildsApi =
      'https://api.github.com/repos/teamsharkd89-commits/Divora/contents/media';
  static const String githubMediaRaw =
      'https://raw.githubusercontent.com/teamsharkd89-commits/Divora/main/media';
  static const String githubMediaBuildsWeb =
      'https://github.com/teamsharkd89-commits/Divora/tree/main/media';

  /// Everyone who has committed to the repo; the About screen's maintainers
  /// row is built from it, so new contributors show up without a release.
  static const String githubContributorsApi =
      'https://api.github.com/repos/teamsharkd89-commits/Divora/contributors';

  /// Public repo whose star count and page the About screen shows.
  static const String githubStatsRepoApi =
      'https://api.github.com/repos/teamsharkd89-commits/Divora';
  static const String githubStatsRepo =
      'https://github.com/teamsharkd89-commits/Divora';
  static const String githubReleasesWeb =
      'https://github.com/teamsharkd89-commits/Divora/releases';
  static const String playStoreWeb =
      'https://github.com/teamsharkd89-commits/Divora/releases'  // Divora has no Play Store listing; point at GitHub releases instead;

  // About > Socials. Empty until the channels exist; empty links do nothing.
  static const String socialDiscord = '';  // upstream Discord removed
  static const String socialGithub =
      'https://github.com/teamsharkd89-commits/Divora';
  static const String socialTelegram = '';  // upstream Telegram removed

  // Support & Donation
  static const String koFi = '';  // upstream Ko-fi removed

  /// UPI payment link (`upi://pay?pa=<vpa>&pn=Divora`). Empty hides the
  /// "Support Via UPI" row in setup.
  static const String upi = '';

  // Maintainers & Developer Profiles
  static const String nileshGithub = 'https://github.com/SthrNilshaaa';
  static const String nileshTelegram = 'https://t.me/neelshy';

  static const String karanGithub = 'https://github.com/sthrkaran';
  static const String karanTelegram = 'https://t.me/karanwhy';

  static const String madanGithub = '';
  static const String madanTelegram = '';

  // Media & Metadata API Endpoints
  static const String deezerApiBase = 'https://api.deezer.com';
  static const String iTunesSearchUrl = 'https://itunes.apple.com/search';
  static const String lrcRedApiBase = 'https://lrc.red';

  /// Primary first. (The two vercel.app mirrors am-lyrics also lists were
  /// returning 402 DEPLOYMENT_DISABLED as of 2026-09-27, so they're gone.)
  static const List<String> lyricsPlusMirrors = [
    'https://lyricsplus.binimum.org',
    'https://lyricsplus.prjktla.workers.dev',
  ];

  // Lyrics Providers Web Links
  static const String lrcRedWeb = 'https://lrc.red';
  static const String lyricsPlusWeb = 'https://lyricsplus.binimum.org';
  static const String lrclibWeb = 'https://lrclib.net';
  static const String musicBrainzWeb = 'https://musicbrainz.org';
  static const String geniusWeb = 'https://genius.com';
  static const String musixmatchWeb = 'https://www.musixmatch.com';
  static const String azlyricsWeb = 'https://www.azlyrics.com';
  static const String lyricsmintWeb = 'https://www.lyricsmint.com';
  static const String lyricfindWeb = 'https://www.lyricfind.com';
  static const String lyricsOvhWeb = 'https://lyrics.ovh';
  static const String amllWeb = 'https://amll.dev';
  static const String neteaseWeb = 'https://music.163.com';
  static const String kugouWeb = 'https://www.kugou.com';
  static const String lyricifyWeb = 'https://lyricify.app';
  static const String betterLyricsWeb = 'https://lyrics-api.boidu.dev';
  static const String betterLyricsQqWeb = 'https://lyrics-api.boidu.dev/qq';
  static const String simpMusicWeb = 'https://simpmusic.org';
  static const String paxsenixWeb = 'https://lyrics.paxsenix.org';
  static const String unisonWeb = 'https://unison.boidu.dev';
  static const String biniLyricsWeb = 'https://lyrics-api.binimum.org';

  // Lyrics API endpoints (the ones above are the sites credited in About).
  static const String amllApiBase = 'https://api.amll.dev/v1/lyrics';
  static const String neteaseApiBase = 'https://music.163.com/api';
  static const String kugouSongSearchUrl =
      'https://mobiles.kugou.com/api/v3/search/song';
  static const String kugouLyricsBase = 'https://lyrics.kugou.com';
  static const String musixmatchApiBase = 'https://apic.musixmatch.com/ws/1.1';
  static const String lyricifyApiUrl =
      'https://api.lyricify.app/lyrics/get/mobile/new';
  static const String creditsFmResolveUrl =
      'https://api.credits.fm/v1/resolve/track';

  // Credits: projects our word-synced lyrics build on (see About).
  static const String inzxSource = 'https://github.com/nirmaleeswar30/Inzx';
  static const String lyricsPlusSource =
      'https://github.com/ibratabian17/lyricsplus';
  static const String amLyricsSource = 'https://github.com/binimum/am-lyrics';
  static const String morphePatchesSource =
      'https://github.com/MorpheApp/morphe-patches';

  // Credits: online streaming (see About).
  static const String youtubeMusicWeb = 'https://music.youtube.com';
  static const String kodaSource = 'https://github.com/Ivorisnoob/Koda';
  static const String ytDlpSource = 'https://github.com/yt-dlp/yt-dlp';
}
