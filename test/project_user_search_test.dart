import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshagent/meshagent.dart';
import 'package:meshagent_flutter_shadcn/forms/multi_select_autocomplete.dart';
import 'package:meshagent_flutter_shadcn/forms/select_users.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

const alice = {'id': 'u1', 'first_name': 'Alice', 'last_name': 'Nguyen', 'email': 'staff+demo@example.test'};
const bob = {'id': 'u2', 'first_name': 'Bob', 'last_name': 'Jones', 'email': 'bob@example.test'};
const aliceLabel = 'Alice Nguyen';
const bobLabel = 'Bob Jones';

http.Response members(List<Map<String, String>> rows, {String? next}) => http.Response(
  jsonEncode({
    'users': [
      for (final row in rows) {'user': row},
    ],
    'continuation_token': ?next,
  }),
  200,
);

Widget picker(
  Future<http.Response> Function(http.Request) handle, {
  Set<SelectSubjectType> types = const {SelectSubjectType.user},
  ValueChanged<List<AccessSubject>>? onChanged,
  VoidCallback? onSubmitted,
  TextEditingController? textController,
  String projectId = 'p',
}) {
  return ShadApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: 450,
          child: SelectSubjects(
            projectId: projectId,
            client: Meshagent(baseUrl: 'http://example.test', token: 'test', client: MockClient(handle)),
            allowedTypes: types,
            allowNewUserEmail: true,
            onChanged: onChanged ?? (_) {},
            onSubmitted: onSubmitted,
            textController: textController,
          ),
        ),
      ),
    ),
  );
}

