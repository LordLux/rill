/// What a screen reader on Windows gets from the semantics tree that a widget test has.
///
/// Flutter's Windows engine leaves an item out when it is nothing in particular (no button, text field, heading, picture,
/// link, checkbox, switch or slider), has nothing under it, and has no label, value or hint. **A tooltip is none of
/// those.** So an `InkWell` under a `Tooltip` is a control that nobody can find: neither its name nor the focus on it is
/// ever reported. Flutter's own `labeledTapTargetGuideline` takes a tooltip for a label, and passes. The engine also puts
/// the tooltip behind the label, so a control that has both says the same thing twice.
///
/// Read in Flutter 3.44.9: `SetRoleFromFlutterUpdate` and `SetStateFromFlutterUpdate` in `accessibility_bridge.cc`,
/// `get_accName` in `ax_platform_node_win.cc`. `architecture.md` F73.
library;

import 'dart:ui' show CheckedState, SemanticsAction, Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// What Windows calls it. The order is the engine's.
String roleOnWindows(SemanticsNode node) {
  final flags = node.getSemanticsData().flagsCollection;
  if (flags.isButton) return 'button';
  if (flags.isTextField && !flags.isReadOnly) return 'text field';
  if (flags.isHeader) return 'heading';
  if (flags.isImage) return 'picture';
  if (flags.isLink) return 'link';
  if (flags.isChecked != CheckedState.none) return flags.isInMutuallyExclusiveGroup ? 'radio button' : 'checkbox';
  if (flags.isToggled != Tristate.none) return 'switch';
  if (flags.isSlider) return 'slider';
  return node.hasChildren && !node.mergeAllDescendantsIntoThisNode ? 'group' : 'text';
}

/// Whether the engine leaves this one out.
bool leftOutOnWindows(SemanticsNode node) {
  final data = node.getSemanticsData();
  return roleOnWindows(node) == 'text' && data.label.isEmpty && data.value.isEmpty && data.hint.isEmpty;
}

/// The name that Windows gives it: the label, then the tooltip.
String nameOnWindows(SemanticsNode node) {
  final data = node.getSemanticsData();
  return [data.label, data.tooltip].where((part) => part.isNotEmpty).join('. ');
}

/// Everything that Windows gets, in reading order. Needs `ensureSemantics`.
List<SemanticsNode> foundOnWindows(WidgetTester tester) => [
  for (final node in _all(tester))
    if (!leftOutOnWindows(node)) node,
];

/// Everything that can be pressed, and everything that a tooltip explains, is there for a screen reader on Windows
/// and has a name.
const AccessibilityGuideline foundOnWindowsGuideline = _FoundOnWindows();

class _FoundOnWindows extends AccessibilityGuideline {
  const _FoundOnWindows();

  @override
  String get description => 'Everything that can be pressed or has a tooltip can be found with a screen reader on Windows';

  @override
  Evaluation evaluate(WidgetTester tester) {
    var result = const Evaluation.pass();
    for (final node in _all(tester)) {
      final data = node.getSemanticsData();
      if (data.flagsCollection.isHidden || data.flagsCollection.isTextField) continue;
      final pressable = data.hasAction(SemanticsAction.tap) || data.hasAction(SemanticsAction.longPress);
      if (!pressable && data.tooltip.isEmpty) continue;
      if (leftOutOnWindows(node)) {
        result += Evaluation.fail('$node: Windows leaves this out: it has no label, and a tooltip is none\n');
      } else if (nameOnWindows(node).isEmpty) {
        result += Evaluation.fail('$node: this has no name\n');
      }
    }
    return result;
  }
}

/// Every item with a place of its own in the tree, in reading order.
Iterable<SemanticsNode> _all(WidgetTester tester) sync* {
  Iterable<SemanticsNode> under(SemanticsNode node) sync* {
    if (node.isInvisible) return;
    yield node;
    if (node.mergeAllDescendantsIntoThisNode) return;
    for (final child in node.debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)) {
      yield* under(child);
    }
  }

  for (final view in tester.binding.renderViews) {
    yield* under(view.owner!.semanticsOwner!.rootSemanticsNode!);
  }
}
