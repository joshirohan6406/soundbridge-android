enum HostAudioSource {
  system(
    wireName: 'system',
    label: 'System audio',
    description: 'Best for music, videos, and games',
  ),
  microphone(
    wireName: 'microphone',
    label: 'Microphone',
    description: 'Fallback for voice and unsupported devices',
  );

  final String wireName;
  final String label;
  final String description;

  const HostAudioSource({
    required this.wireName,
    required this.label,
    required this.description,
  });

  static HostAudioSource fromName(String? wireName) {
    return HostAudioSource.values.firstWhere(
      (value) => value.wireName == wireName,
      orElse: () => HostAudioSource.system,
    );
  }
}
