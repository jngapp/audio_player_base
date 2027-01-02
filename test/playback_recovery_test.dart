import 'package:audio_player_base/src/player/playback_recovery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  late ApbPlaybackWatchdog watchdog;

  setUp(() {
    now = DateTime(2027);
    watchdog = ApbPlaybackWatchdog(now: () => now);
  });

  void elapse(int seconds) => now = now.add(Duration(seconds: seconds));

  test('initial loading and buffering recover after five seconds', () {
    watchdog.play();
    elapse(4);
    expect(watchdog.claimRecovery(), false);
    elapse(1);
    expect(watchdog.claimRecovery(), true);
    expect(watchdog.claimRecovery(), false);
  });

  test('only advancing confirmed positions extend the deadline', () {
    watchdog.play();
    elapse(4);
    watchdog.progress(const Duration(seconds: 1));
    elapse(4);
    watchdog.progress(const Duration(seconds: 1));
    expect(watchdog.claimRecovery(), false);
    elapse(1);
    expect(watchdog.claimRecovery(), true);
  });

  test('pause and completion never recover or autoplay', () {
    watchdog.play();
    watchdog.pause();
    elapse(30);
    expect(watchdog.claimRecovery(), false);
    expect(watchdog.needsRefresh, true);
    expect(watchdog.requested, false);
  });

  test('idle refresh threshold is five seconds', () {
    watchdog.play();
    watchdog.pause();
    elapse(4);
    expect(watchdog.needsRefresh, false);
    elapse(1);
    expect(watchdog.needsRefresh, true);
  });

  test('recovery is single flight with bounded exponential backoff', () {
    watchdog.play();
    for (var attempt = 0; attempt < 3; attempt++) {
      elapse(5 * (1 << attempt));
      expect(watchdog.claimRecovery(), true);
      expect(watchdog.claimRecovery(), false);
      watchdog.recoveryFinished();
    }
    elapse(40);
    expect(watchdog.exhausted, true);
    expect(watchdog.claimRecovery(), false);
    watchdog.play();
    expect(watchdog.exhausted, false);
    elapse(5);
    expect(watchdog.claimRecovery(), true);
  });

  test('brief progress does not reset the retry budget', () {
    watchdog.play();
    elapse(5);
    expect(watchdog.claimRecovery(), true);
    watchdog.recoveryFinished();
    watchdog.progress(const Duration(seconds: 1));
    expect(watchdog.attempts, 1);
    for (var second = 2; second <= 17; second++) {
      elapse(1);
      watchdog.progress(Duration(seconds: second));
    }
    expect(watchdog.attempts, 0);
  });

  test('ready playback cannot trigger a conservative recovery', () {
    watchdog.play();
    watchdog.setWaiting(false);
    elapse(120);
    expect(watchdog.claimRecovery(), false);
    watchdog.setWaiting(true);
    elapse(4);
    expect(watchdog.claimRecovery(), false);
    elapse(1);
    expect(watchdog.claimRecovery(), true);
  });

  test('seek resets position baseline without counting as progress', () {
    watchdog.play();
    watchdog.progress(const Duration(seconds: 50));
    watchdog.transition(position: const Duration(seconds: 5));
    elapse(4);
    watchdog.progress(const Duration(seconds: 6));
    elapse(4);
    expect(watchdog.claimRecovery(), false);
  });
}
