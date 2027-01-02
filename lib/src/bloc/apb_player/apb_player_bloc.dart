import 'dart:async';
import 'dart:math';
import 'package:audio_player_base/src/model/audio_model.dart';
import 'package:audio_player_base/src/player/audio_player_handler.dart';
import 'package:audio_player_base/src/player/recovering_playback.dart';
import 'package:audio_player_base/src/repository/src/audio_provider.dart';
import 'package:audio_player_base/src/repository/src/playlist_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:equatable/equatable.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:just_audio/just_audio.dart';

export 'package:just_audio/just_audio.dart' show LoopMode;
part 'apb_player_event.dart';
part 'apb_player_state.dart';

class ApbPlayerBloc extends HydratedBloc<ApbPlayerEvent, ApbPlayerState> {
  final ApbPlaylistProvider playlistProvider;
  final ApbAudioProvider audioProvider;
  final ApbAudioPlayerHandler _audioPlayerService = ApbAudioPlayerHandler();

  ApbRecoveringPlayback? _recovery;
  int _selection = 0;

  ApbPlayerBloc({required this.playlistProvider, required this.audioProvider,
    ApbPlaybackRecoveryConfig? playbackRecovery})
    : super(const ApbPlayerState(status: ApbPlayerStateStatus.idle)) {
    if (playbackRecovery != null) {
      _recovery = ApbRecoveringPlayback(
        handler: _audioPlayerService,
        config: playbackRecovery,
        onChanged: (generation, status) {
          if (!isClosed) add(_ApbRecoveryUpdate(generation, status));
        },
      );
    }
    on<_ApbRecoveryUpdate>((event, emit) {
      if (event.generation != _recovery?.generation) return;
      final status = switch (event.status) {
        ApbRecoveryStatus.loading => ApbPlayerStateStatus.loading,
        ApbRecoveryStatus.ready => ApbPlayerStateStatus.playing,
        ApbRecoveryStatus.failed => ApbPlayerStateStatus.error,
        ApbRecoveryStatus.stopped => ApbPlayerStateStatus.stopped,
      };
      emit(state.copyWith(status: status, playerStream: _audioPlayerService.psStream,
          clearPlayerStream: _audioPlayerService.psStream == null));
    });
    on<ApbPlayPlaylistEvent>(_onPlayPlaylist);
    on<ApbPlayAudioEvent>(_onPlayAudio);
    on<ApbPauseEvent>(_onPause);
    on<ApbResumeEvent>(_onResume);
    on<ApbStopPlayerEvent>(_onStop);
    on<ApbSeekEvent>(_onSeek);
    on<ApbSkipEvent>(_onSkip);
    on<ApbNextEvent>(_onNext);
    on<ApbPrevEvent>(_onPrev);
    on<ApbToggleSpeedEvent>(_onToggleSpeed);
    on<ApbToggleLoopEvent>(_onToggleLoop);
    on<ApbSetLoopModeEvent>(_onSetLoopMode);
    on<ApbReplayEvent>(_onReplay);
    on<ApbToggleShuffleEvent>(_onToggleShuffle);
    on<ApbInitStartUpEvent>(_onInitStartUp);
    on<ApbAddAudioEvent>(_onAddAudio);
    on<ApbPlayCustomSourceEvent>(_onPlayCustomSource);
    on<ApbSetShuffleModeEvent>(_onSetShuffleMode);

    add(ApbInitStartUpEvent());
  }

  Future<void> _onPlayCustomSource(
      ApbPlayCustomSourceEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    await _handlePlay(emit, audio: event.audio, playlist: event.playlist, loopMode: LoopMode.one, shouldHide: true);
  }

  Future<void> _onAddAudio(
    ApbAddAudioEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    await _audioPlayerService.insertAudio(event.audio);
    emit(
      state.copyWith(
        playlist: state.playlist?.copyWith(
          audios: _audioPlayerService.playlist,
        ),
      ),
    );
  }

