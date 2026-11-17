import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshagent/meshagent.dart';
import 'package:meshagent_flutter_shadcn/forms/multi_select_autocomplete.dart';
import 'package:meshagent_flutter_shadcn/forms/select_users.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'dart:convert';

void main() {
  for (final inventory in [false, true]) {
    testWidgets('service-account search uses ${inventory ? 'full paginated inventory' : 'default visibility'}', (tester) async {
      final queries = <Map<String, String>>[];
      final client = Meshagent(
        baseUrl: 'http://example.test',
        token: 'test-token',
        client: MockClient((request) async {
          expect(request.url.path, '/accounts/projects/project-1/service-accounts');
          final query = request.url.queryParameters;
          queries.add(query);
          final secondPage = query['continuation_token'] != null;
          return http.Response(
            jsonEncode({
              'service_accounts': [
                {
                  'id': secondPage ? 'second-account' : 'first-account',
                  'project_id': 'project-1',
                  'name': secondPage ? 'worker-2' : 'worker-1',
                  'key': secondPage ? 'worker-2' : 'worker-1',
                },
              ],
              if (!secondPage) 'continuation_token': 'next-page',
            }),
            200,
          );
        }),
      );
      await tester.pumpWidget(
        ShadApp(
          home: Scaffold(
            body: SelectSubjects(
              client: client,
              projectId: 'project-1',
              allowedTypes: const {SelectSubjectType.serviceAccount},
              includeAllProjectServiceAccounts: inventory,
              onChanged: (_) {},
            ),
          ),
        ),
      );
      final search = tester.widget<MultiSelectAutocomplete>(find.byType(MultiSelectAutocomplete));
      final results = await search.search('worker');
      expect(results, ['service_account:first-account', if (inventory) 'service_account:second-account']);
      expect(queries, hasLength(inventory ? 2 : 1));
      for (final query in queries) {
        expect(query['view'], inventory ? 'all' : null);
        expect(query['filter'], 'worker');
      }
      if (inventory) expect(queries.last['continuation_token'], 'next-page');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('public principal is selectable without creating or looking up a user', (tester) async {
    final selected = <AccessSubject>[];
    final client = Meshagent(
      baseUrl: 'http://example.test',
      token: 'test-token',
      client: MockClient((request) async => throw StateError('Everyone must not require a user lookup')),
    );
    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 500,
              child: SelectSubjects(
                client: client,
                projectId: 'project-1',
                allowedTypes: const {SelectSubjectType.everyone},
                onChanged: (subjects) => selected
                  ..clear()
                  ..addAll(subjects),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(EditableText));
    await tester.enterText(find.byType(EditableText), 'anonymous');
    await tester.pumpAndSettle();
    expect(find.text('Everyone (including anonymous)'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected.single.type, 'everyone');
    expect(selected.single.id, 'all');
    expect(tester.takeException(), isNull);
  });

  testWidgets('subject search requests user profiles without project roles', (tester) async {
    final queries = <Map<String, String>>[];
    final client = Meshagent(
      baseUrl: 'http://example.test',
      token: 'test-token',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/users')) {
          queries.add(request.url.queryParameters);
        }
        return http.Response(jsonEncode({'users': []}), 200);
      }),
    );
    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: SelectSubjects(client: client, projectId: 'project-1', allowedTypes: const {SelectSubjectType.user}, onChanged: (_) {}),
        ),
      ),
    );
    await tester.enterText(find.byType(EditableText), 'alice');
    await tester.pump();
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    expect(queries, isNotEmpty);
    expect(queries.last['filter'], 'alice');
    expect(queries.last['include_roles'], 'false');
  });

  testWidgets('renders dropdown option text visibly in dark mode', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final darkTheme = ShadThemeData(colorScheme: const ShadSlateColorScheme.dark(), brightness: Brightness.dark);

    await tester.pumpWidget(
      ShadApp(
        themeMode: ThemeMode.dark,
        darkTheme: darkTheme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: SizedBox(
                width: 500,
                child: MultiSelectAutocomplete(
                  debounceDuration: Duration.zero,
                  minimumSearchLength: 1,
                  search: (_) async => const ['jesse'],
                  optionBuilder: (context, item) => const Text('Jesse Ezell <jesse.ezell@timu.com>', key: Key('jesse-option')),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final input = tester.widget<EditableText>(find.byType(EditableText));
    expect(input.autofillHints, isNull);
    expect(input.autocorrect, isFalse);
    expect(input.enableSuggestions, isFalse);
    await tester.tap(find.byType(EditableText));
    await tester.enterText(find.byType(EditableText), 'jes');
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('jesse-option')), findsOneWidget);

    final richText = tester.widget<RichText>(
      find.descendant(of: find.byKey(const Key('jesse-option')), matching: find.byType(RichText)).first,
    );
    final span = richText.text as TextSpan;
    expect(span.toPlainText(), 'Jesse Ezell <jesse.ezell@timu.com>');
    expect(span.style?.color, darkTheme.colorScheme.popoverForeground);
  });

  testWidgets('closes dropdown after the visible option is selected', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: SizedBox(
                width: 500,
                child: MultiSelectAutocomplete(
                  debounceDuration: Duration.zero,
                  minimumSearchLength: 0,
                  search: (_) async => const ['jesse'],
                  optionBuilder: (context, item) => const Text('Jesse Ezell', key: Key('jesse-option')),
                  selectedItemBuilder: (context, item) => const Text('Jesse Ezell', key: Key('jesse-chip')),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(EditableText));
    await tester.enterText(find.byType(EditableText), 'jes');
    await tester.pump();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('jesse-chip')), findsOneWidget);
    expect(find.byKey(const Key('jesse-option')), findsNothing);
  });

  testWidgets('select subjects can search and select service accounts', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final selected = <AccessSubject>[];
    final client = Meshagent(
      baseUrl: 'http://example.test',
      token: 'test-token',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/service-accounts')) {
          return http.Response(
            jsonEncode({
              'service_accounts': [
                {
                  'id': 'service-account-1',
                  'project_id': 'project-1',
                  'key': 'builder',
                  'name': 'builder',
                  'email': 'builder@service.demo.example.test',
                  'description': '',
                  'metadata': {'display_name': 'Builder'},
                  'annotations': {},
                  'created_at': '2026-01-01T00:00:00Z',
                  'updated_at': '2026-01-01T00:00:00Z',
                },
              ],
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'users': [], 'agents': [], 'groups': []}), 200);
      }),
    );

    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: SizedBox(
                width: 500,
                child: SelectSubjects(
                  client: client,
                  projectId: 'project-1',
                  allowedTypes: const {SelectSubjectType.serviceAccount},
                  onChanged: (subjects) => selected
                    ..clear()
                    ..addAll(subjects),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(EditableText));
    await tester.enterText(find.byType(EditableText), 'build');
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Builder <builder@service.demo.example.test>'), findsOneWidget);
    expect(find.text('Service Account'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(selected.single.type, 'service_account');
    expect(selected.single.id, 'service-account-1');
    expect(selected.single.name, 'Builder');
    expect(tester.takeException(), isNull);
  });

  testWidgets('select subjects includes all service accounts userset when allowed', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final selected = <AccessSubject>[];
    final client = Meshagent(
      baseUrl: 'http://example.test',
      token: 'test-token',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/service-accounts')) {
          return http.Response(jsonEncode({'service_accounts': []}), 200);
        }
        return http.Response(jsonEncode({}), 404);
      }),
    );

    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: SizedBox(
                width: 500,
                child: SelectSubjects(
                  client: client,
                  projectId: 'project-1',
                  allowedTypes: const {SelectSubjectType.projectServiceAccounts},
                  onChanged: (subjects) => selected
                    ..clear()
                    ..addAll(subjects),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(EditableText));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('All service accounts'), findsOneWidget);
    expect(find.text('All project users'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(selected.single.type, 'userset');
    expect(selected.single.id, 'project-1');
    expect(selected.single.objectType, 'project');
    expect(selected.single.relation, 'service_account');
    expect(tester.takeException(), isNull);
  });

  testWidgets('select subjects resolves service account emails', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final selected = <AccessSubject>[];
    final client = Meshagent(
      baseUrl: 'http://example.test',
      token: 'test-token',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/subjects:resolve')) {
          expect(request.url.queryParameters['email'], 'builder@service.demo.example.test');
          return http.Response(
            jsonEncode({
              'type': 'service_account',
              'id': 'service-account-1',
              'name': 'Builder',
              'email': 'builder@service.demo.example.test',
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'service_accounts': []}), 200);
      }),
    );

    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: SizedBox(
                width: 500,
                child: SelectSubjects(
                  client: client,
                  projectId: 'project-1',
                  allowedTypes: const {SelectSubjectType.serviceAccount},
                  onChanged: (subjects) => selected
                    ..clear()
                    ..addAll(subjects),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(EditableText));
    await tester.enterText(find.byType(EditableText), 'builder@service.demo.example.test');
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Builder <builder@service.demo.example.test>'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(selected.single.type, 'service_account');
    expect(selected.single.id, 'service-account-1');
    expect(selected.single.email, 'builder@service.demo.example.test');
    expect(tester.takeException(), isNull);
  });

  testWidgets('select subjects resolves a typed service account before adding a new user', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final selected = <AccessSubject>[];
    final client = Meshagent(
      baseUrl: 'http://example.test',
      token: 'test-token',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/subjects:resolve')) {
          expect(request.url.queryParameters['email'], 'xapps-google@service.powerboards.api.meshagent.com');
          return http.Response(
            jsonEncode({
              'type': 'service_account',
              'id': 'service-account-1',
              'name': 'xapps-google',
              'email': 'xapps-google@service.powerboards.api.meshagent.com',
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'users': [], 'groups': [], 'service_accounts': []}), 200);
      }),
    );

    await tester.pumpWidget(
      ShadApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: SizedBox(
                width: 900,
                child: SelectSubjects(
                  client: client,
                  projectId: 'project-1',
                  allowedTypes: const {SelectSubjectType.user, SelectSubjectType.serviceAccount},
                  allowNewUserEmail: true,
                  maxSelected: 1,
                  onChanged: (subjects) => selected
                    ..clear()
                    ..addAll(subjects),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(EditableText));
    await tester.enterText(find.byType(EditableText), 'xapps-google@service.powerboards.api.meshagent.com');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(selected.single.type, 'service_account');
    expect(selected.single.id, 'service-account-1');
    expect(selected.single.email, 'xapps-google@service.powerboards.api.meshagent.com');
    expect(tester.takeException(), isNull);
  });
}
