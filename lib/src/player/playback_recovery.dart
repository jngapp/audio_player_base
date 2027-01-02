class ApbPlaybackWatchdog {
  final DateTime Function() now;
  final Duration timeout;
  final int maxAttempts;
  DateTime? _lastProgress;
  DateTime? _idleSince;
  DateTime? _stableSince;
  Duration _position = Duration.zero;
  bool requested = false;
  bool recovering = false;
  bool waiting = true;

  void setWaiting(bool value) {
    if (waiting == value) return;
    waiting = value;
    _lastProgress = now();
    _stableSince = value ? null : now();
  }

  void healthy() {
    if (!requested || waiting || recovering) return;
    _stableSince ??= now();
    if (now().difference(_stableSince!) >= const Duration(seconds: 15)) {
      attempts = 0;
    }
  }

  int attempts = 0;

  ApbPlaybackWatchdog({
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 5),
    this.maxAttempts = 3,
  }) : now = now ?? DateTime.now;

  bool get needsRefresh =>
      _idleSince != null && now().difference(_idleSince!) >= timeout;

  Duration get _retryDelay => timeout * (1 << attempts);

  bool get due =>
      requested &&
      waiting &&
      !recovering &&
      _lastProgress != null &&
      now().difference(_lastProgress!) >= _retryDelay;

  bool get exhausted => due && attempts >= maxAttempts;

  void play() {
    requested = true;
    recovering = false;
    attempts = 0;
    waiting = true;
    _idleSince = null;
    transition();
  }

  void pause() {
    if (requested || _idleSince == null) _idleSince = now();
    requested = false;
    recovering = false;
    _stableSince = null;
  }

  void transition({Duration position = Duration.zero}) {
    _position = position;
    _lastProgress = now();
    _stableSince = null;
  }

  void progress(Duration position) {
    if (!requested || recovering || position <= _position) return;
    final current = now();
    if (_lastProgress == null ||
        current.difference(_lastProgress!) >= timeout) {
      _stableSince = current;
    }
    _stableSince ??= current;
    _lastProgress = current;
    _position = position;
    if (current.difference(_stableSince!) >= const Duration(seconds: 15)) {
      attempts = 0;
    }
  }

  bool claimRecovery() {
    if (!due || attempts >= maxAttempts) return false;
    attempts++;
    recovering = true;
    _stableSince = null;
    return true;
  }

  void recoveryFinished() {
    recovering = false;
    _lastProgress = now();
  }
}
