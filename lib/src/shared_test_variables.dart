/// Finds variables the tests of one file share through closures.
///
/// A variable declared in `main()` or a `group()` body lives as long as the
/// file's tests. When `setUpAll` or a test assigns or changes it and nothing
/// resets it in `setUp`, `tearDown` or `addTearDown`, a later test sees what
/// an earlier one left. Such a test passes alone and fails after others, or
/// the other way round.
///
/// The analysis is syntactic: it reads one file and knows no types, so it
/// recognizes test callbacks by position, not by declaration.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

/// A variable that leaks from one test of a file into the next.
class SharedTestVariable {
  const SharedTestVariable({
    required this.path,
    required this.name,
    required this.declarationLine,
    required this.reason,
    required this.line,
  });

  final String path;
  final String name;
  final int declarationLine;
  final SharedTestVariableReason reason;

  /// Where the variable is assigned or changed.
  final int line;

  String get description {
    return switch (reason) {
      SharedTestVariableReason.assignedInSetUpAll =>
        '$name is assigned in setUpAll (line $line), every test of the group shares it',
      SharedTestVariableReason.assignedInTest =>
        '$name is assigned in a test (line $line) and never reset, the next test sees the value',
      SharedTestVariableReason.mutatedWithoutReset =>
        '$name is created once and changed by a test or setUp (line $line), the change stays for the next test',
    };
  }

  @override
  String toString() => '$path:$declarationLine $description';
}

enum SharedTestVariableReason { assignedInSetUpAll, assignedInTest, mutatedWithoutReset }

/// Finds the [SharedTestVariable]s in the `main()` of a test file.
///
/// [path] only names the file in the results.
/// Throws a [FormatException] when [source] does not parse.
List<SharedTestVariable> findSharedTestVariables(String source, {required String path}) {
  final result = parseString(content: source, path: path, throwIfDiagnostics: false);
  if (result.errors.isNotEmpty) {
    throw FormatException('$path does not parse: ${result.errors.first.message}');
  }
  final main = result.unit.declarations.whereType<FunctionDeclaration>().where((it) => it.name.lexeme == 'main');
  if (main.isEmpty) {
    return const [];
  }
  final scanner = _Scanner(path, result.lineInfo);
  scanner.scanBody(main.first.functionExpression.body, const {});
  return scanner.findings()..sort((a, b) => a.declarationLine.compareTo(b.declarationLine));
}

/// Why the tests of a file belong in one worker, null when each can run in
/// any worker.
///
/// A `setUpAll` whose work is taken down again, by a `tearDownAll` or an
/// `addTearDown`, holds a resource: a database, a server, a process. Split
/// over workers every worker starts one of its own, on the same port or the
/// same files.
///
/// A `setUpAll` nothing takes down could as well be code in `main()`, which
/// runs in every worker anyway, so its tests run wherever a worker is free.
/// What running it again costs is the scheduler's business.
///
/// An object `main()` creates that the tests change keeps the file together
/// too, as a test may rely on what the tests before it did to it.
///
/// A variable a test assigns itself is no reason, like a server each test
/// starts and `tearDown` closes.
SharedSetUp? findSharedSetUp(String source, {required String path}) {
  final result = parseString(content: source, path: path, throwIfDiagnostics: false);
  final main = result.unit.declarations.whereType<FunctionDeclaration>().where((it) => it.name.lexeme == 'main');
  if (result.errors.isNotEmpty || main.isEmpty) {
    return null;
  }
  final scanner = _Scanner(path, result.lineInfo);
  scanner.scanBody(main.first.functionExpression.body, const {});
  final setUpAllLine = scanner.setUpAllLine;
  if (setUpAllLine != null && scanner.hasTearDownAll) {
    return SharedSetUp(path: path, line: setUpAllLine, description: 'setUpAll with a tear down');
  }
  final changed = scanner.findings().where((it) => it.reason == SharedTestVariableReason.mutatedWithoutReset);
  if (changed.isEmpty) {
    return null;
  }
  final variable = changed.reduce((a, b) => a.declarationLine <= b.declarationLine ? a : b);
  return SharedSetUp(
    path: path,
    line: variable.declarationLine,
    description: '${variable.name} is created once and changed by the tests',
  );
}

/// What the tests of a file share, see [findSharedSetUp].
class SharedSetUp {
  const SharedSetUp({required this.path, required this.line, required this.description});

  final String path;
  final int line;
  final String description;

  @override
  String toString() => '$path:$line $description';
}

/// What a callback of a test file is for, by the function it is passed to.
enum _Role {
  /// `setUp`, `tearDown` and `addTearDown` run around every test, so what
  /// they assign is fresh for each test.
  reset,
  setUpAll,

  /// `tearDownAll` runs after the last test, nothing sees what it does.
  ignored,
  test,
}

