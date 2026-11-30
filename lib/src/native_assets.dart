/// The code assets of packages with build hooks, like the SQLite library of
/// `package:sqlite3`, which `dart test` and `flutter test` build before they
/// compile. Without them, an `@Native` function falls back to a library of the
/// system, which may be another version.
library;

import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:file/local.dart';
import 'package:hooks_runner/hooks_runner.dart';
import 'package:logging/logging.dart';
import 'package:package_config/package_config.dart';

/// Runs the build hooks [runPackage] reaches, its dev dependencies included,
/// for this machine, and writes where their code assets are to
/// [nativeAssetsFile], for the compiler's `--native-assets`.
///
/// Returns false when no package has a build hook, and throws when one
/// fails, with its output in the message. [onRerun] gets why a hook ran
/// again instead of using its cached output, like
/// `Rerunning build for sqlite3 in <dir>. Input changed`, or why its Dart
/// script compiled again.
Future<bool> buildNativeAssets({
  required String dartExecutable,
  required String packageConfigPath,
  required String runPackage,
  required File nativeAssetsFile,
  void Function(String reason)? onRerun,
}) async {
  final packageConfigUri = File(packageConfigPath).absolute.uri;
  // The runner finds the hooks through the package graph, which pub of
  // Dart 3.6 and older does not write.
  if (!File.fromUri(packageConfigUri.resolve('package_graph.json')).existsSync()) {
    return false;
  }
  final packageConfig = await loadPackageConfigUri(packageConfigUri);
  final output = StringBuffer();
  final logger = Logger.detached('hottest native assets')
    ..level = Level.INFO
    ..onRecord.listen((record) {
      if (record.level >= Level.WARNING) {
        output.writeln(record.message);
      } else if (record.message.startsWith('Rerunning ') || record.message.startsWith('Recompiling ')) {
        onRerun?.call(record.message);
      }
    });
  final runner = NativeAssetsBuildRunner(
    logger: logger,
    dartExecutable: File(dartExecutable).absolute.uri,
    fileSystem: const LocalFileSystem(),
    packageLayout: _OwnBuildDirectory(
      PackageLayout.fromPackageConfig(
        const LocalFileSystem(),
        packageConfig,
        packageConfigUri,
        runPackage,
        includeDevDependencies: true,
      ),
    ),
    userDefines: UserDefines(workspacePubspec: packageConfigUri.resolve('../pubspec.yaml')),
  );
  if ((await runner.packagesWithBuildHooks()).isEmpty) {
    return false;
  }
  final os = OS.current;
  final result = await runner.build(
    extensions: [
      CodeAssetExtension(
        targetOS: os,
        targetArchitecture: Architecture.current,
        // Loaded from where the hook put them, as `dart test` does.
        linkModePreference: LinkModePreference.dynamic,
        // The lowest macOS that Dart supports, as `dart test` asks for.
        macOS: os == OS.macOS ? MacOSCodeConfig(deploymentVersion: AppleVersion(12)) : null,
      ),
    ],
    linkingEnabled: false,
  );
  if (result.isFailure) {
    throw StateError('A build hook failed: ${result.asFailure.failure}\n$output');
  }
  final windows = os == OS.windows;
  final paths = <String, List<String>>{
    for (final encoded in result.success.encodedAssets)
      if (encoded.isCodeAsset)
        if (CodeAsset.fromEncoded(encoded) case final asset)
          if (_pathOf(asset, windows: windows) case final path?) asset.id: path,
  };
  nativeAssetsFile.parent.createSync(recursive: true);
  nativeAssetsFile.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'format-version': [1, 0, 0],
      'native-assets': {if (paths.isNotEmpty) '${os.name}_${Architecture.current.name}': paths},
    }),
  );
  return true;
}

/// Where the VM finds [asset], in the `native_assets.yaml` format of the
/// Dart SDK's `pkg/vm/lib/native_assets/`, which hooks_runner wrote up to
/// version 2.
List<String>? _pathOf(CodeAsset asset, {required bool windows}) {
  return switch (asset.linkMode) {
    DynamicLoadingBundled() => ['absolute', asset.file!.toFilePath(windows: windows)],
    DynamicLoadingSystem(:final uri) => ['system', uri.toFilePath(windows: windows)],
    LookupInProcess() => ['process'],
    LookupInExecutable() => ['executable'],
    // Static linking needs a linker, which JIT has not.
    _ => null,
  };
}

/// Keeps hottest's builds of the hooks in `.dart_tool/hottest/hooks_runner/`,
/// apart from those of `flutter test` in `.dart_tool/hooks_runner/`.
///
/// Both key a hook's compiled script on the Dart version of the process that
/// runs the hooks, hottest's own executable here and the Flutter tool there.
/// Where those differ and the build configuration does not, as for widget
/// tests on Linux, a shared directory makes each rebuild the other's, a C
/// library on every run.
class _OwnBuildDirectory implements PackageLayout {
  _OwnBuildDirectory(this._layout);

  final PackageLayout _layout;

  @override
  PackageConfig get packageConfig => _layout.packageConfig;

  @override
  Uri get packageConfigUri => _layout.packageConfigUri;

  @override
  String get runPackageName => _layout.runPackageName;

  @override
  bool get includeDevDependencies => _layout.includeDevDependencies;

  @override
  Uri get dartTool => _layout.dartTool;

  @override
  Uri get dartToolHooksRunner => _layout.dartTool.resolve('hottest/hooks_runner/');

  @override
  Uri packageRoot(String packageName) => _layout.packageRoot(packageName);
}
