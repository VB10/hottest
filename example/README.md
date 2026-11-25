# Example

Run all tests of a Flutter or Dart project with shuttle:

```bash
dart pub global activate shuttle
cd my_flutter_app
shuttle
```

Rerun the tests whose name contains a text on every save:

```bash
shuttle --watch --name="checkout"
```

On CI, cache `~/.cache/shuttle` keyed by the lockfile and write a JUnit report:

```yaml
- uses: actions/cache@v4
  with:
    path: ~/.cache/shuttle
    key: shuttle-${{ runner.os }}-${{ hashFiles('pubspec.lock') }}
    restore-keys: shuttle-${{ runner.os }}-
- run: dart pub global activate shuttle
- run: shuttle --file-reporter=junit:build/reports/tests.xml
```
