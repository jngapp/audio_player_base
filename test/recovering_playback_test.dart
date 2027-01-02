import 'dart:async';

import 'package:audio_player_base/audio_player_base.dart';
import 'package:audio_player_base/src/player/recovering_playback.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rxdart/rxdart.dart';

class FakePlayer implements AudioPlayer {
  final states = BehaviorSubject<bool>.seeded(false, sync: true);
  final events = BehaviorSubject<PlaybackEvent>.seeded(
    PlaybackEvent(),
    sync: true,
  );
  final errors = StreamController<PlayerException>.broadcast(sync: true);
  Completer<Duration?>? loading;
  Completer<void>? disposing;
  List<AudioSource> sources = [];
  List<int>? restoredOrder;
  int plays = 0;
  bool disposed = false;
  @override
  int? currentIndex = 0;
  @override
  Duration position = Duration.zero;
  @override
  double speed = 1;
  @override
  double volume = 1;
  @override
  LoopMode loopMode = LoopMode.off;
  @override
  bool shuffleModeEnabled = false;
  @override
  List<int> shuffleIndices = [];
  @override
  ProcessingState processingState = ProcessingState.idle;
  @override
  Duration? duration = const Duration(minutes: 10);
  @override
  bool get playing => states.value;
  @override
  Stream<bool> get playingStream => states.stream;
  @override
  Stream<PlaybackEvent> get playbackEventStream => events.stream;
  @override
  Stream<PlayerException> get errorStream => errors.stream;

