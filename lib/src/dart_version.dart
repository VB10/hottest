/// Whether Dart [version] is newer than [other], by major, minor and patch.
///
/// Versions like `3.14.0-294.0.dev` compare by their `3.14.0` part.
bool isNewerDart(String version, String other) {
  final parts = _numbers(version);
  final otherParts = _numbers(other);
  for (var index = 0; index < 3; index++) {
    if (parts[index] != otherParts[index]) {
      return parts[index] > otherParts[index];
    }
  }
  return false;
}

List<int> _numbers(String version) {
  final core = version.trim().split(RegExp('[-+ ]')).first.split('.');
  return [for (var index = 0; index < 3; index++) int.tryParse(index < core.length ? core[index] : '') ?? 0];
}
