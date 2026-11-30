import 'package:hottest/src/arguments.dart';
import 'package:test/test.dart';

const _spec = ArgumentSpec(
  options: {'name', 'tags', 'dart-define', 'workers'},
  flags: {'watch', 'asserts', 'verbose', 'help'},
  repeatable: {'tags', 'dart-define'},
  splitCommas: {'tags'},
  aliases: {'tag': 'tags', 'concurrency': 'workers'},
  abbreviations: {'n': 'name', 't': 'tags', 'j': 'workers', 'h': 'help', 'v': 'verbose'},
);

Arguments _parse(List<String> args) => parseArguments(args, _spec);

void main() {
  test('an option takes its value after = or as the next argument', () {
    expect(_parse(['--name=a b'])['name'], 'a b');
    expect(_parse(['--name', 'a b'])['name'], 'a b');
    expect(_parse(['--name='])['name'], '');
  });

  test('the next argument is the value also when it starts with a dash', () {
    expect(_parse(['--name', '-x'])['name'], '-x');
  });

  test('a value keeps its = signs', () {
    expect(_parse(['--dart-define', 'A=b=c']).all('dart-define'), ['A=b=c']);
  });

  test('the last value wins', () {
    expect(_parse(['--name=a', '--name', 'b'])['name'], 'b');
  });

  test('a repeatable option collects its values, split at commas where it says so', () {
    final args = _parse(['--tags=a,b', '-t', 'c', '--dart-define=A=1,2', '--dart-define', 'B=3']);
    expect(args.all('tags'), ['a', 'b', 'c']);
    expect(args.all('dart-define'), ['A=1,2', 'B=3']);
  });

  test('an alias stands for its option', () {
    final args = _parse(['--tag=a', '--concurrency', '4']);
    expect(args.all('tags'), ['a']);
    expect(args['workers'], '4');
  });

  test('an abbreviation takes its value next or attached', () {
    expect(_parse(['-n', 'a'])['name'], 'a');
    expect(_parse(['-na'])['name'], 'a');
    expect(_parse(['-j4'])['workers'], '4');
  });

  test('flag abbreviations combine, an option ends them', () {
    final args = _parse(['-hvn', 'a']);
    expect(args.flag('help'), isTrue);
    expect(args.flag('verbose'), isTrue);
    expect(args['name'], 'a');
  });

  test('a flag turns off with --no-, the last one wins', () {
    expect(_parse(['--no-asserts']).flag('asserts', orElse: true), isFalse);
    expect(_parse(['--no-watch', '--watch']).flag('watch'), isTrue);
    expect(_parse([]).flag('asserts', orElse: true), isTrue);
    expect(_parse([]).wasParsed('asserts'), isFalse);
  });

  test('the rest are paths, and everything after --', () {
    final args = _parse(['test/a_test.dart', '--watch', 'test/b', '--', '--name', '-n']);
    expect(args.rest, ['test/a_test.dart', 'test/b', '--name', '-n']);
    expect(args['name'], isNull);
    expect(_parse(['-']).rest, ['-']);
  });

  test('refuses what it does not know or can not parse', () {
    void refuses(List<String> args, String message) {
      expect(() => _parse(args), throwsA(isA<ArgumentException>().having((e) => e.message, 'message', message)));
    }

    refuses(['--plain-name=a'], 'Unknown option --plain-name, hottest --help lists the options');
    refuses(['--no-name'], 'Unknown option --no-name, hottest --help lists the options');
    refuses(['-z'], 'Unknown option -z in -z, hottest --help lists the options');
    refuses(['--name'], '--name needs a value');
    refuses(['-n'], '-n needs a value');
    refuses(['--watch=true'], '--watch takes no value');
  });
}
