import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshagent_agents/meshagent_agents.dart';
import 'package:meshagent_flutter_shadcn/chat/chat.dart';
import 'package:meshagent_flutter_shadcn/chat/dataset_chat_thread.dart';
import 'package:meshagent_flutter_shadcn/chat/tool_argument_search.dart';
import 'package:meshagent_flutter_shadcn/chat/tool_call_status_accumulator.dart';
import 'package:meshagent_flutter_shadcn/chat/tool_call_summary.dart';

class _CountedMap extends MapBase<String, dynamic> {
  _CountedMap(this.valuesByKey, this.onVisit);

  final Map<String, dynamic> valuesByKey;
  final void Function() onVisit;

  @override
  dynamic operator [](Object? key) => valuesByKey[key];
  @override
  void operator []=(String key, dynamic value) => valuesByKey[key] = value;
  @override
  void clear() => valuesByKey.clear();
  @override
  dynamic remove(Object? key) => valuesByKey.remove(key);
  @override
  Iterable<String> get keys sync* {
    for (final key in valuesByKey.keys) {
      onVisit();
      yield key;
    }
  }
}

Map<String, dynamic> _chain(String key, int depth, {Object? leaf, void Function()? onVisit}) {
  Object? value = leaf;
  for (var i = 0; i < depth; i++) {
    value = _CountedMap({key: value}, onVisit ?? () {});
  }
  return value! as Map<String, dynamic>;
}

