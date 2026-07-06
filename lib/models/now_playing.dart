/// Now Playing metadata broadcast by the host.
class NowPlaying {
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final int positionMs;
  final bool isPlaying;

  const NowPlaying({
    this.title = '',
    this.artist = '',
    this.album = '',
    this.durationMs = 0,
    this.positionMs = 0,
    this.isPlaying = false,
  });

  bool get isEmpty => title.isEmpty && artist.isEmpty;

  factory NowPlaying.fromJson(Map<String, dynamic> json) {
    return NowPlaying(
      title: json['title'] as String? ?? '',
      artist: json['artist'] as String? ?? '',
      album: json['album'] as String? ?? '',
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
      isPlaying: json['isPlaying'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'title': title,
        'artist': artist,
        'album': album,
        'durationMs': durationMs,
        'positionMs': positionMs,
        'isPlaying': isPlaying,
      };
}
