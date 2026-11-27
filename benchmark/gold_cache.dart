// A local stand-in for Skia Gold, so the `flutter` fixture measures the test
// runners and not Gold's rate limit, which answers about 7 requests a second.
//
// Flutter's flutter_test_config.dart asks Gold once per test file whether it
// is reachable, and once per golden test for the expected image. GoldCache
// answers those from a folder. A request it has not seen goes to Gold once,
// and its answer is kept for every run after it.
//
// The benchmark points Flutter's golden comparator at it by changing one line
// of the SDK's flutter_goldens.dart for the time of the benchmark, so
// `flutter test` and hottest both ask it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

class GoldCache {
  GoldCache._(this._server, this._dir);

  static const host = 'flutter-gold.skia.org';

  final HttpServer _server;
  final Directory _dir;
  final _client = HttpClient();
  final _fetching = <String, Future<_Answer?>>{};

  /// Requests answered from the folder, and those that went to Gold.
  int hits = 0;
  int misses = 0;

  int get port => _server.port;

  static Future<GoldCache> start(Directory dir) async {
    dir.createSync(recursive: true);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final cache = GoldCache._(server, dir);
    server.listen(cache._answer);
    return cache;
  }

  Future<void> close() async {
    await _server.close(force: true);
    _client.close(force: true);
  }

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    if (request.method != 'GET' || request.headers.host != host) {
      response.statusCode = HttpStatus.badRequest;
      await response.close();
      return;
    }
    final path = request.uri.toString();
    final file = File('${_dir.path}/${base64Url.encode(utf8.encode(path))}.json');
    _Answer? answer;
    if (file.existsSync()) {
      hits++;
      answer = _Answer.fromJson(jsonDecode(file.readAsStringSync()) as Map<String, dynamic>);
    } else {
      // Tests that ask for the same thing at once wait for one request.
      answer = await (_fetching[path] ??= _fetch(path, file).whenComplete(() {
        // Not as arrow: the removed future would be awaited by itself.
        _fetching.remove(path);
      }));
    }
    if (answer == null) {
      response.statusCode = HttpStatus.badGateway;
      await response.close();
      return;
    }
    response.statusCode = answer.status;
    if (answer.contentType != null) {
      response.headers.set(HttpHeaders.contentTypeHeader, answer.contentType!);
    }
    response.add(answer.body);
    await response.close();
  }

  Future<_Answer?> _fetch(String path, File file) async {
    misses++;
    try {
      final response = await (await _client.getUrl(Uri.parse('https://$host$path'))).close();
      final body = await response.fold(<int>[], (bytes, chunk) => bytes..addAll(chunk));
      final answer = _Answer(response.statusCode, response.headers.value(HttpHeaders.contentTypeHeader), body);
      // Written whole, then renamed, so an interrupted benchmark leaves no
      // half answer behind.
      final partial = File('${file.path}.partial')..writeAsStringSync(jsonEncode(answer.toJson()));
      partial.renameSync(file.path);
      return answer;
    } on IOException catch (error, stack) {
      stderr.writeln('gold cache: $path failed: $error\n$stack');
      return null;
    }
  }
}

class _Answer {
  _Answer(this.status, this.contentType, this.body);

  factory _Answer.fromJson(Map<String, dynamic> json) {
    return _Answer(json['status'] as int, json['content_type'] as String?, base64.decode(json['body'] as String));
  }

  final int status;
  final String? contentType;
  final List<int> body;

  Map<String, dynamic> toJson() => {'status': status, 'content_type': contentType, 'body': base64.encode(body)};
}

/// Points the golden comparator of the SDK at the GoldCache on the port in
/// [portVariable] until [restore], by changing the line of
/// flutter_goldens.dart that creates its HttpClient. The port comes from the
/// environment, so the source stays the same from run to run and no compiler
/// cache keeps an old one.
class GoldPatch {
  GoldPatch._(this._file, this._original);

  static const _line = '  final httpClient = io.HttpClient();';
  static const _goldCacheImport = "import 'dart:io' as gold_cache_io;";
  static const portVariable = 'HOTTEST_BENCHMARK_GOLD_PORT';
  static const _marker = '// hottest benchmark: Skia Gold from benchmark/gold_cache.dart';

  final File _file;
  final String _original;

  factory GoldPatch.apply(String flutterRoot) {
    final file = File('$flutterRoot/packages/flutter_goldens/lib/flutter_goldens.dart');
    final original = file.readAsStringSync();
    if (original.contains(_goldCacheImport)) {
      throw StateError(
        '${file.path} still points at the cache of an earlier benchmark, '
        'restore it with: git -C $flutterRoot checkout packages/flutter_goldens',
      );
    }
    if (!original.contains(_line)) {
      throw StateError('${file.path} has no line "${_line.trim()}" to point at the cache, the SDK changed');
    }
    file.writeAsStringSync(
      original
          .replaceFirst("import 'dart:io' as io", "$_goldCacheImport\nimport 'dart:io' as io")
          .replaceFirst(
            _line,
            '  $_marker\n'
            '  final httpClient = io.HttpClient()\n'
            '    ..connectionFactory = (uri, proxyHost, proxyPort) =>\n'
            "        gold_cache_io.Socket.startConnect('127.0.0.1', int.parse(gold_cache_io.Platform.environment['$portVariable']!));",
          ),
    );
    return GoldPatch._(file, original);
  }

  void restore() => _file.writeAsStringSync(_original);
}
