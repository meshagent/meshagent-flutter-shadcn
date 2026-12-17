import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:meshagent/meshagent.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'email_address.dart';
import 'multi_select_autocomplete.dart';

part 'subject_search.dart';

class SelectUsersController extends MultiSelectController {
  SelectUsersController({super.initialValue});

  static final emailRegex = RegExp(r"^[^\s@]+@[^\s@]+\.[^\s@]+$");

  @override
  bool canAddItem(String item) => emailRegex.hasMatch(item);
}

class SelectUsers extends StatefulWidget {
  const SelectUsers({
    super.key,
    required this.projectEmails,
    required this.onChanged,
    this.controller,
    this.textController,
    this.autofocus = false,
    this.focusNode,
    this.initialValue = const [],
  });

  final List<String> projectEmails;
  final void Function(List<String>) onChanged;
  final SelectUsersController? controller;
  final TextEditingController? textController;
  final bool autofocus;
  final FocusNode? focusNode;
  final List<String> initialValue;

  @override
  State createState() => _SelectUsersState();
}

class _SelectUsersState extends State<SelectUsers> {
  late final controller = widget.controller ?? SelectUsersController(initialValue: widget.initialValue);
  late final textController = widget.textController ?? TextEditingController();
  late final focusNode = widget.focusNode ?? FocusNode();

  bool updatingText = false;

  void onFocusChange() {
    if (!focusNode.hasFocus) {
      final text = textController.text.trim();
      if (text.isEmpty) {
        return;
      }

      if (SelectUsersController.emailRegex.hasMatch(text)) {
        controller.add(text);
        textController.clear();
      }
    }
  }

  void onTextChanged() {
    if (updatingText) {
      return;
    }

    final text = textController.text;
    if (text.isEmpty) {
      return;
    }

    final list = parseEmailList(text);
    if (list.isEmpty) {
      return;
    }

    if (list.length == 1) {
      if (text.endsWith(' ') || text.endsWith(',')) {
        final email = list[0].sanitizedAddress.trim();

        controller.add(email);
        textController.clear();
      }

      return;
    }

    for (int i = 0; i < list.length - 1; i++) {
      final email = list[i].sanitizedAddress.trim();

      if (SelectUsersController.emailRegex.hasMatch(email)) {
        controller.add(email);
      }
    }

    final remainder = list.last.sanitizedAddress.trim();

    updatingText = true;
    textController.value = textController.value.copyWith(
      text: remainder,
      selection: TextSelection.collapsed(offset: remainder.length),
      composing: TextRange.empty,
    );
    updatingText = false;
  }

  @override
  void initState() {
    super.initState();

    textController.addListener(onTextChanged);
    focusNode.addListener(onFocusChange);
  }

  @override
  void dispose() {
    textController.removeListener(onTextChanged);
    focusNode.removeListener(onFocusChange);

    if (widget.controller == null) {
      controller.dispose();
    }
    if (widget.focusNode == null) {
      focusNode.dispose();
    }
    if (widget.textController == null) {
      textController.dispose();
    }

    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MultiSelectAutocomplete(
    controller: controller,
    textController: textController,
    autofocus: widget.autofocus,
    focusNode: focusNode,
    onChanged: widget.onChanged,
    initialValue: widget.initialValue,
    placeholder: const Text('Type an email'),
    minimumSearchLength: 1,
    search: (query) async {
      final users = widget.projectEmails;

      if (query.isEmpty) {
        return users;
      }

      final lower = query.toLowerCase();
      return users.where((email) => email.toLowerCase().contains(lower)).toList();
    },
  );
}

enum SelectSubjectType { everyone, user, agent, group, serviceAccount, projectUsers, projectDevelopers, projectServiceAccounts }

class SelectSubjectsController extends MultiSelectController {
  SelectSubjectsController({
    required this.subjectsByKey,
    required this.allowNewUserEmail,
    this.resolveSubject,
    this.isAllowedSubject,
    super.initialValue,
  });

  final Map<String, AccessSubject> subjectsByKey;
  bool allowNewUserEmail;
  final Future<AccessSubject?> Function(String email)? resolveSubject;
  final bool Function(AccessSubject subject)? isAllowedSubject;

