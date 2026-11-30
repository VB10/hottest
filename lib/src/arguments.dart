/// The command line of hottest, parsed like `package:args` parses the one of
/// `flutter test` and `dart test`, so their commands work unchanged.
///
/// - An option takes its value as `--name=value` or `--name value`, and an
///   abbreviation as `-n value` or `-nvalue`.
/// - A flag is `--name`, `--no-name` turns it off, and flag abbreviations
///   combine, like `-hv`.
/// - The last value of an option wins, a repeatable one collects all of them,
///   split at commas when [ArgumentSpec.splitCommas] says so.
/// - `--` ends the options, everything after it is a path.
library;

/// The options and flags a command line may have.
class ArgumentSpec {
  const ArgumentSpec({
    required this.options,
    required this.flags,
    this.repeatable = const {},
    this.splitCommas = const {},
    this.aliases = const {},
    this.abbreviations = const {},
  });

  /// Names of the options that take a value.
  final Set<String> options;

  /// Names of the flags, which take no value.
  final Set<String> flags;

  /// Options that collect every value instead of keeping the last.
  final Set<String> repeatable;

  /// Of [repeatable], the ones whose values hold several, split at commas.
  final Set<String> splitCommas;

  /// Other names of an option or flag, to the name it stands for.
  final Map<String, String> aliases;

  /// Single letters, to the option or flag they stand for.
  final Map<String, String> abbreviations;
}

/// A parsed command line.
class Arguments {
  Arguments._(this._values, this._flags, this.rest);

  final Map<String, List<String>> _values;
  final Map<String, bool> _flags;

  /// The arguments that are no options, in order.
  final List<String> rest;

  /// The last value of option [name], null when it is not given.
  String? operator [](String name) => _values[name]?.last;

  /// Every value of option [name], in order.
  List<String> all(String name) => _values[name] ?? const [];

  /// Whether flag [name] is on, [orElse] when it is not given.
  bool flag(String name, {bool orElse = false}) => _flags[name] ?? orElse;

  /// Whether option or flag [name] is given.
  bool wasParsed(String name) => _values.containsKey(name) || _flags.containsKey(name);
}

/// A command line that [parseArguments] can't parse.
class ArgumentException implements Exception {
  ArgumentException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Parses [args] by [spec], or throws an [ArgumentException].
Arguments parseArguments(List<String> args, ArgumentSpec spec) {
  final values = <String, List<String>>{};
  final flags = <String, bool>{};
  final rest = <String>[];

  void addValue(String name, String value) {
    final list = values.putIfAbsent(name, () => []);
    final split = spec.splitCommas.contains(name) ? value.split(',') : [value];
    if (spec.repeatable.contains(name)) {
      list.addAll(split);
    } else {
      list
        ..clear()
        ..add(value);
    }
  }

  String resolve(String name) => spec.aliases[name] ?? name;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    // Takes the next argument as the value of [shown], like package:args
    // also when it starts with a dash.
    String next(String shown) {
      if (i + 1 >= args.length) {
        throw ArgumentException('$shown needs a value');
      }
      return args[++i];
    }

    if (arg == '--') {
      rest.addAll(args.skip(i + 1));
      break;
    }
    if (arg.startsWith('--')) {
      final body = arg.substring(2);
      final equals = body.indexOf('=');
      final given = equals < 0 ? body : body.substring(0, equals);
      final name = resolve(given);
      if (spec.options.contains(name)) {
        addValue(name, equals < 0 ? next('--$given') : body.substring(equals + 1));
        continue;
      }
      final isFlag = spec.flags.contains(name);
      final negated = given.startsWith('no-') ? resolve(given.substring(3)) : null;
      if (!isFlag && (negated == null || !spec.flags.contains(negated))) {
        throw ArgumentException('Unknown option --$given, hottest --help lists the options');
      }
      if (equals >= 0) {
        throw ArgumentException('--$given takes no value');
      }
      // A flag named like no-asserts is a flag of its own, not a negation.
      if (isFlag) {
        flags[name] = true;
      } else {
        flags[negated!] = false;
      }
      continue;
    }
    if (arg.startsWith('-') && arg.length > 1) {
      // -n value, -nvalue, or flags in a row like -hv.
      for (var c = 1; c < arg.length; c++) {
        final letter = arg[c];
        final name = spec.abbreviations[letter];
        if (name == null) {
          throw ArgumentException('Unknown option -$letter in $arg, hottest --help lists the options');
        }
        if (spec.options.contains(name)) {
          addValue(name, c + 1 < arg.length ? arg.substring(c + 1) : next('-$letter'));
          break;
        }
        flags[name] = true;
      }
      continue;
    }
    rest.add(arg);
  }
  return Arguments._(values, flags, rest);
}