  @override
  Future<void> setSpeed(double value) async => speed = value;
  @override
  Future<void> setVolume(double value) async => volume = value;
  @override
  Future<void> setLoopMode(LoopMode value) async => loopMode = value;
  @override
  Future<void> setShuffleModeEnabled(bool value) async =>
      shuffleModeEnabled = value;

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    sources = audioSources;
    currentIndex = initialIndex ?? 0;
    position = initialPosition ?? Duration.zero;
    if (shuffleOrder != null) {
      shuffleOrder.clear();
      shuffleOrder.insert(0, sources.length);
      shuffleOrder.shuffle(initialIndex: currentIndex);
      restoredOrder = List.of(shuffleOrder.indices);
    }
    processingState = ProcessingState.loading;
    if (loading != null) await loading!.future;
    processingState = ProcessingState.ready;
    return duration;
  }

  @override
  Future<void> play() async {
    plays++;
    states.add(true);
  }

  @override
  Future<void> pause() async => states.add(false);

  @override
  Future<void> seek(Duration? value, {int? index}) async {
    position = value ?? Duration.zero;
    currentIndex = index ?? currentIndex;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    if (disposing != null) await disposing!.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeTrack extends ApbYtPlayableAudio {
  int created = 0;
  FakeTrack(String id) : super(id: id, name: id, ytId: id);

  @override
  AudioSource get audioSource {
    created++;
    return AudioSource.uri(Uri.parse('http://127.0.0.1/audio/$id'));
  }
}

Future<void> flush() async {
  for (var i = 0; i < 15; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late List<FakePlayer> players;
  late List<ApbRecoveryStatus> statuses;
  late List<String?> prepared;
  late ApbRecoveringPlayback playback;
  late ApbAudioPlayerHandler handler;
  late FakeTrack first;
  late FakeTrack second;
  FakePlayer Function()? factory;
  Future<void> Function()? prepare;

  setUp(() {
    now = DateTime(2027);
    players = [];
    statuses = [];
    prepared = [];
    factory = null;
    prepare = null;
    first = FakeTrack('first');
    second = FakeTrack('second');
    handler = ApbAudioPlayerHandler.withPlayerFactory(() {
      final player = factory?.call() ?? FakePlayer();
      players.add(player);
      return player;
    });
    playback = ApbRecoveringPlayback(
      handler: handler,
      config: ApbPlaybackRecoveryConfig(
        prepare: (audio) async {
          prepared.add(audio.sourceId);
          await prepare?.call();
        },
      ),
      onChanged: (_, status) => statuses.add(status),
      now: () => now,
      automaticChecks: false,
    );
  });

  tearDown(() async => playback.close());

  Future<void> start() => playback.start(tracks: [first, second], index: 0);
  void elapse(int seconds) {
    now = now.add(Duration(seconds: seconds));
    playback.check();
  }

  test(
    'healthy ready playback is not restarted without native position events',
    () async {
      await start();
      elapse(60);
      await flush();
      expect(players, hasLength(1));
      expect(playback.watchdog.requested, true);
    },
  );

  test(
    'initial load stall rebuilds fresh sources and rejects late completion',
    () async {
      final pending = Completer<Duration?>();
      factory = () => FakePlayer()..loading = players.isEmpty ? pending : null;
      final initial = start();
      await flush();
      elapse(5);
      await flush();
      expect(players, hasLength(2));
      expect(prepared, ['first']);
      expect(first.created, 2);
      expect(second.created, 2);
      final plays = players.last.plays;
      pending.complete(null);
      await initial;
      expect(players.last.plays, plays);
      expect(handler.audioPlayer, same(players.last));
    },
  );

  test(
    'buffering recovery restores selected item, position, volume and modes',
    () async {
      await start();
      players.first
        ..currentIndex = 1
        ..position = const Duration(seconds: 42)
        ..speed = 1.5
        ..volume = 0.5
        ..loopMode = LoopMode.all
        ..shuffleModeEnabled = true
        ..shuffleIndices = [1, 0]
        ..processingState = ProcessingState.buffering;
      playback.check();
      elapse(5);
      await flush();
      final replacement = players.last;
      expect(prepared, ['second']);
      expect(replacement.currentIndex, 1);
      expect(replacement.position, const Duration(seconds: 42));
      expect(replacement.speed, 1.5);
      expect(replacement.volume, 0.5);
      expect(replacement.loopMode, LoopMode.all);
      expect(replacement.shuffleModeEnabled, true);
      expect(replacement.restoredOrder, [1, 0]);
    },
  );

  test('idle pause never autoplays and refreshes on next resume', () async {
    await start();
    players.first.position = const Duration(seconds: 21);
    await playback.pause();
    elapse(5);
    await flush();
    expect(players, hasLength(1));
    expect(players.first.playing, false);
    await playback.resume();
    expect(players, hasLength(2));
    expect(players.last.position, const Duration(seconds: 21));
    expect(prepared, ['first']);
  });

  test('short pause resumes existing player', () async {
    await start();
    await playback.pause();
    elapse(4);
    await playback.resume();
    expect(players, hasLength(1));
    expect(prepared, isEmpty);
  });

  test('native pause and resume use the same idle refresh', () async {
    await start();
    players.first.states.add(false);
    await flush();
    elapse(5);
    expect(playback.watchdog.requested, false);
    players.first.states.add(true);
    await flush();
    expect(players, hasLength(2));
    expect(prepared, ['first']);
  });

  test('pause during preparation prevents recovery autoplay', () async {
    await start();
    final pending = Completer<void>();
    prepare = () => pending.future;
    players.first.processingState = ProcessingState.buffering;
    playback.check();
    elapse(5);
    await flush();
    await playback.pause();
    pending.complete();
    await flush();
    expect(players.last.plays, 0);
    expect(playback.watchdog.requested, false);
  });

  test('new selection wins over a pending recovery', () async {
    await start();
    final pending = Completer<void>();
    prepare = () => pending.future;
    players.first.processingState = ProcessingState.buffering;
    playback.check();
    elapse(5);
    await flush();
    prepare = null;
    await playback.start(tracks: [second], index: 0);
    final selected = players.last;
    pending.complete();
    await flush();
    expect(handler.audioPlayer, same(selected));
    expect(selected.currentIndex, 0);
    expect(playback.currentAudio, same(second));
    expect(selected.disposed, false);
  });

  test(
    'three failed recoveries stop retrying but manual Play still works',
    () async {
      await start();
      prepare = () async => throw StateError('offline');
      players.first.processingState = ProcessingState.buffering;
      playback.check();
      for (final delay in [5, 10, 20]) {
        elapse(delay);
        await flush();
      }
      elapse(40);
      await flush();
      expect(statuses.last, ApbRecoveryStatus.failed);
      expect(prepared, hasLength(3));
      elapse(60);
      expect(prepared, hasLength(3));
      prepare = null;
      await playback.resume();
      expect(statuses.last, ApbRecoveryStatus.ready);
      expect(players.last.playing, true);
    },
  );

  test('playback errors recover the same track instead of skipping', () async {
    await start();
    players.first.errors.add(PlayerException(1, 'network unavailable', 0));
    playback.check();
    elapse(5);
    await flush();
    expect(prepared, ['first']);
    expect(players.last.currentIndex, 0);
    expect(players, hasLength(2));
  });

  test(
    'live or unknown-duration playback restarts at a safe position',
    () async {
      await start();
      players.first
        ..duration = null
        ..position = const Duration(hours: 2)
        ..processingState = ProcessingState.buffering;
      playback.check();
      elapse(5);
      await flush();
      expect(players.last.position, Duration.zero);
    },
  );

  testWidgets(
    'hung disposal is bounded and late cleanup cannot replace the active player',
    (tester) async {
      await start();
      final pending = Completer<void>();
      players.first
        ..disposing = pending
        ..processingState = ProcessingState.buffering;
      playback.check();
      elapse(5);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(playback.watchdog.recovering, false);
      expect(handler.audioPlayer, isNull);
      elapse(10);
      await tester.pump();
      final replacement = handler.audioPlayer;
      expect(replacement, isNotNull);
      pending.complete();
      await tester.pump();
      expect(handler.audioPlayer, same(replacement));
      expect(players.last.disposed, false);
    },
  );

  testWidgets('hung preparation times out without blocking the next Play', (
    tester,
  ) async {
    await start();
    final pending = Completer<void>();
    prepare = () => pending.future;
    players.first.processingState = ProcessingState.buffering;
    playback.check();
    elapse(5);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(players.last.plays, 0);
    expect(playback.watchdog.recovering, false);
    prepare = null;
    final resuming = playback.resume();
    await tester.pump();
    await resuming;
    final replacement = players.last;
    pending.complete();
    await tester.pump();
    expect(handler.audioPlayer, same(replacement));
    expect(replacement.playing, true);
  });

  test(
    'seek during recovery cancels the old load and retains the new target',
    () async {
      await start();
      final pending = Completer<void>();
      prepare = () => pending.future;
      players.first.processingState = ProcessingState.buffering;
      playback.check();
      elapse(5);
      await flush();
      prepare = null;
      await playback.seek(const Duration(seconds: 70), index: 1);
      pending.complete();
      await flush();
      expect(players.last.position, const Duration(seconds: 70));
      expect(players.last.currentIndex, 1);
    },
  );

  test(
    'replay after completion re-arms monitoring without resuming a user pause',
    () async {
      await start();
      players.first.processingState = ProcessingState.completed;
      playback.check();
      await playback.seek(Duration.zero, index: 0);
      players.first.processingState = ProcessingState.ready;
      playback.check();
      expect(playback.watchdog.requested, true);
      await playback.pause();
      await playback.seek(const Duration(seconds: 10));
      expect(playback.watchdog.requested, false);
      expect(players.first.playing, false);
    },
  );

  test('completed queues never recover', () async {
    await start();
    players.first.processingState = ProcessingState.completed;
    elapse(30);
    await flush();
    expect(players, hasLength(1));
    expect(playback.watchdog.requested, false);
  });

  test(
    'stop cancels pending load and can be resumed without restarting app',
    () async {
      final pending = Completer<Duration?>();
      factory = () => FakePlayer()..loading = pending;
      final initial = start();
      await flush();
      await playback.stop();
      pending.complete(null);
      await initial;
      expect(handler.audioPlayer, isNull);
      expect(statuses.last, ApbRecoveryStatus.stopped);
      factory = null;
      await playback.resume();
      expect(statuses.last, ApbRecoveryStatus.ready);
    },
  );
}
