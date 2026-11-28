/// Dart source for the generated entry of a Flutter project, which puts
/// Flutter's settings back to their defaults between test files.
///
/// `flutter test` starts a process per file, so whatever a test leaves
/// behind ends with its file: a view size, a locale, a surface size. In a
/// warm worker the tests of the next file would start with it, and fail
/// there but pass alone.
///
/// A file's tests start like in a process of their own:
///
/// - Before the file's `setUpAll`, everything is reset, see
///   `_resetFlutterState` below for what that covers.
/// - Between the tests of one file nothing is reset, like in `flutter test`.
///   A file may set a size once in its `setUpAll`.
/// - A worker that comes back to a file after tests of other files resets
///   again when the file had left the defaults in place. When it had not,
///   the state stays as it is: what the file had set cannot be put back.
///
/// The code calls what newer Flutter versions added through `dynamic`, so
/// the entry compiles on older ones too.
const flutterResetImports = '''
import 'package:flutter/foundation.dart' as flutter_foundation;
import 'package:flutter/scheduler.dart' as flutter_scheduler;
import 'package:flutter/widgets.dart' as flutter_widgets;
''';

/// See [flutterResetImports].
const flutterResetSource = r'''
/// [_flutterState] right after a reset.
String? _pristineFlutterState;

/// The file of the test that ran last.
String? _lastFile;

/// [_flutterState] after the last test of each file that ran.
final _flutterStateLeftBy = <String, String>{};

/// The binding when it has the widgets layer. Flutter's own tests also
/// install a bare BindingBase, whose instance getters assert.
flutter_widgets.WidgetsBinding? _widgetsBinding() {
  if (flutter_foundation.BindingBase.debugBindingType() == null) {
    return null;
  }
  try {
    return flutter_widgets.WidgetsBinding.instance;
  } on Object {
    return null;
  }
}

/// The settings a test can leave behind, as far as they can be read.
String _flutterState() {
  final binding = _widgetsBinding();
  if (binding == null) {
    return '';
  }
  final dispatcher = binding.platformDispatcher;
  return [
    for (final view in dispatcher.views) ...[
      view.physicalSize,
      view.devicePixelRatio,
      view.padding,
      view.viewInsets,
      view.viewPadding,
    ],
    _surfaceConstraints(binding),
    dispatcher.locales,
    dispatcher.textScaleFactor,
    dispatcher.platformBrightness,
    dispatcher.alwaysUse24HourFormat,
    dispatcher.accessibilityFeatures,
    flutter_foundation.debugDefaultTargetPlatformOverride,
    flutter_scheduler.timeDilation,
  ].join('|');
}

/// What the views lay out in, which differs from their size while a surface
/// size is set.
String _surfaceConstraints(flutter_widgets.WidgetsBinding binding) {
  try {
    final dynamic renderViews = (binding as dynamic).renderViews;
    return [for (final renderView in renderViews) '${renderView.configuration.logicalConstraints}'].join(',');
  } on NoSuchMethodError {
    // An older Flutter, the surface size then stays as it is.
    return '';
  }
}

/// Puts back to the defaults what tests set and `flutter_test` leaves:
/// the sizes, paddings and pixel ratios of views and displays, locale, text
/// scale, brightness and the other platform values, the surface size, the
/// image cache, the platform override and the time dilation.
Future<void> _resetFlutterState() async {
  final binding = _widgetsBinding();
  if (binding == null) {
    return;
  }
  final dispatcher = binding.platformDispatcher;
  if (dispatcher is TestPlatformDispatcher) {
    dispatcher.clearAllTestValues();
    // Views and displays keep values of their own since Flutter 3.10.
    try {
      for (final view in (dispatcher as dynamic).views) {
        view.reset();
      }
      for (final display in (dispatcher as dynamic).displays) {
        display.reset();
      }
    } on NoSuchMethodError {
      // An older Flutter, clearAllTestValues covers its window.
    }
  }
  flutter_widgets.imageCache
    ..clear()
    ..clearLiveImages();
  flutter_foundation.debugDefaultTargetPlatformOverride = null;
  if (flutter_scheduler.timeDilation != 1.0) {
    flutter_scheduler.timeDilation = 1.0;
  }
  WidgetController.hitTestWarningShouldBeFatal = false;
  flutter_foundation.FlutterError.resetErrorCount();
  // Last: it runs a test of its own, which checks what the lines above reset.
  if (binding is TestWidgetsFlutterBinding) {
    await _resetSurfaceSize(binding);
  }
  _pristineFlutterState ??= _flutterState();
}

/// Takes back a `setSurfaceSize`, which the binding only allows in a test.
Future<void> _resetSurfaceSize(TestWidgetsFlutterBinding binding) async {
  final view = binding.platformDispatcher.implicitView;
  if (view == null) {
    return;
  }
  final size = view.physicalSize / view.devicePixelRatio;
  final ofViews = flutter_widgets.BoxConstraints.tight(size).toString();
  final constraints = _surfaceConstraints(binding);
  if (constraints.isEmpty || constraints == ofViews) {
    return;
  }
  try {
    await binding.runTest(() => binding.setSurfaceSize(null), () {});
    binding.postTest();
  } catch (_) {
    // A binding of the project that runs its tests another way. The next
    // test then starts with the surface size, as it did before.
  }
}

/// Before each test of [file]: resets when the worker comes back to a file
/// that relies on the defaults. A first test of a file needs nothing, its
/// setUpAll has reset already.
///
/// Null without a reset, not a Future: an async setUp before the file's own
/// ones puts them one microtask later than in flutter test, and a test that
/// races its own pending work against the tearDown can then lose the race.
Future<void>? _enterFile(String file) {
  final isSwitch = _lastFile != file;
  final comesBack = isSwitch && _flutterStateLeftBy.containsKey(file);
  _lastFile = file;
  if (isSwitch) {
    // The first error a file reports prints in full, the next ones as one
    // line. In flutter test the count starts at zero per file.
    flutter_foundation.FlutterError.resetErrorCount();
  }
  if (comesBack) {
    // What a file set on purpose cannot be put back, so only a file that
    // left the defaults gets them again.
    if (_flutterStateLeftBy[file] == _pristineFlutterState) {
      return _resetFlutterState();
    }
  }
  return null;
}

/// After each test of [file].
void _leaveFile(String file) {
  _flutterStateLeftBy[file] = _flutterState();
}
''';
