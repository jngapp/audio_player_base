import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:just_audio/just_audio.dart';

import '../model/audio_model.dart';
import 'audio_player_handler.dart';
import 'playback_recovery.dart';

class ApbPlaybackRecoveryConfig {
  final Duration timeout;
  final int maxAttempts;
  final Future<void> Function(ApbPlayableAudio audio)? prepare;

  const ApbPlaybackRecoveryConfig({
    this.timeout = const Duration(seconds: 5),
    this.maxAttempts = 3,
    this.prepare,
  });
}

enum ApbRecoveryStatus { loading, ready, failed, stopped }

class ApbRecoveringPlayback with WidgetsBindingObserver {
  final ApbAudioPlayerHandler handler;
  final ApbPlaybackRecoveryConfig config;
  final void Function(int generation, ApbRecoveryStatus status) onChanged;
  late final ApbPlaybackWatchdog watchdog;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _timer;
  List<ApbPlayableAudio> _tracks = [];
  int _index = 0;
  Duration _position = Duration.zero;
  double _speed = 1;
  double _volume = 1;
  LoopMode _loop = LoopMode.off;
  bool _shuffle = false;
  List<int>? _shuffleIndices;
  bool _loaded = false;
  bool _failed = false;
  bool _monitorPlaying = false;
  bool _closed = false;
  int generation = 0;

