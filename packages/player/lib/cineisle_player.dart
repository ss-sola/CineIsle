library;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'src/page.dart';
import 'src/request.dart';

export 'src/request.dart';
export 'src/preferences.dart';
export 'src/backend.dart' show PlaybackBackend;
export 'src/session.dart' show PlaybackSession;
export 'src/line_choice.dart'
    show
        matchingEpisode,
        episodeNumber,
        LineChoice,
        playbackChoices,
        LineTiming,
        fastestLine;
export 'src/page.dart' show CinePlayerPage, CinePlayerWindow;
export 'src/screen_mode.dart' show MobileScreenMode;

/// Must be called after WidgetsFlutterBinding.ensureInitialized().
void initializeCinePlayer() => MediaKit.ensureInitialized();

Widget buildPlayer(PlayerRequest request) => CinePlayerPage(request: request);

Route<void> buildPlayerRoute(PlayerRequest request) => MaterialPageRoute<void>(
  settings: const RouteSettings(name: '/player'),
  builder: (_) => buildPlayer(request),
);