  Future<void> _onInitStartUp(
    ApbInitStartUpEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    final lastPlayedAudio = await audioProvider.getLastPlayed();
    if (lastPlayedAudio != null && (_recovery == null || state.status == ApbPlayerStateStatus.idle)) {
      emit(
        state.copyWith(
          status: ApbPlayerStateStatus.startUp,
          initialAudio: lastPlayedAudio,
        ),
      );
    }
  }

  Future<void> _onToggleShuffle(
    ApbToggleShuffleEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    final currentShuffleMode =
        _audioPlayerService.audioPlayer!.shuffleModeEnabled;
    await _audioPlayerService.audioPlayer!.setShuffleModeEnabled(
      !currentShuffleMode,
    );
    emit(state.copyWith(shuffleModeEnabled: !currentShuffleMode));
  }

  Future<void> _onPlayPlaylist(
    ApbPlayPlaylistEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    await _handlePlay(emit, playlist: event.playlist, shouldShuffle: event.shuffle);
  }

  Future<void> _onPlayAudio(
    ApbPlayAudioEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    await _handlePlay(emit, audio: event.audio);
  }

  Future<void> _handlePlay(
    Emitter<ApbPlayerState> emit, {
    ApbPlayableAudio? audio,
    ApbPlayablePlaylist? playlist,
    bool shouldShuffle = false,
    LoopMode? loopMode,
    bool shouldHide = false,
  }) async {
    if (_recovery != null) {
      await _handleRecoverablePlay(emit, audio: audio, playlist: playlist,
          shouldShuffle: shouldShuffle, loopMode: loopMode, shouldHide: shouldHide);
      return;
    }
    try {
      emit(state.copyWith(shouldHide: shouldHide));
      await _audioPlayerService.init();
      if(shouldShuffle) {
        await _audioPlayerService.audioPlayer!.setShuffleModeEnabled(true);
      }
      else {
        _audioPlayerService.audioPlayer!.setShuffleModeEnabled(
          state.shuffleModeEnabled,
        );
      }
      if(loopMode != null) {
        await _audioPlayerService.audioPlayer!.setLoopMode(loopMode);
      }
      else {
        _audioPlayerService.audioPlayer!.setLoopMode(state.loopMode);
        _audioPlayerService.audioPlayer!.setSpeed(state.speed);
      }


      final playerStream = _audioPlayerService.psStream!;
      emit(state.copyWith(playerStream: playerStream));
      ApbPlayableAudio? selectedAudio;
      ApbPlayablePlaylist? selectedPlaylist;
      List<ApbPlayableAudio> tracks = [];
      int? trackIndex;
      if(audio != null && playlist != null) {
        selectedPlaylist = playlist;
        tracks = selectedPlaylist.audios ?? [];
        selectedAudio = audio;
      }
      else if (audio != null) {
        selectedAudio = await audioProvider.get(audio.id!);
        selectedPlaylist = await playlistProvider.get(
          selectedAudio.playlistId!,
        );
        tracks = selectedPlaylist.audios ?? [];
      } else if (playlist != null) {
        selectedPlaylist = playlist;
        tracks = selectedPlaylist.audios ?? [];
        trackIndex = tracks.length >= 2 ? Random().nextInt(tracks.length - 1) : 0;
        selectedAudio = playlist.audios![trackIndex];
      }
      emit(
        state.copyWith(
          playerStream: playerStream,
          initialAudio: selectedAudio,
          playlist: selectedPlaylist,
          status: ApbPlayerStateStatus.loading,
        ),
      );
      trackIndex ??= tracks.indexWhere(
              (element) => element.id == selectedAudio!.id,
        );
      await _audioPlayerService.initPlaylist(audios: tracks);
      Duration initialPos = selectedAudio!.position ?? Duration.zero;
      if (initialPos.inSeconds + 10 >=
          (selectedAudio.duration?.inSeconds ?? 0)) {
        initialPos = Duration.zero;
      }
      await _audioPlayerService.audioPlayer!.setAudioSources(
        _audioPlayerService.audioSources,
        initialIndex: trackIndex,
        initialPosition: initialPos,
      );
      _audioPlayerService.audioPlayer!.play();
      emit(
        state.copyWith(
          initialAudio: selectedAudio,
          playerStream: playerStream,
          playlist: selectedPlaylist,
          status: ApbPlayerStateStatus.playing,
        ),
      );
      _audioPlayerService.audioPlayer!.errorStream.listen((
        PlayerException e,
      ) {
        if (_audioPlayerService.audioPlayer!.hasNext) {
          add(ApbNextEvent());
        } else {
          add(ApbPauseEvent());
        }
      });
    } on PlayerException catch (e) {
      if (kDebugMode) {
        print('playerException');
        print(e.toString());
      }
    } on PlayerInterruptedException catch (e) {
      if (kDebugMode) {
        print('interuption');
        print(e.toString());
      }
    } catch (e) {
      if (kDebugMode) {
        rethrow;
      } else {
        add(ApbStopPlayerEvent());
      }
    }
  }