  @override
  FutureOr<bool> canAddItem(String item) async {
    if (subjectsByKey.containsKey(item)) {
      return true;
    }
    if (!SelectUsersController.emailRegex.hasMatch(item)) {
      return false;
    }

    final resolved = await resolveSubject?.call(item);
    if (resolved != null) {
      if (isAllowedSubject?.call(resolved) == false) {
        return false;
      }
      subjectsByKey[item] = resolved;
      return true;
    }

    return allowNewUserEmail;
  }
}

class SelectSubjects extends StatefulWidget {
  const SelectSubjects({
    super.key,
    required this.client,
    required this.projectId,
    required this.onChanged,
    this.onSubmitted,
    this.allowedTypes = const {SelectSubjectType.user, SelectSubjectType.group},
    this.controller,
    this.textController,
    this.autofocus = false,
    this.focusNode,
    this.initialValue = const [],
    this.allowNewUserEmail = false,
    this.maxSelected,
    this.placeholder,
    this.includeAllProjectServiceAccounts = false,
    this.unfocusOnSelection = false,
  }) : _projectUsersOnly = false;

  /// Use project membership, not a global account lookup, to identify new invites.
  const SelectSubjects.users({
    super.key,
    required this.client,
    required this.projectId,
    required this.onChanged,
    this.onSubmitted,
    this.controller,
    this.textController,
    this.autofocus = false,
    this.focusNode,
    this.initialValue = const [],
    this.allowNewUserEmail = false,
    this.maxSelected,
    this.placeholder,
    this.unfocusOnSelection = false,
  }) : allowedTypes = const {SelectSubjectType.user},
       includeAllProjectServiceAccounts = false,
       _projectUsersOnly = true;

  final bool _projectUsersOnly;
  final bool unfocusOnSelection;

  final Meshagent client;
  final String projectId;
  final Set<SelectSubjectType> allowedTypes;
  final void Function(List<AccessSubject>) onChanged;
  final VoidCallback? onSubmitted;
  final SelectSubjectsController? controller;
  final TextEditingController? textController;
  final bool autofocus;
  final FocusNode? focusNode;
  final List<AccessSubject> initialValue;
  final bool allowNewUserEmail;
  final int? maxSelected;
  final Widget? placeholder;

  /// Use the project inventory, which requires service-account inventory permission.
  final bool includeAllProjectServiceAccounts;

  @override
  SelectSubjectsState createState() => SelectSubjectsState();
}

class _SubjectOption {
  const _SubjectOption({required this.key, required this.subject, required this.label, required this.kindLabel, required this.icon});

  final String key;
  final AccessSubject subject;
  final String label;
  final String kindLabel;
  final IconData icon;
}

class SelectSubjectsState extends State<SelectSubjects> {
  late final textController = widget.textController ?? TextEditingController();
  late final focusNode = widget.focusNode ?? FocusNode();
  late SelectSubjectsController controller;
  late _SubjectSearch _search;
  final optionsByKey = <String, _SubjectOption>{};
  Map<String, AccessSubject> get subjectsByKey => controller.subjectsByKey;
  List<AccessSubject> get selected => controller.value.map(_subjectForKey).toList();

  bool get _canInvite => widget.allowNewUserEmail && widget.allowedTypes.contains(SelectSubjectType.user);
  String? _error;
  String? _lastText;
  Future<bool>? _pending;
  int? _pendingRevision;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _initialize();
    textController.addListener(_onTextChanged);
    focusNode.addListener(_onFocusChange);
  }

  void _initialize() {
    _search = _SubjectSearch(
      widget.client,
      widget.projectId,
      allServiceAccounts: widget.includeAllProjectServiceAccounts,
      projectUsersOnly: widget._projectUsersOnly,
    );
    controller =
        widget.controller ??
        SelectSubjectsController(
          subjectsByKey: {},
          allowNewUserEmail: _canInvite,
          resolveSubject: _search.resolve,
          isAllowedSubject: _isAllowedResolvedSubject,
          initialValue: widget.initialValue.map(_subjectKey).toList(),
        );
    for (final subject in widget.initialValue) {
      _cacheOption(_optionFromSubject(subject));
    }
  }