  ApbRecoveringPlayback({
    required this.handler,
    required this.config,
    required this.onChanged,
    DateTime Function()? now,
    bool automaticChecks = true,
  }) {
    if (config.timeout <= Duration.zero || config.maxAttempts <= 0) {
      throw ArgumentError(
        'Playback recovery requires positive timeout and attempts',
      );
    }
    watchdog = ApbPlaybackWatchdog(
      now: now,
      timeout: config.timeout,
      maxAttempts: config.maxAttempts,
    );
    if (automaticChecks) {
      WidgetsBinding.instance.addObserver(this);
      _timer = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => check(),
      );
    }
  }

  bool _current(int token) => !_closed && token == generation;
  bool get _youtube => currentAudio?.fileType == ApbPlayableFileType.yt;
  ApbPlayableAudio? get currentAudio =>
      _index >= 0 && _index < _tracks.length ? _tracks[_index] : null;

  int supersede() {
    generation++;
    watchdog.pause();
    _monitorPlaying = false;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    return generation;
  }

  Future<void> start({
    required List<ApbPlayableAudio> tracks,
    required int index,
    Duration position = Duration.zero,
    double speed = 1,
    LoopMode loop = LoopMode.off,
    bool shuffle = false,
  }) async {
    final refresh = watchdog.needsRefresh || _failed;
    final token = supersede();
    _tracks = List.of(tracks);
    _index = index;
    _position = position;
    _speed = speed;
    _loop = loop;
    _shuffle = shuffle;
    _shuffleIndices = null;
    _volume = 1;
    watchdog.play();
    await _load(token, prepare: refresh);
  }

  void _capture() {
    final player = handler.audioPlayer;
    if (player == null || !_loaded || handler.playlist.isEmpty) return;
    _tracks = List.of(handler.playlist);
    _index = (player.currentIndex ?? _index).clamp(0, _tracks.length - 1);
    _position = player.duration == null ? Duration.zero : player.position;
    _speed = player.speed;
    _volume = player.volume;
    _loop = player.loopMode;
    _shuffle = player.shuffleModeEnabled;
    _shuffleIndices = List.of(player.shuffleIndices);
  }

  Future<void> _load(int token, {required bool prepare}) async {
    _loaded = false;
    _failed = false;
    _monitorPlaying = false;
    onChanged(token, ApbRecoveryStatus.loading);
    try {
      final player = await handler.replaceForRecovery(
        _tracks,
        () => _current(token),
      );
      if (player == null || !_current(token)) return;
      onChanged(token, ApbRecoveryStatus.loading);
      if (prepare && _youtube && config.prepare != null) {
        await config.prepare!(_tracks[_index]).timeout(config.timeout);
        if (!_current(token)) return;
      }
      await player.setSpeed(_speed).timeout(config.timeout);
      if (!_current(token)) return;
      await player.setVolume(_volume).timeout(config.timeout);
      if (!_current(token)) return;
      await player.setLoopMode(_loop).timeout(config.timeout);
      if (!_current(token)) return;
      await player.setShuffleModeEnabled(_shuffle).timeout(config.timeout);
      if (!_current(token)) return;
      _listen(player, token);
      final order =
          _shuffleIndices?.length == _tracks.length
              ? _RestoredShuffleOrder(_shuffleIndices!)
              : null;
      final loading = player.setAudioSources(
        _tracks.map((audio) => audio.audioSource).toList(),
        initialIndex: _index,
        initialPosition: _position,
        shuffleOrder: order,
      );
      _monitorPlaying = true;
      _play(player, token);
      await loading.timeout(const Duration(seconds: 15));
      if (!_current(token) || _failed) return;
      _loaded = true;
      order?.restoring = false;
      watchdog.setWaiting(player.processingState != ProcessingState.ready);
      onChanged(token, ApbRecoveryStatus.ready);
    } catch (_) {
      if (!_current(token)) return;
      _recordFailure(token);
      if (_youtube) onChanged(token, ApbRecoveryStatus.loading);
    }
  }

  void _recordFailure(int token) {
    if (!_current(token)) return;
    _failed = true;
    watchdog.setWaiting(true);
    if (!_youtube) unawaited(_exhaust());
  }

  void _play(AudioPlayer player, int token) {
    unawaited(
      player.play().catchError((Object _) {
        if (_current(token)) {
          _recordFailure(token);
        }
      }),
    );
  }

  void _listen(AudioPlayer player, int token) {
    _subscriptions.add(
      player.errorStream.listen((_) {
        if (!_current(token)) return;
        _capture();
        _recordFailure(token);
      }),
    );
    _subscriptions.add(
      player.playbackEventStream.listen(
        (event) {
          if (!_current(token)) return;
          final index = event.currentIndex;
          if (index != null && index != _index) {
            if (_loaded && handler.playlist.isNotEmpty) {
              _tracks = List.of(handler.playlist);
            }
            _index = index;
            _position = event.updatePosition;
            watchdog.transition(position: _position);
          }
          if (!_failed && event.processingState == ProcessingState.ready) {
            watchdog.progress(event.updatePosition);
          }
          if (event.processingState == ProcessingState.completed) {
            watchdog.pause();
          }
        },
        onError: (Object _) {
          if (_current(token)) {
            _recordFailure(token);
          }
        },
      ),
    );
    _subscriptions.add(
      player.playingStream.distinct().skip(1).listen((playing) {
        if (!_current(token) ||
            !_monitorPlaying ||
            playing != player.playing ||
            player.processingState == ProcessingState.completed) {
          return;
        }
        if (!playing && watchdog.requested && !_failed) {
          scheduleMicrotask(() {
            if (_current(token) && !player.playing && !_failed) {
              unawaited(pause());
            }
          });
        } else if (playing && !watchdog.requested) {
          unawaited(resume());
        }
      }),
    );
  }

  void check() {
    if (_closed || !watchdog.requested || !_youtube) return;
    final player = handler.audioPlayer;
    if (_loaded && !_failed && player != null) {
      if (player.processingState == ProcessingState.completed) {
        watchdog.pause();
        return;
      }
      watchdog.setWaiting(player.processingState != ProcessingState.ready);
      watchdog.healthy();
    }
    if (watchdog.exhausted) {
      unawaited(_exhaust());
    } else if (watchdog.claimRecovery()) {
      unawaited(_recover());
    }
  }

  Future<void> _recover() async {
    _capture();
    final token = ++generation;
    _monitorPlaying = false;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    await _load(token, prepare: true);
    if (_current(token)) watchdog.recoveryFinished();
  }

  Future<void> _exhaust() async {
    final token = supersede();
    _failed = true;
    onChanged(token, ApbRecoveryStatus.failed);
    try {
      await handler.releaseForRecovery();
    } catch (_) {}
  }

  Future<void> pause() async {
    _capture();
    final pending = !_loaded || watchdog.recovering;
    watchdog.pause();
    if (pending) {
      supersede();
      _failed = true;
    }
    final player = handler.audioPlayer;
    if (player != null) {
      try {
        await player.pause().timeout(config.timeout);
      } catch (_) {}
    }
  }

  Future<void> resume() async {
    if (_tracks.isEmpty || _closed) return;
    final refresh = watchdog.needsRefresh || _failed || !_loaded;
    watchdog.play();
    if (refresh) {
      _capture();
      final token = supersede();
      watchdog.play();
      await _load(token, prepare: true);
    } else {
      final player = handler.audioPlayer;
      if (player != null) _play(player, generation);
    }
  }

  Future<void> seek(Duration position, {int? index}) async {
    _capture();
    if (!watchdog.requested && handler.audioPlayer?.playing == true) {
      watchdog.play();
    }
    if (index != null) _index = index;
    _position = position;
    watchdog.transition(position: position);
    if (!_loaded || watchdog.recovering) {
      final requested = watchdog.requested;
      supersede();
      _failed = true;
      if (requested) await resume();
      return;
    }
    await handler.audioPlayer
        ?.seek(position, index: index)
        .timeout(config.timeout);
  }

  Future<void> stop() async {
    _capture();
    final token = supersede();
    _loaded = false;
    onChanged(token, ApbRecoveryStatus.stopped);
    try {
      await handler.releaseForRecovery();
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) check();
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    await stop();
  }
}

class _RestoredShuffleOrder extends DefaultShuffleOrder {
  final List<int> _saved;
  bool _restored = false;
  bool restoring = true;

  @override
  void shuffle({int? initialIndex}) {
    if (!restoring) super.shuffle(initialIndex: initialIndex);
  }

  _RestoredShuffleOrder(List<int> saved) : _saved = List.of(saved);

  @override
  void insert(int index, int count) {
    if (!_restored && index == 0 && count == _saved.length) {
      indices.addAll(_saved);
      _restored = true;
    } else {
      super.insert(index, count);
    }
  }
}