void main() {
  final input = find.byType(EditableText);

  testWidgets('an empty submission ignores the only suggestion and tapping it waits for Done', (tester) async {
    List<AccessSubject> selected = [];
    final submissions = <String?>[];
    await tester.pumpWidget(
      picker(
        (_) async => members([alice]),
        onChanged: (items) => selected = items,
        onSubmitted: () => submissions.add(selected.firstOrNull?.id),
      ),
    );
    await tester.tap(input);
    await tester.pumpAndSettle();
    expect(find.text(aliceLabel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(submissions, [null]);

    await tester.enterText(input, 'ali');
    await tester.pumpAndSettle();
    await tester.tap(find.text(aliceLabel));
    await tester.pumpAndSettle();
    expect(selected.single.id, 'u1');
    expect(submissions, [null]);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(submissions, [null, 'u1']);
  });

  testWidgets('Enter commits the keyboard selection before submitting', (tester) async {
    List<AccessSubject> selected = [];
    final submissions = <String>[];
    await tester.pumpWidget(
      picker(
        (_) async => members([alice, bob]),
        onChanged: (items) => selected = items,
        onSubmitted: () => submissions.add(selected.single.id),
      ),
    );
    await tester.tap(input);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(submissions, ['u2']);
  });

  testWidgets('a space after the first name stays in the field', (tester) async {
    await tester.pumpWidget(picker((_) async => members([alice])));
    await tester.enterText(input, 'Alice ');
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(input).controller.text, 'Alice ');
    expect(find.text(aliceLabel), findsOneWidget);
  });

  testWidgets('a complete first page filters locally by first, last, full name and partial email', (tester) async {
    final requests = <Uri>[];
    await tester.pumpWidget(
      picker((request) async {
        requests.add(request.url);
        return members([alice, bob]);
      }),
    );
    await tester.tap(input);
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(requests.single.queryParameters['include_roles'], 'false');
    for (final query in ['ali', 'NGUY', 'ali   ngu', 'Nguyen Alice', 'staff+d', 'demo@ex']) {
      await tester.enterText(input, query);
      await tester.pump();
      expect(find.text(aliceLabel), findsOneWidget, reason: query);
      expect(find.text(bobLabel), findsNothing);
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(requests, hasLength(1));
  });

  testWidgets('slow and failed secondary sources do not block a selectable user', (tester) async {
    final slow = Completer<http.Response>();
    List<AccessSubject> selected = [];
    await tester.pumpWidget(
      picker(
        (request) async {
          if (request.url.path.endsWith('/groups')) return slow.future;
          if (request.url.path.endsWith('/service-accounts')) return http.Response('forbidden', 403);
          return members([alice]);
        },
        types: const {SelectSubjectType.user, SelectSubjectType.group, SelectSubjectType.serviceAccount},
        onChanged: (items) => selected = items,
      ),
    );
    await tester.enterText(input, 'ali');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.text(aliceLabel), findsOneWidget);
    await tester.tap(find.text(aliceLabel));
    await tester.pumpAndSettle();
    expect(selected.single.id, 'u1');
    slow.complete(http.Response('{"groups":[]}', 200));
    await tester.pumpAndSettle();
    expect(find.text(aliceLabel), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a partial first page uses a filtered lookup for users on later pages', (tester) async {
    final filters = <String?>[];
    await tester.pumpWidget(
      picker((request) async {
        final filter = request.url.queryParameters['filter'];
        filters.add(filter);
        return filter == 'jones' ? members([bob]) : members([alice], next: 'next');
      }),
    );
    await tester.tap(input);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'jones');
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    expect(filters, [null, 'jones']);
    expect(find.text(bobLabel), findsOneWidget);
  });

  testWidgets('a response arriving during the next debounce can never be submitted', (tester) async {
    final first = Completer<List<String>>();
    final selected = <String>[];
    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: MultiSelectAutocomplete(search: (query) async => query == 'ali' ? first.future : ['bob'], onChanged: selected.addAll),
          ),
        ),
      ),
    );
    await tester.enterText(input, 'ali');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(input, 'bo');
    first.complete(['alice']);
    await tester.pump();
    expect(find.text('alice'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected, isNot(contains('alice')));
    expect(find.text('bob'), findsNothing);
  });

  testWidgets('an exact address resolves before a slow directory and is shared with Enter', (tester) async {
    final slow = Completer<http.Response>();
    final resolve = Completer<http.Response>();
    final requests = <Uri>[];
    final selections = <AccessSubject>[];
    await tester.pumpWidget(
      picker((request) async {
        requests.add(request.url);
        return request.url.path.endsWith('subjects:resolve') ? resolve.future : slow.future;
      }, onChanged: selections.addAll),
    );
    await tester.enterText(input, 'staff+demo@example.test');
    await tester.pump(const Duration(milliseconds: 125));
    await tester.pump();
    expect(find.text('Searching…'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    resolve.complete(http.Response(jsonEncode({'type': 'user', ...alice}), 200));
    await tester.pumpAndSettle();
    expect(selections.single.id, 'u1');
    final resolves = requests.where((url) => url.path.endsWith('subjects:resolve'));
    expect(resolves.single.queryParameters['email'], 'staff+demo@example.test');
    slow.complete(members([alice]));
    await tester.pumpAndSettle();
    expect(find.text(aliceLabel), findsNothing);
  });

  testWidgets('an unresolved complete address is offered only after a not found response', (tester) async {
    var lookups = 0;
    final selections = <AccessSubject>[];
    await tester.pumpWidget(
      picker((request) async {
        if (request.url.path.endsWith('/users')) return members([]);
        return http.Response('', ++lookups == 1 ? 503 : 404);
      }, onChanged: selections.addAll),
    );
    await tester.enterText(input, 'invite@example.test');
    await tester.pumpAndSettle(const Duration(milliseconds: 150));
    expect(find.text('Search failed'), findsOneWidget);
    expect(find.text('Invite'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle(const Duration(milliseconds: 150));
    expect(find.text('Invite'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(lookups, 2);
    expect(selections.single.email, 'invite@example.test');
    expect(selections.single.id, isEmpty);
  });

  testWidgets('searches time out, retry and recover without treating timeouts as no matches', (tester) async {
    final slow = Completer<http.Response>();
    var requests = 0;
    await tester.pumpWidget(picker((_) async => ++requests == 1 ? slow.future : members([])));
    await tester.enterText(input, 'absent');
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('Search failed'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle(const Duration(milliseconds: 150));
    expect(find.text('No matches'), findsOneWidget);
    slow.complete(members([alice]));
    await tester.pumpAndSettle();
    expect(find.text(aliceLabel), findsNothing);
  });

  testWidgets('changes to the text selection do not postpone or repeat network requests', (tester) async {
    final ctrl = TextEditingController();
    addTearDown(ctrl.dispose);
    final filters = <String?>[];
    await tester.pumpWidget(
      picker((request) async {
        filters.add(request.url.queryParameters['filter']);
        return members([alice], next: 'more');
      }, textController: ctrl),
    );
    await tester.enterText(input, 'a');
    await tester.pump(const Duration(milliseconds: 55));
    await tester.enterText(input, 'ali');
    await tester.pump(const Duration(milliseconds: 95));
    ctrl.selection = const TextSelection.collapsed(offset: 1);
    await tester.pump(const Duration(milliseconds: 35));
    expect(filters.whereType<String>(), ['ali']);
    ctrl.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump(const Duration(seconds: 1));
    expect(filters.whereType<String>(), ['ali']);
  });

  for (final action in ['escape', 'clear', 'blur']) {
    testWidgets('a late result cannot reopen after $action', (tester) async {
      final pending = Completer<http.Response>();
      await tester.pumpWidget(picker((_) async => pending.future));
      await tester.enterText(input, 'alice');
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(find.text('Searching…'), findsOneWidget);
      switch (action) {
        case 'escape':
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        case 'clear':
          await tester.enterText(input, '');
        case 'blur':
          tester.widget<EditableText>(input).focusNode.unfocus();
      }
      await tester.pump();
      pending.complete(members([alice]));
      await tester.pumpAndSettle();
      expect(find.text(aliceLabel), findsNothing);
      expect(find.text('Searching…'), findsNothing);
    });
  }

  testWidgets('old project data cannot populate a new project picker', (tester) async {
    final old = Completer<http.Response>();
    await tester.pumpWidget(picker((_) async => old.future));
    await tester.enterText(input, 'ali');
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpWidget(picker((_) async => members([bob]), projectId: 'other'));
    await tester.enterText(input, 'bob');
    await tester.pumpAndSettle(const Duration(milliseconds: 150));
    old.complete(members([alice]));
    await tester.pumpAndSettle();
    expect(find.text(bobLabel), findsOneWidget);
    await tester.enterText(input, 'ali');
    await tester.pumpAndSettle(const Duration(milliseconds: 150));
    expect(find.text(aliceLabel), findsNothing);
  });

  testWidgets('changing input during email verification prevents stale selection and submission', (tester) async {
    final pending = Completer<http.Response>();
    final selections = <AccessSubject>[];
    await tester.pumpWidget(
      picker(
        (request) async => request.url.path.endsWith('/users') ? members([bob]) : pending.future,
        onChanged: selections.addAll,
        onSubmitted: () => fail('The address changed during verification.'),
      ),
    );
    await tester.enterText(input, 'staff+demo@example.test');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.enterText(input, 'bob');
    pending.complete(http.Response(jsonEncode({'type': 'user', ...alice}), 200));
    await tester.pumpAndSettle(const Duration(milliseconds: 150));
    expect(selections, isEmpty);
    expect(tester.widget<EditableText>(input).controller.text, 'bob');
    expect(find.text(bobLabel), findsOneWidget);
  });

  testWidgets('typing while opening a project reuses the in-flight first page', (tester) async {
    final page = Completer<http.Response>();
    final requests = <Uri>[];
    await tester.pumpWidget(
      picker((request) async {
        requests.add(request.url);
        return page.future;
      }),
    );
    await tester.tap(input);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    for (final prefix in ['a', 'al', 'ali']) {
      await tester.enterText(input, prefix);
      await tester.pump(const Duration(milliseconds: 180));
    }
    page.complete(members([alice, bob]));
    await tester.pumpAndSettle();
    expect(find.text(aliceLabel), findsOneWidget);
    expect(find.text(bobLabel), findsNothing);
    expect(requests, hasLength(1));
    expect(requests.first.queryParameters['filter'], isNull);
  });

  testWidgets('a late incomplete first page only triggers a fallback for the latest query', (tester) async {
    final page = Completer<http.Response>();
    final queries = <String?>[];
    await tester.pumpWidget(
      picker((request) async {
        final filter = request.url.queryParameters['filter'];
        queries.add(filter);
        return filter == null ? page.future : members([alice]);
      }),
    );
    await tester.tap(input);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    for (final prefix in ['a', 'al', 'ali']) {
      await tester.enterText(input, prefix);
      await tester.pump(const Duration(milliseconds: 180));
    }
    page.complete(members([bob], next: 'next'));
    await tester.pumpAndSettle();
    expect(find.text(aliceLabel), findsOneWidget);
    expect(queries, [null, 'ali']);
  });

  testWidgets('Enter during a name lookup cannot accidentally grant access to all project users', (tester) async {
    final membersReady = Completer<http.Response>();
    final selected = <AccessSubject>[];
    await tester.pumpWidget(
      picker((_) => membersReady.future, types: const {SelectSubjectType.user, SelectSubjectType.projectUsers}, onChanged: selected.addAll),
    );
    await tester.enterText(input, 'al');
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(find.text('All project users'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(selected, isEmpty);
    membersReady.complete(members([alice]));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected.single.id, 'u1');
  });

  testWidgets('late email validation cannot restore a removed chip', (tester) async {
    final pending = Completer<http.Response>();
    List<AccessSubject> chosen = [];
    await tester.pumpWidget(
      picker((request) async {
        if (request.url.path.endsWith('/users')) return members([alice]);
        return pending.future;
      }, onChanged: (items) => chosen = items),
    );
    await tester.tap(input);
    await tester.pumpAndSettle();
    await tester.tap(find.text(aliceLabel));
    await tester.pumpAndSettle();
    expect(chosen.single.id, 'u1');
    await tester.enterText(input, 'bob@example.test');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.tap(find.byIcon(LucideIcons.x));
    await tester.pump();
    expect(chosen, isEmpty);
    pending.complete(http.Response(jsonEncode({'type': 'user', ...bob}), 200));
    await tester.pumpAndSettle();
    expect(chosen.single.id, 'u2');
  });
}
