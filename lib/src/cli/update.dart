import 'dart:async';
import 'dart:io';

import 'package:hottest/src/embedded_sources.dart';

/// The GitHub repository of the releases, like the installers take it.
final _repo = Platform.environment['HOTTEST_REPO'] ?? 'passsy/hottest';

/// A native executable is its own script, a Dart VM runs a snapshot or source.
bool get _isNativeExecutable => Platform.script.toFilePath() == Platform.resolvedExecutable;

/// Installed with `dart pub global activate`, which pub has to update. Pub
/// runs a snapshot from `<PUB_CACHE>/global_packages`, wherever the cache is.
bool get _isPubGlobal => Platform.script.pathSegments.contains('global_packages');

/// `hottest upgrade [version]`: installs the latest release, or that version,
/// over this executable with the installer of that release.
Future<int> upgrade(List<String> args) async {
  if (args.length > 1) {
    stderr.writeln('Usage: hottest upgrade [version]');
    return 64;
  }
  final version = args.firstOrNull?.replaceFirst(RegExp('^v'), '');
  if (_isPubGlobal) {
    stderr.writeln(
      'hottest runs from pub, upgrade it with: dart pub global activate hottest ${version ?? ''}'.trimRight(),
    );
    return 1;
  }
  if (!_isNativeExecutable) {
    stderr.writeln('hottest runs from source here, update the checkout instead.');
    return 1;
  }
  // The installers put the executable into <install>/bin.
  final binDir = File(Platform.resolvedExecutable).parent;
  if (binDir.uri.pathSegments.lastWhere((s) => s.isNotEmpty) != 'bin') {
    stderr.writeln('hottest is not in the bin folder of an install, reinstall it as the README says.');
    return 1;
  }
  var base = 'https://github.com/$_repo/releases/latest/download';
  if (version != null) {
    base = 'https://github.com/$_repo/releases/download/v$version';
  }
  // Like the installers, which get it too, for a release that is not on GitHub.
  base = Platform.environment['HOTTEST_DOWNLOAD_URL'] ?? base;
  final installer = Platform.isWindows ? 'install.ps1' : 'install.sh';
  final temp = Directory.systemTemp.createTempSync('hottest-upgrade');
  try {
    final script = File('${temp.path}/$installer');
    final client = HttpClient();
    try {
      final response = await (await client.getUrl(Uri.parse('$base/$installer'))).close();
      if (response.statusCode != 200) {
        stderr.writeln('Could not download $base/$installer, HTTP ${response.statusCode}.');
        return 1;
      }
      await response.pipe(script.openWrite());
    } on Object catch (error) {
      // Offline, an unknown host or a malformed HOTTEST_DOWNLOAD_URL.
      stderr.writeln('Could not download $base/$installer: $error');
      return 1;
    } finally {
      client.close();
    }
    final Process process;
    try {
      process = await Process.start(
        Platform.isWindows ? 'powershell' : 'sh',
        [
          if (Platform.isWindows) ...['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File'],
          script.path,
        ],
        environment: {
          'HOTTEST_INSTALL': binDir.parent.path,
          'HOTTEST_NO_MODIFY_PATH': '1',
          if (version != null) 'HOTTEST_VERSION': version,
        },
        mode: ProcessStartMode.inheritStdio,
      );
    } on ProcessException catch (error) {
      stderr.writeln('Could not run the installer: ${error.message}');
      return 1;
    }
    return await process.exitCode;
  } finally {
    temp.deleteSync(recursive: true);
  }
}

/// The update check, kept in `~/.hottest/update_check`: when it last asked
/// GitHub, the latest release it found, and when it last said so.
///
/// It asks GitHub at most once a day, in the background, and never waits for
/// the answer. A run that exits first asks again next time.
class UpdateCheck {
  UpdateCheck.load(this._file) {
    try {
      final [checked, latest, notified] = _file.readAsStringSync().split(' ');
      _checked = DateTime.fromMillisecondsSinceEpoch(int.parse(checked));
      _latest = latest == '-' ? null : latest;
      _notified = DateTime.fromMillisecondsSinceEpoch(int.parse(notified));
    } on Object {
      // Missing or from another version, as if it never ran.
    }
  }