  Future<void> _handleRecoverablePlay(
    Emitter<ApbPlayerState> emit, {
    ApbPlayableAudio? audio,
    ApbPlayablePlaylist? playlist,
    bool shouldShuffle = false,
    LoopMode? loopMode,
    bool shouldHide = false,
  }) async {
    final selection = ++_selection;
    _recovery!.supersede();
    emit(state.copyWith(status: ApbPlayerStateStatus.loading, shouldHide: shouldHide,
        clearPlayerStream: true));
    try {
      if (playlist == null && audio != null) {
        audio = await audioProvider.get(audio.id!).timeout(const Duration(seconds: 5));
        if (selection != _selection || emit.isDone) return;
        playlist = await playlistProvider.get(audio.playlistId!).timeout(const Duration(seconds: 5));
      }
      if (selection != _selection || emit.isDone) return;
      final tracks = List<ApbPlayableAudio>.of(playlist?.audios ?? []);
      if (tracks.isEmpty) throw StateError('Playback queue is empty');
      final index = audio == null ? (shouldShuffle ? Random().nextInt(tracks.length) : 0)
          : tracks.indexWhere((track) => track.id == audio!.id);
      if (index < 0) throw StateError('Selected track is not in the queue');
      audio = tracks[index];
      var position = audio.position ?? Duration.zero;
      if (audio.duration != null && position + const Duration(seconds: 10) >= audio.duration!) {
        position = Duration.zero;
      }
      emit(state.copyWith(initialAudio: audio, playlist: playlist));
      await _recovery!.start(tracks: tracks, index: index, position: position,
          speed: state.speed, loop: loopMode ?? state.loopMode,
          shuffle: shouldShuffle || state.shuffleModeEnabled);
    } catch (_) {
      if (selection == _selection && !emit.isDone) {
        emit(state.copyWith(status: ApbPlayerStateStatus.error));
      }
    }
  }

  @override
  Future<void> close() async {
    _selection++;
    await _recovery?.close();
    return super.close();
  }

  Future<void> _onPause(
    ApbPauseEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    if (_recovery != null) {
      _selection++;
      await _recovery!.pause();
      return;
    }
    await _audioPlayerService.audioPlayer!.pause();
  }

  Future<void> _onResume(
    ApbResumeEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    if (_recovery != null) {
      await _recovery!.resume();
      return;
    }
    await _audioPlayerService.audioPlayer!.play();
  }

  Future<void> _onStop(
    ApbStopPlayerEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    if (_recovery != null) {
      _selection++;
      await _recovery!.stop();
      return;
    }
    await _audioPlayerService.dispose();
    emit(state.copyWith(status: ApbPlayerStateStatus.stopped));
  }

