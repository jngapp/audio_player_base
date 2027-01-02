import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:audio_player_base/audio_player_base.dart';

class ApbCustomStreamBuilder<T> extends StatelessWidget {
  final Widget Function(BuildContext context) defaultBuilder;
  final Widget Function(BuildContext context, T snapshotData) itemBuilder;
  final Stream stream;

  const ApbCustomStreamBuilder({
    super.key,
    required this.defaultBuilder,
    required this.stream,
    required this.itemBuilder,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      stream: stream,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return itemBuilder(context, snapshot.data!);
        }
        return defaultBuilder(context);
      },
    );
  }
}

class ApbActiveStreamBuilder<T> extends StatelessWidget {
  final Widget Function(BuildContext context) defaultBuilder;
  final Widget Function(
    BuildContext context,
    ApbPlayerStateStream psStream,
    ApbPlayablePlaylist playlist,
    ApbPlayableAudio loadingAudio,
  )
  loadingBuilder;
  final Widget Function(
    BuildContext context,
    ApbPlayerStateStream psStream,
      ApbPlayablePlaylist playlist,
    ApbPlayableAudio playingAudio,
  )
  playingBuilder;
  final Widget Function(BuildContext context)? stoppedBuilder;
  final Widget Function(BuildContext context)? errorBuilder;
  final Widget Function(BuildContext context, ApbPlayableAudio audio)?
  startUpBuilder;

  const ApbActiveStreamBuilder({
    super.key,
    required this.loadingBuilder,
    required this.defaultBuilder,
    required this.playingBuilder,
    this.stoppedBuilder, this.errorBuilder,
    this.startUpBuilder
  });

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ApbPlayerBloc, ApbPlayerState>(
      builder: (context, state) {
        switch (state.status) {
          case ApbPlayerStateStatus.startUp:
            return startUpBuilder?.call(context, state.initialAudio!) ?? defaultBuilder(context);
          case ApbPlayerStateStatus.loading:
            if (state.playerStream == null || state.playlist == null || state.initialAudio == null) {
              return defaultBuilder(context);
            }
            return loadingBuilder(context, state.playerStream!, state.playlist!, state.initialAudio!);
          case ApbPlayerStateStatus.playing:
            return ApbCustomStreamBuilder<int>(
                defaultBuilder: (context) => defaultBuilder(context),
                stream: state.playerStream!.currentIndexStream,
                itemBuilder: (context, currentIndex) {
                  final currentAudio = state.playlist!.audios![currentIndex];
                  return playingBuilder(context, state.playerStream!, state.playlist!, currentAudio);
                }
            );
          case ApbPlayerStateStatus.stopped:
            return stoppedBuilder?.call(context) ?? defaultBuilder(context);
          case ApbPlayerStateStatus.error:
            return errorBuilder?.call(context) ?? defaultBuilder(context);
          case ApbPlayerStateStatus.idle:
            return defaultBuilder(context);
          default:
            return defaultBuilder(context);
        }
      },
    );
  }
}

class ApbPlayingOrNotStreamBuilder extends StatelessWidget {
  const ApbPlayingOrNotStreamBuilder({
    super.key,
    required this.defaultBuilder,
    required this.playingBuilder,
  });

  final Widget Function(BuildContext context, ApbPlayerStateStream psStream)
  playingBuilder;
  final Widget Function(BuildContext context) defaultBuilder;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ApbPlayerBloc, ApbPlayerState>(
      builder: (context, state) {
        switch (state.status) {
          case ApbPlayerStateStatus.playing:
            return playingBuilder(context, state.playerStream!);
          case ApbPlayerStateStatus.stopped:
            return defaultBuilder(context);
          case ApbPlayerStateStatus.loading:
            return defaultBuilder(context);
          case ApbPlayerStateStatus.error:
            return defaultBuilder(context);
          default:
            return defaultBuilder(context);
        }
      },
    );
  }
}

class ApbPlayerStreamBuilder extends StatelessWidget {
  const ApbPlayerStreamBuilder(
      {super.key, required this.playingBuilder, this.startupBuilder, this.defaultBuilder});

  final Widget Function(BuildContext context, ApbPlayableAudio audio, ApbPlayablePlaylist playlist) playingBuilder;
  final Widget Function(BuildContext context)? defaultBuilder;
  final Widget Function(BuildContext context, ApbPlayableAudio startupAudio)? startupBuilder;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ApbPlayerBloc, ApbPlayerState>(
      builder: (context, state) {
        if(state.shouldHide == true) {
          return SizedBox.shrink();
        }
        else if ((state.status == ApbPlayerStateStatus.playing ||
            state.status == ApbPlayerStateStatus.loading) &&
            state.playerStream != null && state.playlist != null) {
          return ApbCustomStreamBuilder<int>(
              defaultBuilder: (context) => SizedBox.shrink(),
              stream: state.playerStream!.currentIndexStream,
              itemBuilder: (context, currentIndex) {
                final currentAudio = state.playlist!.audios![currentIndex];
                return playingBuilder(context, currentAudio, state.playlist!);
              }
          );
        }
        else if (state.status == ApbPlayerStateStatus.startUp) {
          return startupBuilder?.call(context, state.initialAudio!) ??
              SizedBox.shrink();
        }
        else {
          return defaultBuilder?.call(context) ?? SizedBox.shrink();
        }
      },
    );
  }
}
