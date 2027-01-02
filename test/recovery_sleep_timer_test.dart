import 'dart:async';

import 'package:audio_player_base/src/bloc/apb_timer/apb_timer_cubit.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('opted-in sleep timer expires without playback position events', () async {
    final expired = Completer<void>();
    final timer = ApbTimerCubit(onExpired: expired.complete);
    addTearDown(timer.close);
    await timer.startTimer(Duration.zero);
    await expired.future.timeout(const Duration(seconds: 5));
    expect(timer.state, Duration.zero);
  });

  test('cancelling the timer prevents its expiration callback', () async {
    var pauses = 0;
    final timer = ApbTimerCubit(onExpired: () => pauses++);
    addTearDown(timer.close);
    await timer.startTimer(Duration.zero);
    await timer.stopTimer();
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(pauses, 0);
  });
}
