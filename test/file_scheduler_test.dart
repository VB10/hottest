import 'package:shuttle/src/file_scheduler.dart';
import 'package:test/test.dart';

void main() {
  test('every worker claims a file and runs its tests in order', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2],
      'b_test.dart': [3, 4],
    }, expectedMs: (_) => 100);
    expect(scheduler.next(1), 0);
    expect(scheduler.next(2), 3);
    expect(scheduler.next(1), 1);
    expect(scheduler.next(2), 4);
    expect(scheduler.next(1), 2);
    expect(scheduler.isDrained, isTrue);
  });

  test('shares a file only after its first test reported its set up', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2, 3],
    }, expectedMs: (_) => 100);
    expect(scheduler.next(1), 0);
    expect(scheduler.next(2), isNull);
    scheduler.finished(0, ms: 5);
    expect(scheduler.next(2), 3);
  });

  test('keeps a file with an expensive set up on its worker', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2, 3],
    }, expectedMs: (_) => 10);
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 7000);
    expect(scheduler.next(2), isNull);
    expect(scheduler.next(1), 1);
  });

  test('a worker that already set up a file takes more of it for free', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2, 3, 4, 5],
      'b_test.dart': [6],
    }, expectedMs: (_) => 100);
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 150);
    expect(scheduler.next(2), 6);
    // 4 tests of 100ms left, set up costs 2 * 150ms.
    expect(scheduler.next(2), 5);
    expect(scheduler.next(2), 4);
  });

  test('estimates new tests from the tests of their file that ran', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2, 3, 4],
    }, expectedMs: (_) => null);
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 1300, setUpAllMs: 1200);
    expect(scheduler.next(2), isNull);
    expect(scheduler.next(1), 1);
    scheduler.finished(1, ms: 2);
    expect(scheduler.next(2), isNull);
  });

  test('shares a file on a cold run when its setUpAll is cheap', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2, 3, 4],
    }, expectedMs: (_) => null);
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 500, setUpAllMs: 10);
    expect(scheduler.next(2), 4);
  });

  test('keeps a file on its worker when its first test was slower than the others', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2, 3, 4],
    }, expectedMs: (_) => null);
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 500, setUpAllMs: 10);
    expect(scheduler.next(1), 1);
    scheduler.finished(1, ms: 5);
    expect(scheduler.next(2), isNull);
  });

  test('helps a file far longer than its share before claiming another', () {
    final scheduler = FileScheduler(
      {
        'long_test.dart': [0, 1, 2, 3, 4, 5],
        'a_test.dart': [6],
        'b_test.dart': [7],
      },
      expectedMs: (index) => index < 6 ? 1000 : 100,
      workers: 3,
    );
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 1000);
    // 5s left of long_test.dart, 5.2s left in all, 1.7s each for 3 workers.
    expect(scheduler.next(2), 5);
    expect(scheduler.next(3), 4);
  });

  test('claims a new file when no claimed file is behind', () {
    final scheduler = FileScheduler(
      {
        'a_test.dart': [0, 1],
        'b_test.dart': [2, 3],
      },
      expectedMs: (_) => 100,
      workers: 2,
    );
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 100);
    expect(scheduler.next(2), 2);
  });

  test('shares a file whose first test is just long, by its measured set up', () {
    FileScheduler schedulerWith(Map<String, int> setUpMs) {
      final scheduler = FileScheduler(
        {
          'a_test.dart': [0, 1, 2, 3, 4],
        },
        expectedMs: (index) => index == 0 ? 5000 : 2000,
        setUpMs: setUpMs,
      );
      expect(scheduler.next(1), 0);
      scheduler.finished(0, ms: 5000);
      expect(scheduler.next(1), 1);
      scheduler.finished(1, ms: 200);
      return scheduler;
    }

    // Guessed: the first test took 4.8s longer than the other one.
    expect(schedulerWith(const {}).next(2), isNull);
    expect(schedulerWith(const {'a_test.dart': 100}).next(2), 4);
  });

  test('measures the set up of a shared file', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2, 3],
    }, expectedMs: (_) => 1000);
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 1000);
    expect(scheduler.next(2), 3);
    scheduler.finished(3, ms: 1300);
    expect(scheduler.setUpMs, {'a_test.dart': 300});
  });

  test('keeps files that expect the test font off workers that loaded fonts', () {
    final scheduler = FileScheduler(
      {
        'fonts_test.dart': [0, 1],
        'plain_test.dart': [2, 3],
        'more_fonts_test.dart': [4],
      },
      expectedMs: (_) => 100,
      fontFiles: {'fonts_test.dart', 'more_fonts_test.dart'},
      workers: 2,
    );
    // Files without fonts first.
    expect(scheduler.next(1), 2);
    expect(scheduler.next(2), 0);
    expect(scheduler.next(2), 1);
    // Worker 2 loaded fonts, it may only take files that load them too.
    expect(scheduler.next(2), 4);
    expect(scheduler.next(2), isNull);
    expect(scheduler.next(1), 3);
  });

  test('a worker that loaded fonts restarts for files that expect the test font', () {
    final scheduler = FileScheduler(
      {
        'fonts_test.dart': [0],
        'plain_test.dart': [1],
      },
      expectedMs: (_) => 100,
      fontFiles: {'fonts_test.dart'},
    );
    expect(scheduler.next(1), 1);
    expect(scheduler.next(2), 0);
    expect(scheduler.needsRestart(2), isFalse);
  });

  test('never shares an ordered file', () {
    final scheduler = FileScheduler(
      {
        'a_test.dart': [0, 1, 2, 3],
      },
      expectedMs: (_) => 100,
      ordered: {'a_test.dart'},
    );
    expect(scheduler.next(1), 0);
    scheduler.finished(0, ms: 100);
    expect(scheduler.next(2), isNull);
  });

  test('sends tiny tests of its own file in one batch', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2, 3, 4],
      'b_test.dart': [5, 6],
    }, expectedMs: (index) => index == 3 ? 500 : 1);
    expect(scheduler.nextBatch(1), [0, 1, 2]);
    expect(scheduler.nextBatch(1), [3]);
    expect(scheduler.nextBatch(1), [4]);
  });

  test('sends tests one at a time while their duration is unknown', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2],
    }, expectedMs: (_) => null);
    expect(scheduler.nextBatch(1), [0]);
  });

  test('gives back tests a worker did not run, to run first', () {
    final scheduler = FileScheduler({
      'a_test.dart': [0, 1, 2],
    }, expectedMs: (_) => 1);
    expect(scheduler.nextBatch(1), [0, 1, 2]);
    expect(scheduler.isDrained, isTrue);
    scheduler.giveBack([1, 2]);
    expect(scheduler.isDrained, isFalse);
    expect(scheduler.nextBatch(1), [1, 2]);
  });

  test('reports changes', () async {
    final scheduler = FileScheduler({
      'a_test.dart': [0],
    }, expectedMs: (_) => 100);
    final changed = scheduler.changed;
    expect(scheduler.next(1), 0);
    await changed;
    expect(scheduler.isDrained, isTrue);
  });
}