  final File _file;
  DateTime _checked = DateTime(0);
  String? _latest;
  DateTime _notified = DateTime(0);

  /// Loads the check and asks GitHub when the last time was a day ago.
  /// Null on CI, without a terminal, with HOTTEST_NO_UPDATE_CHECK set, or
  /// when hottest runs from a checkout.
  static UpdateCheck? start() {
    final env = Platform.environment;
    if (env.containsKey('CI') || env.containsKey('HOTTEST_NO_UPDATE_CHECK') || !stderr.hasTerminal) {
      return null;
    }
    if (!_isNativeExecutable && !_isPubGlobal) {
      return null;
    }
    final home = env['HOME'] ?? env['USERPROFILE'];
    if (home == null) {
      return null;
    }
    final check = UpdateCheck.load(File('$home/.hottest/update_check'));
    if (DateTime.now().difference(check._checked) >= const Duration(days: 1)) {
      unawaited(check._fetch());
    }
    return check;
  }

  /// Saves only once GitHub answered or failed, so a run that exits first
  /// leaves the check to the next run.
  Future<void> _fetch() async {
    try {
      _latest = await _latestRelease(timeout: const Duration(seconds: 5)) ?? _latest;
    } on Object {
      // Offline, or GitHub answered something else. Tomorrow again.
    }
    _checked = DateTime.now();
    _save();
  }

  /// The notice of a newer release, once a day, from what the check knows
  /// now, without waiting for it.
  String? takeNotice() {
    final latest = _latest;
    if (latest == null || !isNewer(latest, hottestVersion)) {
      return null;
    }
    if (DateTime.now().difference(_notified) < const Duration(days: 1)) {
      return null;
    }
    _notified = DateTime.now();
    _save();
    return updateNotice(latest, pub: _isPubGlobal);
  }

  void _save() {
    try {
      _file.parent.createSync(recursive: true);
      _file.writeAsStringSync(
        '${_checked.millisecondsSinceEpoch} ${_latest ?? '-'} ${_notified.millisecondsSinceEpoch}',
      );
    } on Object {
      // A read-only home only means more checks.
    }
  }
}

String updateNotice(String latest, {required bool pub}) {
  final command = pub ? 'dart pub global activate hottest' : 'hottest upgrade';
  return 'hottest $latest is available, you have $hottestVersion. Update with: $command';
}

/// The version of the latest release, from where github.com redirects to.
/// Unlike the GitHub API, that has no rate limit per IP.
Future<String?> _latestRelease({required Duration timeout}) async {
  final client = HttpClient();
  // Closing the client ends a request that hangs, a Future.timeout would not.
  final timer = Timer(timeout, () => client.close(force: true));
  try {
    final request = await client.headUrl(Uri.parse('https://github.com/$_repo/releases/latest'));
    request.followRedirects = false;
    final response = await request.close();
    await response.drain<void>();
    return versionFromTagUrl(response.headers.value(HttpHeaders.locationHeader));
  } finally {
    timer.cancel();
    client.close(force: true);
  }
}

/// `0.2.0` from `https://github.com/passsy/hottest/releases/tag/v0.2.0`.
String? versionFromTagUrl(String? location) {
  if (location == null) {
    return null;
  }
  return RegExp(r'/releases/tag/v?(\d+\.\d+\.\d+)$').firstMatch(location)?.group(1);
}

/// Whether [version] is newer than [current], both `major.minor.patch`.
/// A prerelease of [current], like `0.2.0-dev.1`, counts as that version.
bool isNewer(String version, String current) {
  List<int> parts(String v) => v.split('-').first.split('.').map(int.parse).toList();
  final [a, b] = [parts(version), parts(current)];
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) {
      return a[i] > b[i];
    }
  }
  return false;
}
