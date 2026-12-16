part of 'select_users.dart';

typedef _SubjectPage = ({List<AccessSubject> items, bool complete});

/// One picker, one project. A complete page can answer narrower queries locally.
/// Keep only the initial page and one recent filtered page per source.
class _SubjectSearch {
  _SubjectSearch(this.client, this.projectId, {required this.allServiceAccounts, required this.projectUsersOnly});

  final Meshagent client;
  final String projectId;
  final bool allServiceAccounts;
  final bool projectUsersOnly;
  static const timeout = Duration(seconds: 8);

  final _initial = <SelectSubjectType, _SubjectPage>{};
  final _filtered = <SelectSubjectType, ({String query, _SubjectPage page})>{};
  final _lastQuery = <SelectSubjectType, String>{};
  final _pending = <(SelectSubjectType, String), Future<_SubjectPage>>{};
  final _resolving = <String, Future<AccessSubject?>>{};
  (String, AccessSubject?)? _resolved;

  Iterable<AccessSubject> cached(SelectSubjectType type, String query) sync* {
    yield* _initial[type]?.items ?? const [];
    if (query.isNotEmpty) yield* _filtered[type]?.page.items ?? const [];
  }

  bool needsSearch(SelectSubjectType type, String query) {
    final initial = _initial[type];
    if (initial != null && (initial.complete || query.isEmpty)) return false;
    final last = _filtered[type];
    if (last == null) return true;
    return last.query != query && !(last.page.complete && query.startsWith(last.query));
  }

  Future<void> load(SelectSubjectType type, String query, VoidCallback publish) async {
    if (query.isNotEmpty) {
      _lastQuery[type] = query;
      // Typing can start before the initial page arrives. Share that request,
      // then send only the latest filter if this source has additional pages.
      final initial = _pending[(type, '')];
      if (initial != null && !(type == SelectSubjectType.serviceAccount && allServiceAccounts)) {
        final page = await initial;
        if (_lastQuery[type] != query) return;
        _initial[type] = page;
        if (page.complete) return;
        publish();
      }
    }
    final key = (type, query);
    final page = await _pending.putIfAbsent(
      key,
      () => _fetch(type, query.isEmpty ? null : query).timeout(timeout).whenComplete(() {
        _pending.remove(key);
      }),
    );
    if (query.isEmpty) {
      _initial[type] = page;
    } else if (_lastQuery[type] == query) {
      _filtered[type] = (query: query, page: page);
    }
  }

  static AccessSubject _user(ProjectMember user) =>
      AccessSubject(type: 'user', id: user.id, email: user.email, firstName: user.firstName, lastName: user.lastName);

  Future<_SubjectPage> _fetch(SelectSubjectType type, String? filter) async {
    switch (type) {
      case SelectSubjectType.user:
        final page = await client.getUsersInProjectPage(projectId, filter: filter, includeRoles: false);
        return (items: page.users.map(_user).toList(), complete: page.continuationToken == null);
      case SelectSubjectType.agent:
        final page = await client.listAgentsPage(projectId: projectId, pageSize: 100, filter: filter);
        return (
          items: [for (final agent in page.agents) AccessSubject(type: 'agent', id: agent.id, name: agent.name)],
          complete: page.continuationToken == null,
        );
      case SelectSubjectType.group:
        final page = await client.listGroupsPage(projectId: projectId, pageSize: 100, filter: filter);
        return (
          items: [
            for (final group in page.groups)
              AccessSubject(type: 'group', id: group.id, name: group.displayName ?? group.name, email: group.email),
          ],
          complete: page.continuationToken == null,
        );
      case SelectSubjectType.serviceAccount:
        final items = <AccessSubject>[];
        String? token;
        do {
          final page = await client.listServiceAccountsPage(
            projectId,
            pageSize: 100,
            continuationToken: token,
            filter: filter,
            view: allServiceAccounts ? 'all' : null,
          );
          items.addAll(
            page.serviceAccounts.map(
              (account) =>
                  AccessSubject(type: 'service_account', id: account.id, name: account.displayName ?? account.name, email: account.email),
            ),
          );
          token = page.continuationToken;
        } while (allServiceAccounts && token != null);
        return (items: items, complete: token == null);
      default:
        throw ArgumentError.value(type);
    }
  }

  // Enter, blur and the dropdown can all request the same address.
  Future<AccessSubject?> resolve(String email) async {
    final key = email.toLowerCase();
    for (final user in cached(SelectSubjectType.user, key)) {
      if (user.email?.toLowerCase() == key) return user;
    }
    if (_resolved?.$1 == key) return _resolved!.$2;
    final result = await _resolving.putIfAbsent(
      key,
      () => _resolve(key).timeout(timeout).whenComplete(() {
        _resolving.remove(key);
      }),
    );
    _resolved = (key, result);
    return result;
  }

  Future<AccessSubject?> _resolve(String email) async {
    if (projectUsersOnly) {
      // An existing account outside the project still needs a project invite.
      final page = await client.getUsersInProjectPage(projectId, email: email, includeRoles: false);
      final member = page.users.firstOrNull;
      return member == null ? null : _user(member);
    }
    try {
      return await client.resolveSubject(projectId, email);
    } on NotFoundException {
      return null;
    }
  }
}
