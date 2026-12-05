import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kfm/core/files/file_ref.dart';
import 'package:kfm/features/browse/ui/widgets/file_tile.dart';
import 'package:kfm/features/swipe/ui/file_viewer.dart';
import 'package:kfm/features/swipe/ui/swipe_card.dart';
import 'package:kfm/features/swipe/ui/swipe_deck_controller.dart';
import 'package:kfm/features/swipe/ui/video_controller_pool.dart';
import 'package:kfm/features/swipe/ui/video_surface.dart';

import '../../core/files/fake_file_source.dart';
import '../../helpers/pump_app.dart';
import 'fake_video.dart';

FileRef _video(String id) => FileRef(
  id: id,
  uri: '/s/$id.mp4',
  name: '$id.mp4',
  kind: FileKind.video,
  sizeBytes: 1,
  modifiedAt: DateTime.utc(2025),
  folderPath: '/s',
  origin: FileOrigin.local,
);

void main() {
  group('VideoControllerPool', () {
    test('keeps at most 2 alive, disposing the oldest', () async {
      final factory = FakeVideoFactory();
      final pool = VideoControllerPool(factory: factory.call);
      for (final id in ['a', 'b', 'c', 'd']) {
        await pool.obtain(_video(id));
      }
      await Future<void>.delayed(Duration.zero);
      expect(pool.aliveCount, 2);
      expect(factory.created[0].calls, contains('dispose'));
      expect(factory.created[1].calls, contains('dispose'));
      expect(factory.created[3].calls, isNot(contains('dispose')));
      expect(factory.created[3].calls, [
        'initialize',
        'looping true',
        'volume 0.0',
      ]);
    });

    test('never evicts a player that is playing (S22 red screen)', () async {
      final factory = FakeVideoFactory();
      final pool = VideoControllerPool(factory: factory.call);
      await pool.obtain(_video('viewer'));
      pool.setPlaying('viewer', playing: true);
      // The deck behind the viewer obtains its current + next + another.
      for (final id in ['deck1', 'deck2', 'deck3']) {
        await pool.obtain(_video(id));
      }
      await Future<void>.delayed(Duration.zero);
      expect(factory.created[0].isDisposed, isFalse, reason: 'playing');
      expect(factory.created[1].isDisposed, isTrue);
      expect(pool.aliveCount, 3, reason: '2 idle + the playing one');
      // It stops playing: the pool shrinks back to 2.
      pool.setPlaying('viewer', playing: false);
      await Future<void>.delayed(Duration.zero);
      expect(factory.created[0].isDisposed, isTrue);
      expect(pool.aliveCount, 2);
    });

    test('the same file gets the same player', () async {
      final pool = VideoControllerPool(factory: FakeVideoFactory().call);
      final a = await pool.obtain(_video('a'));
      expect(await pool.obtain(_video('a')), same(a));
    });

    test('a failed init errors, disposes, and is not kept', () async {
      final factory = FakeVideoFactory()..failing.add('bad');
      final pool = VideoControllerPool(factory: factory.call);
      await expectLater(pool.obtain(_video('bad')), throwsStateError);
      expect(pool.aliveCount, 0);
      expect(factory.created.single.calls, contains('dispose'));
    });
  });

  Future<(TestApp, FakeVideoFactory)> pumpVideos(
    WidgetTester tester, {
    Set<String> failing = const {},
    Duration duration = const Duration(seconds: 10),
  }) async {
    final files = FakeFileSource();
    for (var i = 0; i < 3; i++) {
      files.addFile(
        '/s/DCIM/v$i.mp4',
        modifiedAt: DateTime.utc(2025, 1, 1, 0, i),
        mimeType: 'video/mp4',
      );
    }
    final videos = FakeVideoFactory(duration: duration)
      ..failing.addAll(failing);
    final app = await pumpApp(tester, files: files, videos: videos);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    return (app, videos);
  }

  testWidgets('the current video plays with sound; the next is only prepared', (
    tester,
  ) async {
    final (_, videos) = await pumpVideos(tester);
    final current = videos.created.firstWhere((h) => h.file.name == 'v2.mp4');
    final next = videos.created.firstWhere((h) => h.file.name == 'v1.mp4');
    expect(current.calls, containsAllInOrder(['volume 1.0', 'play']));
    expect(next.calls, isNot(contains('play')));
  });

  testWidgets('tap pauses / plays; the speaker icon mutes', (tester) async {
    final (app, videos) = await pumpVideos(tester);
    final current = videos.created.firstWhere((h) => h.file.name == 'v2.mp4');
    await tester.tap(find.byType(SwipeCard));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byType(FileViewer), findsNothing);
    expect(current.calls.last, 'pause');
    expect(find.byKey(const ValueKey('video-paused')), findsOneWidget);
    await tester.tap(find.byType(SwipeCard));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(current.calls.last, 'play');
    expect(find.byKey(const ValueKey('video-paused')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('video-mute')).last);
    // The card's double tap (fullscreen) holds the arena ~300 ms.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(app.container.read(videoMutedProvider), isTrue);
    expect(current.calls, contains('volume 0.0'));
  });

  testWidgets('the expand button opens the viewer at once (H3)', (
    tester,
  ) async {
    await pumpVideos(tester);
    await tester.tap(find.byTooltip('Open fullscreen'));
    // Outside the card's gestures: no double-tap wait (was ~300 ms).
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(FileViewer), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('a drag elsewhere on a video card still swipes', (tester) async {
    final (app, _) = await pumpVideos(tester);
    await tester.drag(find.byType(SwipeCard), const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(
      app.container.read(swipeDeckControllerProvider).value?.current?.name,
      'v1.mp4',
    );
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets("a video that can't play says so and can still be swiped", (
    tester,
  ) async {
    final (app, _) = await pumpVideos(tester, failing: {'path:/s/DCIM/v2.mp4'});
    expect(find.text("Can't play this video"), findsOneWidget);
    await tester.drag(find.byType(SwipeCard), const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(find.text("Can't play this video"), findsNothing);
    expect(app.files.files, hasLength(3));
  });

  test('seekStepTarget clamps within [0, total]', () {
    const total = Duration(seconds: 45);
    expect(
      seekStepTarget(const Duration(seconds: 4), -kVideoSeekStep, total),
      Duration.zero,
    );
    expect(
      seekStepTarget(const Duration(seconds: 20), -kVideoSeekStep, total),
      const Duration(seconds: 10),
    );
    expect(
      seekStepTarget(const Duration(seconds: 20), kVideoSeekStep, total),
      const Duration(seconds: 30),
    );
    expect(
      seekStepTarget(const Duration(seconds: 40), kVideoSeekStep, total),
      total,
    );
  });

  testWidgets('fullscreen viewer: ±10s skip, slider scrub and play/pause work '
      'without swiping the video', (tester) async {
    final (app, videos) = await pumpVideos(
      tester,
      duration: const Duration(seconds: 60),
    );
    final current = videos.created.firstWhere((h) => h.file.name == 'v2.mp4');
    await tester.tap(find.byTooltip('Open fullscreen'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('phone-video-bar')), findsOneWidget);

    // Rapid +10s taps accumulate (+10s then +20s), then -10s steps back to 10s.
    await tester.tap(find.byKey(const ValueKey('video-seek-forward')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('video-seek-forward')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('video-seek-back')));
    await tester.pump();
    expect(
      current.calls.where((c) => c.startsWith('seek ')),
      ['seek 10000', 'seek 20000', 'seek 10000'],
    );

    // Dragging the slider seeks without swiping the underlying deck card.
    final slider = find.byKey(const ValueKey('video-slider'));
    await tester.drag(slider, const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(
      app.container.read(swipeDeckControllerProvider).value?.current?.name,
      'v2.mp4',
      reason: 'scrubbing never swipes the card',
    );
    expect(
      current.calls.where((c) => c.startsWith('seek ')).length,
      greaterThan(3),
    );

    // Play/pause button toggles paused state.
    await tester.tap(find.byKey(const ValueKey('video-play-pause')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('video-paused')), findsOneWidget);
  });

  testWidgets('swipe card scrub bar: tap seeks without swiping the card', (
    tester,
  ) async {
    final (app, videos) = await pumpVideos(
      tester,
      duration: const Duration(seconds: 60),
    );
    final current = videos.created.firstWhere((h) => h.file.name == 'v2.mp4');
    final bar = find.byKey(const ValueKey('video-scrub-bar')).last;
    final rect = tester.getRect(bar);
    await tester.tapAt(Offset(rect.left + rect.width * 0.5, rect.center.dy));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
      current.calls.where((c) => c.startsWith('seek ')),
      isNotEmpty,
    );
    expect(
      app.container.read(swipeDeckControllerProvider).value?.current?.name,
      'v2.mp4',
    );
  });

  testWidgets('Browse paged video preview: controls sit clear of the action '
      'bar and Play / +10s work', (tester) async {
    final files = FakeFileSource()
      ..addFile(
        '/s/DCIM/Camera/clip.mp4',
        modifiedAt: DateTime.utc(2025, 1, 1, 0, 1),
        mimeType: 'video/mp4',
      );
    final videos = FakeVideoFactory(duration: const Duration(seconds: 60));
    await pumpApp(tester, files: files, videos: videos);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Browse'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FileGridTile).first);
    await tester.pumpAndSettle();
    expect(find.byType(PagedFileViewer), findsOneWidget);

    // Control bar sits strictly above ViewerActionBar.
    final barRect = tester.getRect(find.byKey(const ValueKey('phone-video-bar')));
    final actionBarRect = tester.getRect(
      find.byKey(const ValueKey('viewer-action-bar')),
    );
    expect(barRect.bottom, lessThanOrEqualTo(actionBarRect.top));

    // Pressing Play in the bar activates playback and hides the center ▶.
    await tester.tap(find.byKey(const ValueKey('video-play-pause')));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_circle_fill), findsNothing);

    await tester.tap(find.byKey(const ValueKey('video-seek-forward')));
    await tester.pump();
    expect(videos.created.single.calls, contains('seek 10000'));
  });
}