  Future<void> _onSeek(ApbSeekEvent event, Emitter<ApbPlayerState> emit) async {
    if (_recovery != null) {
      await _recovery!.seek(event.position);
      return;
    }
    await _audioPlayerService.audioPlayer!.seek(event.position);
  }

  Future<void> _onSkip(ApbSkipEvent event, Emitter<ApbPlayerState> emit) async {
    Duration audioDuration = event.duration;
    Duration skipPos = event.position + event.skipDuration;
    if (_recovery != null) {
      await _recovery!.seek(skipPos < Duration.zero ? Duration.zero
          : skipPos > audioDuration ? audioDuration : skipPos);
      return;
    }
    if (skipPos < audioDuration && skipPos > const Duration(seconds: 0)) {
      await _audioPlayerService.audioPlayer!.seek(skipPos);
    } else if (skipPos > audioDuration) {
      await _audioPlayerService.audioPlayer!.seek(audioDuration);
    } else {
      await _audioPlayerService.audioPlayer!.seek(const Duration(seconds: 0));
    }
  }

  Future<void> _onNext(ApbNextEvent event, Emitter<ApbPlayerState> emit) async {
    if (_recovery != null) {
      final index = _audioPlayerService.audioPlayer?.nextIndex;
      if (index != null) await _recovery!.seek(Duration.zero, index: index);
      return;
    }
    await _audioPlayerService.audioPlayer!.seekToNext();
  }

  Future<void> _onPrev(ApbPrevEvent event, Emitter<ApbPlayerState> emit) async {
    if (_recovery != null) {
      final index = _audioPlayerService.audioPlayer?.previousIndex;
      if (index != null) await _recovery!.seek(Duration.zero, index: index);
      return;
    }
    await _audioPlayerService.audioPlayer!.seekToPrevious();
  }

  Future<void> _onToggleSpeed(
    ApbToggleSpeedEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    await _audioPlayerService.audioPlayer!.setSpeed(event.speed);
    emit(state.copyWith(speed: event.speed));
  }

  Future<void> _onToggleLoop(
    ApbToggleLoopEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    await _audioPlayerService.audioPlayer!.setLoopMode(event.loopMode);
    emit(state.copyWith(loopMode: event.loopMode));
  }

  Future<void> _onSetLoopMode(
    ApbSetLoopModeEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    await _audioPlayerService.audioPlayer!.setLoopMode(event.loopMode);
    emit(state.copyWith(loopMode: event.loopMode));
  }

  Future<void> _onReplay(
    ApbReplayEvent event,
    Emitter<ApbPlayerState> emit,
  ) async {
    if (_recovery != null) {
      await _recovery!.seek(Duration.zero, index: 0);
      return;
    }
    await _audioPlayerService.audioPlayer!.seek(
      const Duration(seconds: 0),
      index: 0,
    );
  }
  Future<void> _onSetShuffleMode(
      ApbSetShuffleModeEvent event,
      Emitter<ApbPlayerState> emit,
      ) async {
    await _audioPlayerService.audioPlayer!.setShuffleModeEnabled(event.enabled);
    emit(state.copyWith(shuffleModeEnabled: event.enabled));
  }

  @override
  ApbPlayerState? fromJson(Map<String, dynamic> json) {
    try {
      final loopModeIndex = json['loopMode'] as int;
      return ApbPlayerState(
        shuffleModeEnabled: json['shuffleModeEnabled'] as bool,
        loopMode: LoopMode.values[loopModeIndex],
        speed: json['speed'] as double,
      );
    } catch (e) {
      if (kDebugMode) {
        rethrow;
      } else {
        return ApbPlayerState(status: ApbPlayerStateStatus.error);
      }
    }
  }

  @override
  Map<String, dynamic>? toJson(ApbPlayerState state) {
    try {
      return {
        'shuffleModeEnabled': state.shuffleModeEnabled,
        'loopMode': state.loopMode.index,
        'speed': state.speed,
      };
    } catch (e) {
      return null;
    }
  }
}