  @override
  void didUpdateWidget(SelectSubjects oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller == null) controller.allowNewUserEmail = _canInvite;
    if (oldWidget.projectId != widget.projectId ||
        oldWidget.client != widget.client ||
        !setEquals(oldWidget.allowedTypes, widget.allowedTypes) ||
        oldWidget.includeAllProjectServiceAccounts != widget.includeAllProjectServiceAccounts ||
        oldWidget._projectUsersOnly != widget._projectUsersOnly ||
        oldWidget.controller != widget.controller) {
      ++_revision;
      _pending = null;
      _error = null;
      if (oldWidget.controller == null) controller.dispose();
      optionsByKey.clear();
      _initialize();
    }
  }

  @override
  void dispose() {
    textController.removeListener(_onTextChanged);
    focusNode.removeListener(_onFocusChange);
    if (widget.controller == null) {
      controller.dispose();
    }
    if (widget.focusNode == null) {
      focusNode.dispose();
    }
    if (widget.textController == null) {
      textController.dispose();
    }
    super.dispose();
  }

  static String _subjectKey(AccessSubject subject) {
    if (subject.type == 'userset') {
      return 'userset:${subject.objectType ?? ''}:${subject.id}:${subject.relation ?? ''}';
    }
    if (subject.type == 'user' && subject.id.isEmpty && subject.email != null) {
      return subject.email!;
    }
    return '${subject.type}:${subject.id}';
  }

  String _fullName(AccessSubject subject) =>
      [subject.firstName, subject.lastName].whereType<String>().map((s) => s.trim()).where((part) => part.isNotEmpty).join(' ');

  String _subjectLabel(AccessSubject subject) {
    final email = subject.email;
    final name = subject.name;
    final fullName = _fullName(subject);
    if (fullName.isNotEmpty && (email == null || email.isEmpty)) return fullName;
    if (email != null && email.isNotEmpty && fullName.isNotEmpty) {
      return '$fullName <$email>';
    }
    if (email != null && email.isNotEmpty && name != null && name.isNotEmpty) {
      return '$name <$email>';
    }
    if (email != null && email.isNotEmpty) {
      return email;
    }
    if (name != null && name.isNotEmpty) {
      return name;
    }
    return subject.id;
  }

  _SubjectOption _optionFromSubject(AccessSubject subject) {
    return switch (subject.type) {
      'everyone' => _SubjectOption(
        key: _subjectKey(subject),
        subject: subject,
        label: 'Everyone (including anonymous)',
        kindLabel: 'Public',
        icon: LucideIcons.globe,
      ),
      'agent' => _SubjectOption(
        key: _subjectKey(subject),
        subject: subject,
        label: _subjectLabel(subject),
        kindLabel: 'Agent',
        icon: LucideIcons.bot,
      ),
      'group' => _SubjectOption(
        key: _subjectKey(subject),
        subject: subject,
        label: _subjectLabel(subject),
        kindLabel: 'Group',
        icon: LucideIcons.users,
      ),
      'service_account' => _SubjectOption(
        key: _subjectKey(subject),
        subject: subject,
        label: _subjectLabel(subject),
        kindLabel: 'Service Account',
        icon: LucideIcons.keyRound,
      ),
      'userset' => _SubjectOption(
        key: _subjectKey(subject),
        subject: subject,
        label: switch (subject.relation) {
          'agent' => 'All project agents',
          'developer' => 'All project developers',
          'service_account' => 'All service accounts',
          _ => 'All project users',
        },
        kindLabel: 'Project',
        icon: switch (subject.relation) {
          'agent' => LucideIcons.bot,
          'service_account' => LucideIcons.keyRound,
          _ => LucideIcons.users,
        },
      ),
      _ => _SubjectOption(
        key: _subjectKey(subject),
        subject: subject,
        label: _subjectLabel(subject),
        kindLabel: subject.id.isEmpty ? 'Invite' : 'User',
        icon: LucideIcons.user,
      ),
    };
  }

  void _cacheOption(_SubjectOption option) {
    optionsByKey[option.key] = option;
    subjectsByKey[option.key] = option.subject;
  }

  bool _isAllowedResolvedSubject(AccessSubject subject) {
    return switch (subject.type) {
      'everyone' => widget.allowedTypes.contains(SelectSubjectType.everyone),
      'user' => widget.allowedTypes.contains(SelectSubjectType.user),
      'agent' => widget.allowedTypes.contains(SelectSubjectType.agent),
      'group' => widget.allowedTypes.contains(SelectSubjectType.group),
      'service_account' => widget.allowedTypes.contains(SelectSubjectType.serviceAccount),
      'userset' => true,
      _ => false,
    };
  }

  void _onTextChanged() {
    final text = textController.text;
    if (_lastText == text) return;
    final pasted = text.length - (_lastText?.length ?? 0) > 1;
    _lastText = text;
    ++_revision;
    if (_error != null) setState(() => _error = null);
    if (!widget.allowedTypes.contains(SelectSubjectType.user) || !text.contains('@') || !textController.value.composing.isCollapsed) return;
    final ended = text.endsWith(' ') || text.endsWith(',') || text.endsWith(';') || text.endsWith('\n');
    if (ended || (pasted && (text.contains(',') || text.contains(';')))) {
      final emails = _addresses(text);
      if (emails.isNotEmpty) _commit(emails);
    }
  }

  List<String> _addresses(String text) {
    final emails = parseEmailList(text).map((item) => item.sanitizedAddress.trim()).toList();
    return emails.every(SelectUsersController.emailRegex.hasMatch) ? emails : const [];
  }

  void _onFocusChange() {
    if (!focusNode.hasFocus &&
        widget.allowedTypes.contains(SelectSubjectType.user) &&
        SelectUsersController.emailRegex.hasMatch(textController.text.trim())) {
      commitPending();
    }
  }

  /// Save buttons can be pressed while an email is being resolved on blur.
  Future<bool> commitPending() async {
    final text = textController.text.trim();
    if (text.isEmpty) return true;
    if (_pending != null && _pendingRevision == _revision) return _pending!;
    final emails = _addresses(text);
    if (emails.isEmpty) {
      setState(() => _error = 'Choose a result or enter a complete email address.');
      return false;
    }
    return _commit(emails);
  }

  Future<bool> _commit(List<String> items) {
    if (_pending != null && _pendingRevision == _revision) return _pending!;
    final revision = _revision;
    _pendingRevision = revision;
    return _pending = _addItems(items, revision).whenComplete(() {
      if (_pendingRevision == revision) _pending = null;
    });
  }

  Future<bool> _addItems(List<String> items, int revision) async {
    final limit = widget.maxSelected;
    if (limit != null && items.length > limit) {
      setState(() => _error = 'Choose up to $limit at a time.');
      return false;
    }
    try {
      // Pasted addresses are validated in bounded batches before changing the selection.
      for (var start = 0; start < items.length; start += 4) {
        final allowed = await Future.wait(items.skip(start).take(4).map((item) async => controller.canAddItem(item)));
        if (!mounted || revision != _revision) return false;
        if (allowed.contains(false)) {
          setState(() => _error = 'Choose a matching result.');
          return false;
        }
      }
    } on Exception {
      if (mounted && revision == _revision) setState(() => _error = 'Couldn’t verify the email address. Try again.');
      return false;
    }
    // A chip could have been removed while waiting for verification.
    final keys = controller.value.toSet();
    final emails = selected.map((s) => s.email?.toLowerCase()).whereType<String>().toSet();
    for (final item in items) {
      final subject = _subjectForKey(item);
      final email = subject.email?.toLowerCase();
      if (email != null && email.isNotEmpty && !emails.add(email)) continue;
      _cacheOption(_optionFromSubject(subject));
      keys.add(_subjectKey(subject));
    }
    controller.value = keys.skip(limit == null ? 0 : max(0, keys.length - limit)).toList();
    if (mounted) textController.clear();
    return true;
  }

  AccessSubject _subjectForKey(String key) => subjectsByKey[key] ?? AccessSubject(type: 'user', email: key);

  static const _remoteTypes = [SelectSubjectType.user, SelectSubjectType.group, SelectSubjectType.agent, SelectSubjectType.serviceAccount];

  Iterable<AccessSubject> _candidates(String query) sync* {
    for (final type in _remoteTypes) {
      if (widget.allowedTypes.contains(type)) yield* _search.cached(type, query);
    }
    if (widget.allowedTypes.contains(SelectSubjectType.everyone)) {
      yield const AccessSubject(type: 'everyone', id: 'all');
    }
    for (final entry in const {
      SelectSubjectType.projectUsers: 'member',
      SelectSubjectType.projectDevelopers: 'developer',
      SelectSubjectType.projectServiceAccounts: 'service_account',
    }.entries) {
      if (widget.allowedTypes.contains(entry.key)) {
        yield AccessSubject(type: 'userset', id: widget.projectId, objectType: 'project', relation: entry.value);
      }
    }
  }

  List<String> _matches(String query, {AccessSubject? exact}) {
    final lower = query.toLowerCase();
    final terms = lower.split(RegExp(r'\s+'));
    final matches = <String, _SubjectOption>{};
    for (final subject in _candidates(lower)) {
      final option = _optionFromSubject(subject);
      final email = subject.email?.toLowerCase() ?? '';
      final name = subject.type == 'user'
          ? "${subject.firstName ?? ''} ${subject.lastName ?? ''}".toLowerCase()
          : option.label.toLowerCase();
      if (query.isEmpty ||
          email.contains(lower) ||
          terms.every(name.contains) ||
          (subject.type != 'user' && option.kindLabel.toLowerCase().contains(lower))) {
        matches[option.key] = option;
      }
    }
    if (exact != null &&
        _isAllowedResolvedSubject(exact) &&
        (exact.id.isNotEmpty || !matches.values.any((option) => option.subject.email?.toLowerCase() == lower))) {
      matches[_subjectKey(exact)] = _optionFromSubject(exact);
    }
    final exactKeys = <String>[];
    final prefix = <String>[];
    final rest = <String>[];
    for (final option in matches.values) {
      _cacheOption(option);
      final email = option.subject.email?.toLowerCase();
      if (lower.isNotEmpty && email == lower) {
        exactKeys.add(option.key);
      } else if (lower.isNotEmpty &&
          [
            email,
            option.subject.firstName,
            option.subject.lastName,
            option.subject.name,
          ].whereType<String>().any((s) => s.toLowerCase().startsWith(lower))) {
        prefix.add(option.key);
      } else {
        rest.add(option.key);
      }
    }
    return [...exactKeys, ...prefix, ...rest];
  }

  Future<List<String>> _lookup(String query, ValueChanged<List<String>> publish) async {
    final directory = _search;
    final lower = query.toLowerCase();
    AccessSubject? exact;
    List<String> results() => mounted && directory == _search ? _matches(query, exact: exact) : const [];
    Future<void> source(SelectSubjectType type) async {
      await directory.load(type, lower, () => publish(results()));
      publish(results());
    }

    Future<void> resolve() async {
      final subject = await directory.resolve(query);
      exact = subject ?? (_canInvite ? AccessSubject(type: 'user', email: query) : null);
      publish(results());
    }

    await Future.wait([
      for (final type in _remoteTypes)
        if (widget.allowedTypes.contains(type) && directory.needsSearch(type, lower)) source(type),
      if (SelectUsersController.emailRegex.hasMatch(query)) resolve(),
    ]);
    return results();
  }

  Widget _optionBuilder(BuildContext context, String key) {
    final option = optionsByKey[key];
    if (option == null) {
      return Text(key, overflow: TextOverflow.ellipsis);
    }
    final theme = ShadTheme.of(context);
    final textStyle = theme.textTheme.p.copyWith(color: theme.colorScheme.popoverForeground, height: 1.25);
    final detailStyle = theme.textTheme.muted.copyWith(fontSize: 12, height: 1.25, color: theme.colorScheme.mutedForeground);
    final name = _fullName(option.subject);
    final email = option.subject.email;
    return Row(
      children: [
        Icon(option.icon, size: 16, color: theme.colorScheme.popoverForeground),
        const SizedBox(width: 8),
        Expanded(
          child: name.isNotEmpty && email != null && email.isNotEmpty
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: textStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(email, style: detailStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ],
                )
              : Text(option.label, style: textStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 8),
        if (!widget._projectUsersOnly || option.subject.id.isEmpty) Text(option.kindLabel, style: detailStyle),
      ],
    );
  }

  Widget _selectedItemBuilder(BuildContext context, String key) {
    final option = optionsByKey[key];
    final subject = option?.subject ?? subjectsByKey[key];
    final label = subject?.name ?? subject?.email ?? option?.label ?? key;
    return Text(label, overflow: TextOverflow.ellipsis);
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      MultiSelectAutocomplete(
        key: ObjectKey(_search),
        controller: controller,
        textController: textController,
        autofocus: widget.autofocus,
        focusNode: focusNode,
        onChanged: (keys) => widget.onChanged(keys.map(_subjectForKey).toList()),
        onSubmitted: widget.onSubmitted,
        placeholder:
            widget.placeholder ??
            (widget._projectUsersOnly
                ? const Text('Search by name or email')
                : const Text('Search users, agents, groups, or service accounts')),
        minimumSearchLength: 0,
        maxSelected: widget.maxSelected,
        itemHeight: MediaQuery.textScalerOf(context).scale(36) + 16,
        debounceDuration: const Duration(milliseconds: 120),
        cachedSearch: _matches,
        progressiveSearch: _lookup,
        onAdd: (item) => _commit([item]),
        preferTypedValue: SelectUsersController.emailRegex.hasMatch,
        // A partial name can match "All project users" before any users arrive.
        // Require a tap or arrow-key selection for a broad grant in a people search.
        autoHighlight: (item) =>
            !widget.allowedTypes.contains(SelectSubjectType.user) ||
            (subjectsByKey[item]?.type != 'userset' && subjectsByKey[item]?.type != 'everyone'),
        unfocusOnSelection: widget.unfocusOnSelection,
        optionBuilder: _optionBuilder,
        selectedItemBuilder: _selectedItemBuilder,
      ),
      if (_error case final error?)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(error, style: TextStyle(color: ShadTheme.of(context).colorScheme.destructive)),
        ),
    ],
  );
}
