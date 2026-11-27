# Example

Run all tests of a Flutter or Dart project with hottest:

```bash
dart pub global activate hottest
cd my_flutter_app
hottest
```

Rerun the tests whose name contains a text on every save:

```bash
hottest --watch --name="checkout"
```

On CI, cache `~/.cache/hottest` keyed by the lockfile and write a JUnit report:

```yaml
- uses: actions/cache@v4
  with:
    path: ~/.cache/hottest
    key: hottest-${{ runner.os }}-${{ hashFiles('pubspec.lock') }}
    restore-keys: hottest-${{ runner.os }}-
- run: dart pub global activate hottest
- run: hottest --file-reporter=junit:build/reports/tests.xml
```