_Role _roleOf(String function) {
  return switch (function) {
    'setUp' || 'tearDown' || 'addTearDown' => _Role.reset,
    'setUpAll' => _Role.setUpAll,
    'tearDownAll' => _Role.ignored,
    // test, testWidgets and any other wrapper.
    _ => _Role.test,
  };
}

const Set<String> _mutatingMethods = {
  'add',
  'addAll',
  'addEntries',
  'clear',
  'insert',
  'insertAll',
  'putIfAbsent',
  'remove',
  'removeAt',
  'removeLast',
  'removeRange',
  'removeWhere',
  'retainWhere',
  'setAll',
  'setRange',
  'shuffle',
  'sort',
  'update',
  'updateAll',
};

class _Variable {
  _Variable(this.name, this.line);

  final String name;
  final int line;
  int? assignedInSetUpAll;
  int? assignedInTest;
  int? mutated;
  bool reset = false;
}

class _Scanner {
  _Scanner(this._path, this._lineInfo);

  final String _path;
  final LineInfo _lineInfo;
  final List<_Variable> _variables = [];

  /// The first `setUpAll` of the file.
  int? setUpAllLine;

  /// Whether something takes down what a `setUpAll` set up: a `tearDownAll`,
  /// or an `addTearDown` in a `setUpAll`.
  bool hasTearDownAll = false;

  int _line(AstNode node) => _lineInfo.getLocation(node.offset).lineNumber;

  /// Scans the body of `main()` or of a `group()` callback.
  void scanBody(FunctionBody body, Map<String, _Variable> outer) {
    final visible = {...outer};
    switch (body) {
      case BlockFunctionBody(:final block):
        _scanStatements(block.statements, visible);
      case ExpressionFunctionBody(:final expression):
        _scanExpression(expression, visible);
      case EmptyFunctionBody() || NativeFunctionBody():
        break;
    }
  }

  void _scanStatements(Iterable<Statement> statements, Map<String, _Variable> visible) {
    for (final statement in statements) {
      _scanStatement(statement, visible);
    }
  }

  void _scanStatement(Statement statement, Map<String, _Variable> visible) {
    switch (statement) {
      case VariableDeclarationStatement(:final variables):
        for (final variable in variables.variables) {
          final declared = _Variable(variable.name.lexeme, _line(variable));
          _variables.add(declared);
          visible[declared.name] = declared;
        }
      case ExpressionStatement(:final expression):
        _scanExpression(expression, visible);
      // shortcut: tests declared in loops and ifs see the variables of the
      // enclosing body, not the loop variable; enough to find the leaks.
      case Block(:final statements):
        _scanStatements(statements, {...visible});
      case ForStatement(:final body) || WhileStatement(:final body) || DoStatement(:final body):
        _scanStatement(body, {...visible});
      case IfStatement(:final thenStatement, :final elseStatement):
        _scanStatement(thenStatement, {...visible});
        if (elseStatement != null) {
          _scanStatement(elseStatement, {...visible});
        }
      default:
        break;
    }
  }

  void _scanExpression(Expression expression, Map<String, _Variable> visible) {
    if (expression is! MethodInvocation) {
      return;
    }
    final function = expression.methodName.name;
    final arguments = expression.argumentList.arguments.map((it) => it.argumentExpression);
    if (function == 'group') {
      for (final callback in arguments.whereType<FunctionExpression>()) {
        scanBody(callback.body, visible);
      }
      return;
    }
    if (function == 'setUpAll') {
      setUpAllLine ??= _line(expression);
      // shortcut: by the text of the callback, a tear down registered in a
      // function it calls is not seen.
      if (expression.argumentList.toSource().contains('addTearDown(')) {
        hasTearDownAll = true;
      }
    }
    if (function == 'tearDownAll') {
      hasTearDownAll = true;
    }
    // All arguments, so a tear-off like tearDown(events.clear) counts too.
    final isTearDown = function == 'tearDown' || function == 'addTearDown';
    final usages = _Usages(this, visible, _roleOf(function), isTearDown: isTearDown);
    for (final argument in arguments) {
      argument.accept(usages);
    }
  }

  List<SharedTestVariable> findings() {
    SharedTestVariable finding(_Variable variable, SharedTestVariableReason reason, int line) {
      return SharedTestVariable(
        path: _path,
        name: variable.name,
        declarationLine: variable.line,
        reason: reason,
        line: line,
      );
    }

    SharedTestVariable? findingOf(_Variable variable) {
      if (variable.reset) {
        return null;
      }
      final assignedInSetUpAll = variable.assignedInSetUpAll;
      if (assignedInSetUpAll != null) {
        return finding(variable, SharedTestVariableReason.assignedInSetUpAll, assignedInSetUpAll);
      }
      final assignedInTest = variable.assignedInTest;
      if (assignedInTest != null) {
        return finding(variable, SharedTestVariableReason.assignedInTest, assignedInTest);
      }
      final mutated = variable.mutated;
      if (mutated != null) {
        return finding(variable, SharedTestVariableReason.mutatedWithoutReset, mutated);
      }
      return null;
    }

    return _variables.map(findingOf).nonNulls.toList();
  }
}

