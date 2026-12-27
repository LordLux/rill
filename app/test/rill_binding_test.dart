/// That a control is switched off is said on Windows, for which Flutter's engine has no word (`rill_binding.dart`,
/// `architecture.md` F74).
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/ui/rill_binding.dart';

/// What reached the engine: the arguments of the latest update of each node, and of the latest custom action.
final sent = <int, Map<Symbol, dynamic>>{};
Map<Symbol, dynamic>? sentAction;

/// Stands in front of the engine and writes down what it is given.
class _Recorder implements SemanticsUpdateBuilder {
  final _engine = SemanticsUpdateBuilder();

  @override
  dynamic noSuchMethod(Invocation call) {
    if (call.memberName == #build) return _engine.build();
    if (call.memberName == #updateNode) {
      sent[call.namedArguments[#id] as int] = call.namedArguments;
      return Function.apply(_engine.updateNode, const [], call.namedArguments);
    }
    sentAction = call.namedArguments;
    return Function.apply(_engine.updateCustomAction, const [], call.namedArguments);
  }
}

mixin _Records on SemanticsBinding {
  @override
  SemanticsUpdateBuilder createSemanticsUpdateBuilder() => _Recorder();
}

/// The test's binding with what `RillBinding` adds, between Flutter and the [_Recorder].
class _Binding extends AutomatedTestWidgetsFlutterBinding with _Records, SwitchedOffIsSaid {}

void main() {
  final binding = _Binding();

  /// What Windows has now of everything on screen that has a name, in the order in which it was made.
  List<String> names(WidgetTester tester) => [
    for (final node in find.semantics.byPredicate((_) => true).evaluate())
      if (sent[node.id]?[#label] case final String label when label.isNotEmpty) '$label${sent[node.id]![#tooltip] == '' ? '' : ' | ${sent[node.id]![#tooltip]}'}',
  ];

  const box = SizedBox(width: 40, height: 40);
  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(MaterialApp(home: Material(child: Column(children: [child]))));

  testWidgets('a button says it while it is switched off, and stops when it can be pressed', (tester) async {
    final semantics = tester.ensureSemantics();
    Widget button(VoidCallback? onPressed) => FilledButton(onPressed: onPressed, child: const Text('Comment'));
    await pump(tester, button(null));
    expect(names(tester), ['Comment, unavailable']);
    await pump(tester, button(() {}));
    expect(names(tester), ['Comment']);
    await pump(tester, button(null));
    expect(names(tester), ['Comment, unavailable']);
    semantics.dispose();
  });

  testWidgets('so does every other kind of control', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(
      tester,
      Column(
        children: [
          const IconButton(onPressed: null, tooltip: 'Back', icon: Icon(Icons.arrow_back)), // its tooltip is its name
          Semantics(container: true, checked: true, enabled: false, label: 'Watch later', child: box),
          Semantics(container: true, toggled: false, enabled: false, label: 'Override Font. Force Style is off', child: box),
          Semantics(container: true, link: true, enabled: false, label: 'Notes', tooltip: 'Opens the browser', child: box),
          Semantics(container: true, slider: true, enabled: false, label: 'Seek', value: '0 seconds', child: box),
        ],
      ),
    );
    expect(names(tester), [
      'Back, unavailable',
      'Watch later, unavailable',
      'Override Font. Force Style is off, unavailable',
      'Notes, unavailable | Opens the browser',
      'Seek, unavailable',
    ]);
    semantics.dispose();
  });

  testWidgets('what only holds something that is switched off does not', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(
      tester,
      Column(
        children: [
          // A comment while its reply is being sent.
          MergeSemantics(child: Column(children: [const Text('Nice video'), Semantics(enabled: false, label: 'Reply', child: box)])),
          // A row that can still be pressed.
          MergeSemantics(child: InkWell(onTap: () {}, child: Semantics(button: true, enabled: false, label: 'Row', child: box))),
          // Nothing is known of it.
          Semantics(container: true, button: true, label: 'Plain', child: box),
        ],
      ),
    );
    expect(names(tester), ['Nice video\nReply', 'Row', 'Plain']);
    semantics.dispose();
  });

  test('a control without any name gets none from it', () {
    final flags = SemanticsFlags(isButton: true, isEnabled: Tristate.isFalse);
    expect(nameForWindows(flags: flags, actions: 0, label: '', tooltip: ''), (label: '', tooltip: ''));
  });

  test('everything else goes on as it came', () {
    // Each value is another than its default: one that was left out would come back as that.
    final all = <Symbol, dynamic>{
      #id: 7,
      #flags: SemanticsFlags(isButton: true, isEnabled: Tristate.isFalse),
      #actions: SemanticsAction.didGainAccessibilityFocus.index,
      #maxValueLength: 1,
      #currentValueLength: 2,
      #textSelectionBase: 3,
      #textSelectionExtent: 4,
      #platformViewId: 5,
      #scrollChildren: 6,
      #scrollIndex: 8,
      #traversalParent: 9,
      #scrollPosition: 10.5,
      #scrollExtentMax: 11.5,
      #scrollExtentMin: 12.5,
      #rect: const Rect.fromLTRB(1, 2, 3, 4),
      #identifier: 'identifier',
      #label: 'label',
      #labelAttributes: <StringAttribute>[SpellOutStringAttribute(range: const TextRange(start: 0, end: 1))],
      #value: 'value',
      #valueAttributes: <StringAttribute>[SpellOutStringAttribute(range: const TextRange(start: 0, end: 2))],
      #increasedValue: 'increased',
      #increasedValueAttributes: <StringAttribute>[SpellOutStringAttribute(range: const TextRange(start: 0, end: 3))],
      #decreasedValue: 'decreased',
      #decreasedValueAttributes: <StringAttribute>[SpellOutStringAttribute(range: const TextRange(start: 0, end: 4))],
      #hint: 'hint',
      #hintAttributes: <StringAttribute>[SpellOutStringAttribute(range: const TextRange(start: 1, end: 2))],
      #tooltip: 'tooltip',
      #textDirection: TextDirection.rtl,
      #transform: Matrix4.translationValues(1, 2, 0).storage,
      #hitTestTransform: Matrix4.translationValues(3, 4, 0).storage,
      #childrenInTraversalOrder: Int32List.fromList([1, 2]),
      #childrenInHitTestOrder: Int32List.fromList([2, 1]),
      #additionalActions: Int32List.fromList([3]),
      #headingLevel: 2,
      #linkUrl: 'https://example.test',
      #role: SemanticsRole.tab,
      #controlsNodes: ['a'],
      #validationResult: SemanticsValidationResult.invalid,
      #hitTestBehavior: SemanticsHitTestBehavior.opaque,
      #inputType: SemanticsInputType.search,
      #locale: const Locale('it'),
      #minValue: '1',
      #maxValue: '9',
    };
    sent.clear();
    final builder = binding.createSemanticsUpdateBuilder();
    Function.apply(builder.updateNode, const [], all);
    builder.updateCustomAction(id: 3, label: 'Open', hint: 'opens it', overrideId: 1);
    builder.build().dispose();
    expect(sent.keys, [7]);
    expect(sent[7], {...all, #label: 'label, unavailable'});
    expect(all, hasLength(43), reason: 'all that Flutter has');
    expect(sentAction, {#id: 3, #label: 'Open', #hint: 'opens it', #overrideId: 1});
  });

  test('the app starts with it', () {
    expect(<RillBinding>[], isA<List<SwitchedOffIsSaid>>()); // a second binding cannot be made here
    expect(File('lib/main.dart').readAsStringSync(), contains('  RillBinding.ensureInitialized();\n'));
  });
}