void main() {
  test('nested preferred arguments are not searched exponentially', () {
    final searches = <String, void Function(Map<String, dynamic>)>{
      'patch': (arguments) => expect(applyPatchTextFromArguments(arguments), isNull),
      'operation': (arguments) => expect(applyPatchPathFromArguments(arguments), isNull),
      'summary': (arguments) => formatToolCallSummary(toolkit: 'openai', tool: 'apply_patch', arguments: arguments),
      'preview': (arguments) =>
          expect(datasetToolCallDiffPreviewBlocksForTesting(toolkit: 'openai', tool: 'apply_patch', arguments: arguments), isEmpty),
    };
    for (final entry in searches.entries) {
      var visits = 0;
      final arguments = _chain(entry.key == 'operation' ? 'operation' : 'patch', 16, onVisit: () => visits++);
      entry.value(arguments);
      expect(visits, lessThan(2000), reason: entry.key);
    }
  });

  test('depth is bounded for preferred, fallback and list children', () {
    for (final key in ['patch', 'input', 'diff', 'other']) {
      expect(applyPatchTextFromArguments(_chain(key, 64, leaf: ' text ')), ' text ');
      expect(applyPatchTextFromArguments(_chain(key, 65, leaf: 'text')), isNull);
      expect(applyPatchTextFromArguments(_chain(key, 10000)), isNull);
    }
    expect(applyPatchPathFromArguments(_chain('operation', 64, leaf: {'path': ' x '})), 'x');
    expect(applyPatchPathFromArguments(_chain('operation', 65, leaf: {'path': 'x'})), isNull);
    expect(applyPatchTextFromArguments({'patch': _chain('patch', 63, leaf: {}), 'input': 'valid'}), 'valid');
    expect(
      applyPatchPathFromArguments({
        'operation': _chain('operation', 63, leaf: {}),
        'fallback': {'path': 'valid'},
      }),
      'valid',
    );
    Object? lists = 'text';
    for (var i = 0; i < 10000; i++) {
      lists = [lists];
    }
    expect(applyPatchTextFromArguments(lists), isNull);
    expect(applyPatchPathFromArguments(lists), isNull);
  });

  test('wide keys and elements consume the shared work budget', () {
    var visits = 0;
    final wide = _CountedMap({for (var i = 0; i < 10000; i++) 'key$i': null, 'late': 'hidden'}, () => visits++);
    expect(applyPatchTextFromArguments(wide), isNull);
    expect(visits, lessThan(5000));
    visits = 0;
    expect(findToolArgumentText(wide, preferredKeys: const ['late'], normalizeKeys: true), isNull);
    expect(visits, lessThan(5000));
    final list = [...List<Object?>.filled(10000, null), 'hidden'];
    expect(applyPatchTextFromArguments(list), isNull);
    expect(
      applyPatchPathFromArguments([
        ...list,
        {'path': 'hidden'},
      ]),
      isNull,
    );
    // Exhaustion does not restart at another sibling and invent a partial match.
    expect(applyPatchTextFromArguments({'patch': list, 'input': 'hidden'}), isNull);
    expect(findToolArgumentText({'patch': list, 'input': 'hidden'}, normalizeKeys: true), isNull);
  });

  test('cycles and shared children cannot multiply traversal work', () {
    final cycle = <String, dynamic>{};
    cycle['patch'] = cycle;
    cycle['operation'] = cycle;
    expect(applyPatchTextFromArguments(cycle), isNull);
    expect(applyPatchPathFromArguments(cycle), isNull);
    final list = <Object?>[];
    list.add(list);
    expect(applyPatchTextFromArguments(list), isNull);
    var visits = 0;
    Object? shared;
    for (var i = 0; i < 30; i++) {
      shared = _CountedMap({'patch': shared, 'input': shared}, () => visits++);
    }
    expect(applyPatchTextFromArguments(shared), isNull);
    expect(visits, lessThan(200));
  });

  test('exact and normalized priority, path and delta precedence remain intact', () {
    final arguments = {'diff': 'diff', ' Input ': 'normalized', 'input': 'input', 'patch': ' patch '};
    expect(applyPatchTextFromArguments(arguments), ' patch ');
    expect(findToolArgumentText(arguments, preferredKeys: const ['patch', 'input'], normalizeKeys: true), 'normalized');
    expect(
      applyPatchTextFromArguments({
        'other': [null, ' fallback '],
      }),
      ' fallback ',
    );
    expect(
      applyPatchPathFromArguments({
        'path': ' direct ',
        'operation': {'path': 'nested'},
      }),
      'direct',
    );
    expect(
      applyPatchPathFromArguments({
        'other': {'path': 'fallback'},
        'operation': {'path': 'nested'},
      }),
      'nested',
    );
    expect(applyPatchPathFromArguments('bare string'), isNull);
    final info = applyPatchStatusInfo(
      arguments: {'path': 'explicit', 'patch': '@@\n-old\n+new'},
      deltaText: '*** Update File: streamed\n@@\n+one\n+two',
    );
    expect(info?.path, 'explicit');
    expect(info?.counts?.added, 2);
    expect(info?.counts?.removed, 0);
  });

  test('status and preview recover after oversized arguments', () {
    final accumulator = LiveToolCallAccumulator();
    final arguments = _chain('patch', 10000);
    expect(accumulator.upsert(itemId: 'one', tool: 'apply_patch', arguments: arguments).text, 'Applying patch');
    expect(datasetToolCallDiffPreviewBlocksForTesting(toolkit: 'openai', tool: 'apply_patch', arguments: arguments), isEmpty);
    const patch = '*** Begin Patch\n*** Update File: good.dart\n@@\n-old\n+new\n*** End Patch';
    expect(accumulator.upsert(itemId: 'one', tool: 'apply_patch', arguments: {'patch': patch}).text, 'Editing good.dart');
    expect(formatToolCallSummary(toolkit: 'openai', tool: 'apply_patch', arguments: {'patch': patch}), 'Edited good.dart (+1 -1)');
    expect(datasetToolCallDiffPreviewBlocksForTesting(toolkit: 'openai', tool: 'apply_patch', arguments: {'patch': patch}), hasLength(1));
  });

  test('typed room lifecycle messages keep status processing responsive', () {
    final store = AgentThreadMessageStatusStore();
    const thread = 'threads/main';
    trackAgentThreadStatusMessageInStore(
      store: store,
      message: AgentMessage.fromJson({
        'type': 'meshagent.agent.thread.status',
        'thread_id': thread,
        'status': 'Working',
        'pending_item_id': 'one',
      }),
    );
    for (final arguments in [
      _chain('patch', 10000),
      <String, dynamic>{
        'operation': {'path': 'safe.dart'},
      },
    ]) {
      trackAgentThreadStatusMessageInStore(
        store: store,
        message: AgentMessage.fromJson({
          'type': 'meshagent.agent.tool_call.started',
          'thread_id': thread,
          'turn_id': 'turn',
          'item_id': 'one',
          'toolkit': 'openai',
          'tool': 'apply_patch',
          'arguments': arguments,
        }),
      );
    }
    expect(resolveChatThreadStatusFromStore(store: store, path: thread).text, 'Editing safe.dart');
  });
}
