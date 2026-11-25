// Rendering metadata is optional. Stop the entire search when an argument tree
// exceeds these limits, so callers keep their existing generic status/preview.
const _maxDepth = 64;
const _maxWork = 4096;

String? findToolArgumentText(
  Object? value, {
  List<String> preferredKeys = const ['patch', 'input', 'diff'],
  bool normalizeKeys = false,
  bool listsOnly = false,
}) => _ArgumentSearch(preferredKeys: preferredKeys, normalizeKeys: normalizeKeys, listsOnly: listsOnly).find(value);

String? findToolArgumentPath(Object? value) => _ArgumentSearch(preferredKeys: const ['operation'], pathOnly: true).find(value);

class _ArgumentSearch {
  _ArgumentSearch({required this.preferredKeys, this.normalizeKeys = false, this.listsOnly = false, this.pathOnly = false});

  final List<String> preferredKeys;
  final bool normalizeKeys;
  final bool listsOnly;
  final bool pathOnly;
  final Set<Object> _seen = Set.identity();
  int _remaining = _maxWork;
  bool _exhausted = false;

  bool _step() {
    if (_exhausted || _remaining-- <= 0) {
      _exhausted = true;
      return false;
    }
    return true;
  }

  bool _preferred(Object? key) => preferredKeys.contains(normalizeKeys ? key?.toString().trim().toLowerCase() : key);

  Iterable<Object?> _children(Map value) sync* {
    if (normalizeKeys) {
      // Summary/preview priority follows map order after key normalization.
      for (final entry in value.entries) {
        if (!_step()) return;
        if (_preferred(entry.key)) yield entry.value;
      }
    } else {
      // Live status priority follows the exact, fixed key order.
      for (final key in preferredKeys) {
        if (!_step()) return;
        final child = value[key];
        if (child != null) yield child;
      }
    }
    for (final entry in value.entries) {
      if (!_step()) return;
      if (!_preferred(entry.key)) yield entry.value;
    }
  }

  String? find(Object? value, [int depth = 0]) {
    if (!_step() || depth > _maxDepth) {
      _exhausted = true;
      return null;
    }
    if (value is String) {
      return !pathOnly && value.trim().isNotEmpty ? value : null;
    }
    Iterable<Object?> children;
    if (value is Map) {
      if (!_seen.add(value)) return null;
      if (pathOnly) {
        final path = value['path'];
        if (path is String && path.trim().isNotEmpty) return path.trim();
      }
      children = _children(value);
    } else if (value is Iterable && (!listsOnly || value is List)) {
      if (!_seen.add(value)) return null;
      children = value;
    } else {
      return null;
    }
    for (final child in children) {
      final result = find(child, depth + 1);
      if (_exhausted) return null;
      if (result != null) return result;
    }
    return null;
  }
}
