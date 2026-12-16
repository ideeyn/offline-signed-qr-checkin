// Sanitized offline anti-tamper UTC clock:
// Anchors (server_past, uptime_past, device_past) once online, then advances strictly via OS monotonic uptime.
// Never falls back to DateTime.now() if tampered or unverifiable.

import 'dart:async';
import 'dart:convert';

class TimeTrusted {
  TimeTrusted._();

  // Example placeholders (tune per threat model / device fleet)
  static const int driftToleranceMs = 1000;
  static const Duration resyncAfter = Duration(hours: 4);
  static const Duration resyncRetryFloor = Duration(minutes: 10);

  static int _lastRefreshTryMs = 0;
  static Future<DateTime?>? _inFlight;

  static Future<DateTime?> now() async {
    final anchor = _readAnchor();
    final uptimeNow = await UptimeService.elapsedMs();
    if (anchor == null || uptimeNow == null) return _sync();

    final deviceDelta = DateTime.now().millisecondsSinceEpoch - anchor.devicePast;
    final uptimeDelta = uptimeNow - anchor.uptimePast;

    // Device rebooted (uptime reset) or user edited wall clock -> force online re-sync
    if (uptimeDelta < 0 || (deviceDelta - uptimeDelta).abs() > driftToleranceMs) {
      return _sync();
    }

    // Stale anchor still answers offline; trigger non-blocking background refresh
    if (uptimeDelta > resyncAfter.inMilliseconds &&
        uptimeNow - _lastRefreshTryMs > resyncRetryFloor.inMilliseconds) {
      _lastRefreshTryMs = uptimeNow;
      unawaited(_sync());
    }

    // Advance strictly by monotonic uptime delta, never wall clock
    return DateTime.fromMillisecondsSinceEpoch(anchor.serverPast + uptimeDelta, isUtc: true);
  }

  static Future<DateTime?> _sync() =>
      _inFlight ??= _syncOnce().whenComplete(() => _inFlight = null);

  static Future<DateTime?> _syncOnce() async {
    try {
      final serverPast = await NetworkTimeService.nowUtcMs();
      if (serverPast == null) return null;

      // Capture uptimePast and devicePast together right after serverPast returns
      // so slow network RTT cannot bake skew between the two local clocks
      final uptimePast = await UptimeService.elapsedMs();
      final devicePast = DateTime.now().millisecondsSinceEpoch;
      if (uptimePast == null) return null;

      await LocalCache.save(
        'time_trusted_anchor',
        jsonEncode({'server_past': serverPast, 'uptime_past': uptimePast, 'device_past': devicePast}),
      );
      return DateTime.fromMillisecondsSinceEpoch(serverPast, isUtc: true);
    } catch (_) {
      return null; // offline or unreachable -- caller must show error, never use DateTime.now()
    }
  }

  static ({int serverPast, int uptimePast, int devicePast})? _readAnchor() {
    final raw = LocalCache.read('time_trusted_anchor');
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      serverPast: map['server_past'] as int,
      uptimePast: map['uptime_past'] as int,
      devicePast: map['device_past'] as int,
    );
  }
}
