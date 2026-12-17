/// Serializes full queue snapshots. Requests before the next snapshot share
/// its completion, including errors. Changes during a write get a fresh pass.
class DownloadSaveQueue {
  Future<void> _tail = Future<void>.value();
  Future<void>? _pending;

  Future<void> schedule(Future<void> Function() save) {
    final pending = _pending;
    if (pending != null) return pending;
    return _pending = _tail = _tail.catchError((Object _) {}).then((_) {
      _pending = null;
      return save();
    });
  }
}
