import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/semantics.dart' show SemanticsBinding;
import 'package:flutter/widgets.dart';

/// The app's binding, there for one thing that Flutter leaves out on Windows: that a control is switched off.
///
/// The engine drops it (`accessibility_bridge.cc` in 3.44.9 never looks at it), so a screen reader says a grey button
/// like any other, and a press does nothing. Every update passes here on its way to the engine, and the name of such a
/// control says it (`architecture.md` F74).
///
/// **When Flutter is updated:** an engine that passes it on would say it twice, and this can go.
class RillBinding extends WidgetsFlutterBinding with SwitchedOffIsSaid {
  static RillBinding? _instance;

  /// Instead of `WidgetsFlutterBinding.ensureInitialized`, which gives back whichever binding came first.
  static WidgetsBinding ensureInitialized() {
    _instance ??= RillBinding();
    return WidgetsBinding.instance;
  }
}

/// What [RillBinding] does, apart from it, so that a test binding can do the same.
mixin SwitchedOffIsSaid on SemanticsBinding {
  @override
  SemanticsUpdateBuilder createSemanticsUpdateBuilder() => _SaysSwitchedOff(super.createSemanticsUpdateBuilder());
}

/// The label and the tooltip that Windows gets, for what Flutter has. It puts the two together as the name.
///
/// "unavailable" comes behind the label, and only the label: a change in it is announced, one in the tooltip is not.
/// A reason that the name already gives ("Sign in to rate videos") stays before it.
({String label, String tooltip}) nameForWindows({
  required SemanticsFlags flags,
  required int actions,
  required String label,
  required String tooltip,
}) {
  final said = label.isEmpty ? tooltip : label;
  if (said.isEmpty || !_isSwitchedOff(flags, actions)) return (label: label, tooltip: tooltip);
  return (label: '$said, unavailable', tooltip: label.isEmpty ? '' : tooltip);
}

/// Both halves count. What stands together can be one item for a screen reader, which is off as soon as anything in it
/// is: while a reply is being sent, the whole comment would be "unavailable" (no control), or a row that can still be
/// pressed (an action).
///
/// Never by the missing action alone: Flutter takes them all away while a page comes or goes.
bool _isSwitchedOff(SemanticsFlags flags, int actions) {
  final isControl =
      flags.isButton || flags.isLink || flags.isSlider || flags.isChecked != CheckedState.none || flags.isToggled != Tristate.none;
  return isControl && flags.isEnabled == Tristate.isFalse && actions & _presses == 0;
}

final int _presses =
    SemanticsAction.tap.index | SemanticsAction.longPress.index | SemanticsAction.increase.index | SemanticsAction.decrease.index;

/// Hands every update on as it is, but for [nameForWindows].
///
/// Some of the parameters have a default, so leaving one out of the call would compile and be lost without a word.
class _SaysSwitchedOff implements SemanticsUpdateBuilder {
  _SaysSwitchedOff(this._engine);

  final SemanticsUpdateBuilder _engine;

  @override
  void updateNode({
    required int id,
    required SemanticsFlags flags,
    required int actions,
    required int maxValueLength,
    required int currentValueLength,
    required int textSelectionBase,
    required int textSelectionExtent,
    required int platformViewId,
    required int scrollChildren,
    required int scrollIndex,
    required int traversalParent,
    required double scrollPosition,
    required double scrollExtentMax,
    required double scrollExtentMin,
    required Rect rect,
    required String identifier,
    required String label,
    required List<StringAttribute> labelAttributes,
    required String value,
    required List<StringAttribute> valueAttributes,
    required String increasedValue,
    required List<StringAttribute> increasedValueAttributes,
    required String decreasedValue,
    required List<StringAttribute> decreasedValueAttributes,
    required String hint,
    required List<StringAttribute> hintAttributes,
    required String tooltip,
    required TextDirection? textDirection,
    required Float64List transform,
    required Float64List hitTestTransform,
    required Int32List childrenInTraversalOrder,
    required Int32List childrenInHitTestOrder,
    required Int32List additionalActions,
    int headingLevel = 0,
    String linkUrl = '',
    SemanticsRole role = SemanticsRole.none,
    required List<String>? controlsNodes,
    SemanticsValidationResult validationResult = SemanticsValidationResult.none,
    SemanticsHitTestBehavior hitTestBehavior = SemanticsHitTestBehavior.defer,
    required SemanticsInputType inputType,
    required Locale? locale,
    required String minValue,
    required String maxValue,
  }) {
    final name = nameForWindows(flags: flags, actions: actions, label: label, tooltip: tooltip);
    _engine.updateNode(
      id: id,
      flags: flags,
      actions: actions,
      maxValueLength: maxValueLength,
      currentValueLength: currentValueLength,
      textSelectionBase: textSelectionBase,
      textSelectionExtent: textSelectionExtent,
      platformViewId: platformViewId,
      scrollChildren: scrollChildren,
      scrollIndex: scrollIndex,
      traversalParent: traversalParent,
      scrollPosition: scrollPosition,
      scrollExtentMax: scrollExtentMax,
      scrollExtentMin: scrollExtentMin,
      rect: rect,
      identifier: identifier,
      label: name.label,
      labelAttributes: labelAttributes,
      value: value,
      valueAttributes: valueAttributes,
      increasedValue: increasedValue,
      increasedValueAttributes: increasedValueAttributes,
      decreasedValue: decreasedValue,
      decreasedValueAttributes: decreasedValueAttributes,
      hint: hint,
      hintAttributes: hintAttributes,
      tooltip: name.tooltip,
      textDirection: textDirection,
      transform: transform,
      hitTestTransform: hitTestTransform,
      childrenInTraversalOrder: childrenInTraversalOrder,
      childrenInHitTestOrder: childrenInHitTestOrder,
      additionalActions: additionalActions,
      headingLevel: headingLevel,
      linkUrl: linkUrl,
      role: role,
      controlsNodes: controlsNodes,
      validationResult: validationResult,
      hitTestBehavior: hitTestBehavior,
      inputType: inputType,
      locale: locale,
      minValue: minValue,
      maxValue: maxValue,
    );
  }

  @override
  void updateCustomAction({required int id, String? label, String? hint, int overrideId = -1}) =>
      _engine.updateCustomAction(id: id, label: label, hint: hint, overrideId: overrideId);

  @override
  SemanticsUpdate build() => _engine.build();
}
