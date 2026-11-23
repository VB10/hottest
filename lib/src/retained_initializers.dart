/// What hot reload can't apply: new initializers of variables that already
/// hold a value.
///
/// Hot reload keeps the values of top-level and static variables that were
/// read before the reload. Constants are inlined and do reload.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// The initializers of the top-level and static variables in [source] that
/// are not constants, by name (`name` or `Class.name`).
///
/// Formatting does not change an initializer, comments are left out.
Map<String, String> retainedInitializers(String source) {
  final unit = parseString(content: source, throwIfDiagnostics: false).unit;
  final collector = _Collector();
  unit.accept(collector);
  return collector.initializers;
}

class _Collector extends RecursiveAstVisitor<void> {
  final Map<String, String> initializers = {};

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) => _addAll(node.variables, '');

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (!node.isStatic) {
      return;
    }
    final owner = node.thisOrAncestorOfType<CompilationUnitMember>();
    _addAll(node.fields, '${owner == null ? '' : _nameOf(owner)}.');
  }

  void _addAll(VariableDeclarationList list, String prefix) {
    if (list.isConst) {
      return;
    }
    for (final variable in list.variables) {
      final initializer = variable.initializer;
      if (initializer != null) {
        initializers['$prefix${variable.name.lexeme}'] = initializer.toSource();
      }
    }
  }
}

String _nameOf(CompilationUnitMember owner) {
  if (owner is ClassDeclaration) {
    return owner.namePart.typeName.lexeme;
  }
  if (owner is EnumDeclaration) {
    return owner.namePart.typeName.lexeme;
  }
  if (owner is MixinDeclaration) {
    return owner.name.lexeme;
  }
  if (owner is ExtensionDeclaration) {
    return owner.name?.lexeme ?? 'extension';
  }
  if (owner is ExtensionTypeDeclaration) {
    return owner.namePart.typeName.lexeme;
  }
  return '';
}

/// Names of variables whose initializer differs from [before], which hot
/// reload would not apply.
///
/// Without [before], every initializer may have changed. A new variable
/// gets its initializer on first read and reloads fine.
List<String> changedInitializers({required String? before, required String after}) {
  final now = retainedInitializers(after);
  if (before == null) {
    return now.keys.toList();
  }
  final previous = retainedInitializers(before);
  return [
    for (final MapEntry(key: name, value: initializer) in now.entries)
      if (previous.containsKey(name) && previous[name] != initializer) name,
  ];
}