/// Records how one callback uses the variables declared around it.
class _Usages extends RecursiveAstVisitor<void> {
  _Usages(this._scanner, Map<String, _Variable> visible, this._role, {required this._isTearDown}) : _visible = visible;

  final _Scanner _scanner;
  final _Role _role;

  /// A tear down that changes a shared object undoes what the test did.
  final bool _isTearDown;
  Map<String, _Variable> _visible;

  _Variable? _variable(Expression? expression) {
    return expression is SimpleIdentifier ? _visible[expression.name] : null;
  }

  void _assigned(_Variable variable, AstNode at) {
    final line = _scanner._line(at);
    switch (_role) {
      case _Role.reset:
        variable.reset = true;
      case _Role.setUpAll:
        variable.assignedInSetUpAll ??= line;
      case _Role.test:
        variable.assignedInTest ??= line;
      case _Role.ignored:
        break;
    }
  }

  void _mutated(_Variable variable, AstNode at, {required String method}) {
    switch (_role) {
      case _Role.reset when method == 'clear':
        variable.reset = true;
      case _Role.reset when _isTearDown:
        break;
      case _Role.reset || _Role.setUpAll || _Role.test:
        variable.mutated ??= _scanner._line(at);
      case _Role.ignored:
        break;
    }
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // A parameter or local with the same name hides the shared variable.
    final shadowed = _DeclaredNames.of(node);
    final outer = _visible;
    _visible = {
      for (final entry in outer.entries)
        if (!shadowed.contains(entry.key)) entry.key: entry.value,
    };
    super.visitFunctionExpression(node);
    _visible = outer;
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final left = node.leftHandSide;
    final assigned = _variable(left);
    final changed = _variable(_targetOf(left));
    if (assigned != null) {
      _assigned(assigned, node);
    } else if (changed != null) {
      _mutated(changed, node, method: '[]=');
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    // A tear-off like addTearDown(events.clear) clears without a call.
    final variable = _variable(node.prefix);
    final isClearTearOff = _role == _Role.reset && node.identifier.name == 'clear';
    if (variable != null && isClearTearOff) {
      variable.reset = true;
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    final variable = _variable(node.operand);
    if (variable != null) {
      _assigned(variable, node);
    }
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    final isIncrement = node.operator.type == TokenType.PLUS_PLUS || node.operator.type == TokenType.MINUS_MINUS;
    final variable = _variable(node.operand);
    if (variable != null && isIncrement) {
      _assigned(variable, node);
    }
    super.visitPrefixExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final method = node.methodName.name;
    final variable = _variable(node.realTarget);
    if (variable != null && _mutatingMethods.contains(method) && !_isValueUsed(node)) {
      _mutated(variable, node, method: method);
    }
    // Registered inside a test, but runs after it like tearDown.
    final isTearDown = method == 'addTearDown' && node.target == null;
    if (isTearDown) {
      node.argumentList.accept(_Usages(_scanner, _visible, _Role.reset, isTearDown: true));
      return;
    }
    super.visitMethodInvocation(node);
  }
}

/// Whether the result of [call] goes somewhere, like `time.add(duration)` of
/// an immutable value, which returns a new one. A call that changes its
/// target stands alone.
bool _isValueUsed(MethodInvocation call) {
  final parent = call.parent;
  return parent is ArgumentList ||
      (parent is Argument && parent is! Expression) ||
      parent is VariableDeclaration ||
      (parent is AssignmentExpression && parent.rightHandSide == call);
}

/// The object an assignment like `list[0] = x` or `user.name = x` changes.
Expression? _targetOf(Expression expression) {
  return switch (expression) {
    IndexExpression() => expression.realTarget,
    PropertyAccess() => expression.realTarget,
    PrefixedIdentifier(:final prefix) => prefix,
    _ => null,
  };
}

/// Names a function declares itself: parameters and locals.
class _DeclaredNames extends RecursiveAstVisitor<void> {
  final Set<String> names = {};

  static Set<String> of(FunctionExpression function) {
    final visitor = _DeclaredNames();
    for (final parameter in function.parameters?.parameters ?? <FormalParameter>[]) {
      final name = parameter.name;
      if (name != null) {
        visitor.names.add(name.lexeme);
      }
    }
    function.body.accept(visitor);
    return visitor.names;
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    names.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    names.add(node.name.lexeme);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // Locals of nested closures only hide the variable inside them, which
    // visitFunctionExpression of _Usages handles when it gets there.
  }
}
