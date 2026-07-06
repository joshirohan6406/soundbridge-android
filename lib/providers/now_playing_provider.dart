import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/now_playing.dart';

/// State provider for Now Playing metadata received from the host.
final nowPlayingProvider = StateProvider<NowPlaying>(
  (ref) => const NowPlaying(),
);
