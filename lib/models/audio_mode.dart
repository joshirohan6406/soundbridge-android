enum AudioMode {
  movie(bufferMs: 80, label: 'Movie', description: 'Lip-sync accuracy'),
  music(bufferMs: 60, label: 'Music', description: 'Balanced listening'),
  gaming(bufferMs: 40, label: 'Gaming', description: 'Reaction-critical'),
  custom(bufferMs: 60, label: 'Custom', description: 'Manual precision');

  final int bufferMs;
  final String label;
  final String description;

  const AudioMode({
    required this.bufferMs,
    required this.label,
    required this.description,
  });

  int get modeCode => index;

  static AudioMode fromName(String name) {
    return AudioMode.values.firstWhere(
      (m) => m.name == name,
      orElse: () => AudioMode.music,
    );
  }
}
