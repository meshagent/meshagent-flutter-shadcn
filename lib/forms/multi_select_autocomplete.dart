import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

typedef AsyncSearch = Future<List<String>> Function(String query);
typedef ProgressiveSearch = Future<List<String>> Function(String query, ValueChanged<List<String>> publish);
typedef MultiSelectItemBuilder = Widget Function(BuildContext context, String item);

bool _usesSystemAdaptiveTextSelectionToolbar() {
  if (kIsWeb) {
    return false;
  }

  return switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.android => true,
    TargetPlatform.fuchsia || TargetPlatform.linux || TargetPlatform.macOS || TargetPlatform.windows => false,
  };
}

Widget _adaptiveEditableTextContextMenuBuilder(BuildContext context, EditableTextState editableTextState) {
  return TextFieldTapRegion(
    groupId: editableTextState.widget.groupId,
    child: AdaptiveTextSelectionToolbar.editableText(editableTextState: editableTextState),
  );
}

TapRegionCallback _adaptiveInputOnTapOutside() {
  return (_) => FocusManager.instance.primaryFocus?.unfocus();
}

class MultiSelectController extends ValueNotifier<List<String>> {
  MultiSelectController({List<String> initialValue = const []}) : super(initialValue);

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  FutureOr<bool> add(String item) async {
    final canAdd = await canAddItem(item);

    if (canAdd && !_disposed && !value.contains(item)) {
      value = [...value, item];
      return true;
    }

    return false;
  }

  FutureOr<bool> canAddItem(String item) => true;

  void remove(String item) {
    value = value.where((e) => e != item).toList();
  }

  void removeLast() {
    if (value.isNotEmpty) {
      value = value.sublist(0, value.length - 1);
    }
  }

  void clear() {
    value = [];
  }
}

class MultiSelectAutocomplete extends StatefulWidget {
  const MultiSelectAutocomplete({
    super.key,
    AsyncSearch? search,
    this.progressiveSearch,
    this.cachedSearch,
    this.onChanged,
    this.onSubmitted,
    this.style,
    this.constraints,
    this.autofocus,
    this.focusNode,
    this.controller,
    this.textController,
    this.popoverController,
    this.placeholder,
    this.placeholderStyle,
    this.debounceDuration = const Duration(milliseconds: 300),
    this.minimumSearchLength = 2,
    this.initialValue,
    this.maxSelected,
    this.optionBuilder,
    this.selectedItemBuilder,
    this.unfocusOnSelection = false,
    this.onAdd,
    this.preferTypedValue,
    this.autoHighlight,
    this.itemHeight = 40,
  }) : assert((search == null) != (progressiveSearch == null)),
       _search = search;

  final AsyncSearch? _search;

  /// May publish partial results while slower lookups are still in flight.
  final ProgressiveSearch? progressiveSearch;

  /// Synchronous matches to display immediately, before debouncing remote work.
  final List<String> Function(String query)? cachedSearch;
  final bool unfocusOnSelection;
  final Future<bool> Function(String item)? onAdd;
  final bool Function(String query)? preferTypedValue;
  final bool Function(String item)? autoHighlight;
  final double itemHeight;

  Future<List<String>> search(String query, {ValueChanged<List<String>>? publish}) =>
      _search?.call(query) ?? progressiveSearch!(query, publish ?? (_) {});
  final ValueChanged<List<String>>? onChanged;

  /// Submits the form on Enter or Done once any pending selection succeeds.
  /// Tapping a suggestion only changes the selection.
  final VoidCallback? onSubmitted;
  final TextStyle? style;
  final BoxConstraints? constraints;
  final bool? autofocus;
  final FocusNode? focusNode;
  final MultiSelectController? controller;
  final TextEditingController? textController;
  final ShadPopoverController? popoverController;
  final Widget? placeholder;
  final TextStyle? placeholderStyle;
  final List<String>? initialValue;
  final Duration debounceDuration;
  final int minimumSearchLength;
  final int? maxSelected;
  final MultiSelectItemBuilder? optionBuilder;
  final MultiSelectItemBuilder? selectedItemBuilder;

  @override
  State createState() => _MultiSelectAutocompleteState();
}

enum _SearchStatus { loading, ready, failed }

class _MultiSelectAutocompleteState extends State<MultiSelectAutocomplete> {
  final editableTextKey = GlobalKey<EditableTextState>();
  final tapRegionGroupId = Object();
  final dropdownMenuItems = ValueNotifier<List<String>>([]);
  final selectedOption = ValueNotifier<int>(0);

  late final popoverController = widget.popoverController ?? ShadPopoverController();
  late final controller = widget.controller ?? MultiSelectController();
  late final textController = widget.textController ?? TextEditingController();
  late final focusNode = widget.focusNode ?? FocusNode();

  Timer? debounceTimer;
  final overlay = OverlayPortalController();
  final scrollController = ScrollController();
  final status = ValueNotifier<_SearchStatus>(_SearchStatus.ready);
  String? lastQuery;
  bool _navigated = false;
  bool _isOffstageMeasurement = false;
  int seq = 0;

  static const Map<ShortcutActivator, Intent> appleShortcuts = {
    SingleActivator(LogicalKeyboardKey.arrowUp, meta: true): MoveToFirstIntent(),
    SingleActivator(LogicalKeyboardKey.arrowDown, meta: true): MoveToLastIntent(),
  };

  static const Map<ShortcutActivator, Intent> nonAppleShortcuts = {
    SingleActivator(LogicalKeyboardKey.arrowUp, control: true): MoveToFirstIntent(),
    SingleActivator(LogicalKeyboardKey.arrowDown, control: true): MoveToLastIntent(),
  };

  static const Map<ShortcutActivator, Intent> commonShortcuts = {
    SingleActivator(LogicalKeyboardKey.arrowDown): MoveDownIntent(),
    SingleActivator(LogicalKeyboardKey.arrowUp): MoveUpIntent(),
    SingleActivator(LogicalKeyboardKey.enter): SubmitTextIntent(),
    SingleActivator(LogicalKeyboardKey.backspace): DeleteLastItemIntent(),
    SingleActivator(LogicalKeyboardKey.escape): ClosePopoverIntent(),
  };

  static Map<ShortcutActivator, Intent> get shortcuts => {
    ...commonShortcuts,
    ...switch (defaultTargetPlatform) {
      TargetPlatform.iOS => appleShortcuts,
      TargetPlatform.macOS => appleShortcuts,
      TargetPlatform.android => nonAppleShortcuts,
      TargetPlatform.linux => nonAppleShortcuts,
      TargetPlatform.windows => nonAppleShortcuts,
      TargetPlatform.fuchsia => nonAppleShortcuts,
    },
  };

  late final actions = <Type, Action<Intent>>{
    ClosePopoverIntent: CallbackAction<ClosePopoverIntent>(
      onInvoke: (_) {
        closeMenu();
        return null;
      },
    ),
    DeleteLastItemIntent: DeleteLastItemAction(() => textController.text.isEmpty && controller.value.isNotEmpty, removeLastIfInputEmpty),
    SubmitTextIntent: SubmitTextAction(submit),
    MoveDownIntent: MoveDownAction(selectedOption, dropdownMenuItems),
    MoveUpIntent: MoveUpAction(selectedOption, dropdownMenuItems),
    MoveToFirstIntent: MoveToFirstAction(selectedOption, dropdownMenuItems),
    MoveToLastIntent: MoveToLastAction(selectedOption, dropdownMenuItems),
  };

  void submit() {
    final text = textController.text.trim();
    final items = dropdownMenuItems.value;
    final index = selectedOption.value;
    // Submitting an empty field should not select a suggestion by default.
    final selectOnlyItem = widget.onSubmitted == null && status.value == _SearchStatus.ready && items.length == 1;
    if (!_navigated && widget.preferTypedValue?.call(text) == true) {
      add(text, submit: true);
    } else if (popoverController.isOpen && index >= 0 && index < items.length && (text.isNotEmpty || _navigated || selectOnlyItem)) {
      add(items[index], submit: true);
    } else if (widget.preferTypedValue == null && text.isNotEmpty) {
      add(text, submit: true);
    } else if (widget.onSubmitted case final onSubmitted?) {
      closeMenu();
      onSubmitted();
    }
  }

  Future<void> add(String value, {bool submit = false}) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    final originalText = textController.text;
    closeMenu();
    final added = await (widget.onAdd?.call(trimmed) ?? controller.add(trimmed));
    if (!added || !mounted) return;

    final maxSelected = widget.maxSelected;
    if (maxSelected != null && controller.value.length > maxSelected) {
      controller.value = controller.value.sublist(controller.value.length - maxSelected);
    }
    if (textController.text == originalText) {
      textController.clear();
    }
    if (widget.unfocusOnSelection && textController.text.isEmpty) {
      focusNode.unfocus();
    }
    if (submit) widget.onSubmitted?.call();
  }

  void remove(String value) {
    controller.remove(value);
    focusNode.requestFocus();
  }

  void removeLastIfInputEmpty() {
    controller.removeLast();
    focusNode.requestFocus();
  }

  void onFocusChanged() {
    if (focusNode.hasFocus) {
      onTextChanged(force: true);
    } else {
      closeMenu();
    }
  }

  void cancelSearch() {
    ++seq;
    debounceTimer?.cancel();
    dropdownMenuItems.value = const [];
    _navigated = false;
    selectedOption.value = 0;
  }

  void closeMenu() {
    if (popoverController.isOpen) {
      popoverController.hide();
    } else {
      cancelSearch();
    }
  }

  void onTextChanged({bool force = false}) {
    if (_isOffstageMeasurement || !focusNode.hasFocus) return;
    final query = textController.text.trim();
    if (!force && query == lastQuery) return;
    lastQuery = query;

    // Invalidate old results now, including replies that arrive during debounce.
    if (query.length < widget.minimumSearchLength || (!force && query.isEmpty)) {
      closeMenu();
      return;
    }
    cancelSearch();
    final request = seq;
    status.value = _SearchStatus.loading;
    if (scrollController.hasClients) scrollController.jumpTo(0);
    final cached = widget.cachedSearch?.call(query);
    if (cached != null && cached.isNotEmpty) publish(cached);
    debounceTimer = Timer(query.isEmpty ? Duration.zero : widget.debounceDuration, () => invokeSearch(query, request));
  }

  void publish(List<String> results) {
    final selected = controller.value.map((item) => item.toLowerCase()).toSet();
    final filtered = results.where((e) => !selected.contains(e.toLowerCase())).toList();
    final oldItems = dropdownMenuItems.value;
    final highlighted = _navigated && selectedOption.value >= 0 && oldItems.isNotEmpty ? oldItems[selectedOption.value] : null;
    final retained = highlighted == null ? -1 : filtered.indexOf(highlighted);
    final initial = filtered.isNotEmpty && widget.autoHighlight?.call(filtered.first) == false ? -1 : 0;
    dropdownMenuItems.value = filtered;
    selectedOption.value = retained < 0 ? initial : retained;
    _navigated = retained >= 0;
    if (filtered.isNotEmpty) popoverController.show();
  }

  Future<void> invokeSearch(String query, int request) async {
    bool current() => mounted && seq == request && !_isOffstageMeasurement && focusNode.hasFocus;
    if (!current()) return;
    if (query.isNotEmpty && widget.progressiveSearch != null) popoverController.show();
    try {
      final results = await widget.search(
        query,
        publish: (items) {
          if (current()) publish(items);
        },
      );
      if (!current()) return;
      publish(results);
      status.value = _SearchStatus.ready;
      if (dropdownMenuItems.value.isEmpty && (query.isEmpty || widget.progressiveSearch == null)) closeMenu();
    } on Exception {
      if (!current()) return;
      status.value = _SearchStatus.failed;
      popoverController.show();
    }
  }

  void onMenuChanged() {
    if (popoverController.isOpen) {
      overlay.show();
    } else {
      overlay.hide();
      cancelSearch();
    }
  }

  void scrollToSelection() {
    if (!scrollController.hasClients || dropdownMenuItems.value.isEmpty || selectedOption.value < 0) return;
    _navigated = true;
    final position = scrollController.position;
    final top = selectedOption.value * widget.itemHeight;
    final bottom = top + widget.itemHeight + 8;
    if (top < position.pixels) {
      scrollController.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      scrollController.jumpTo(min(position.maxScrollExtent, bottom - position.viewportDimension));
    }
  }

  void invokeOnChanged() {
    widget.onChanged?.call(List.unmodifiable(controller.value));
  }

  @override
  void initState() {
    super.initState();

    textController.addListener(onTextChanged);
    focusNode.addListener(onFocusChanged);
    popoverController.addListener(onMenuChanged);
    selectedOption.addListener(scrollToSelection);

    if (widget.initialValue != null) {
      controller.value = widget.initialValue!;
    }

    controller.addListener(invokeOnChanged);
  }

  @override
  void dispose() {
    debounceTimer?.cancel();
    textController.removeListener(onTextChanged);
    focusNode.removeListener(onFocusChanged);
    popoverController.removeListener(onMenuChanged);
    scrollController.dispose();
    status.dispose();
    controller.removeListener(invokeOnChanged);

    if (widget.popoverController == null) {
      popoverController.dispose();
    }
    if (widget.textController == null) {
      textController.dispose();
    }
    if (widget.focusNode == null) {
      focusNode.dispose();
    }
    if (widget.controller == null) {
      controller.dispose();
    }

    dropdownMenuItems.dispose();
    selectedOption.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final nearestOffstage = context.findAncestorWidgetOfExactType<Offstage>();
    final nextIsOffstageMeasurement = nearestOffstage?.offstage ?? false;
    if (_isOffstageMeasurement == nextIsOffstageMeasurement) {
      return;
    }

    _isOffstageMeasurement = nextIsOffstageMeasurement;
    if (_isOffstageMeasurement) closeMenu();
  }

  Widget _buildStatus(BuildContext context, bool empty) {
    final theme = ShadTheme.of(context);
    final failed = status.value == _SearchStatus.failed;
    final message = switch (status.value) {
      _SearchStatus.loading => 'Searching…',
      _SearchStatus.ready => 'No matches',
      _SearchStatus.failed => empty ? 'Search failed' : 'Some results unavailable',
    };
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: theme.textTheme.muted, overflow: TextOverflow.ellipsis),
          ),
          if (failed) ShadButton.ghost(onPressed: () => onTextChanged(force: true), child: const Text('Retry')),
        ],
      ),
    );
  }

  Widget _buildOption(BuildContext context, String option, bool highlighted, TextStyle effectiveTextStyle) {
    final theme = ShadTheme.of(context);
    final cs = theme.colorScheme;
    final hoveredBackgroundColor = theme.optionTheme.hoveredBackgroundColor;

    return ShadGestureDetector(
      key: ValueKey(option),
      cursor: SystemMouseCursors.click,
      onTap: () {
        if (dropdownMenuItems.value.contains(option)) add(option);
      },
      child: Container(
        height: widget.itemHeight,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: highlighted ? hoveredBackgroundColor : Colors.transparent, borderRadius: BorderRadius.circular(4)),
        child: IconTheme(
          data: IconThemeData(color: cs.popoverForeground, size: 16),
          child: DefaultTextStyle(
            style: effectiveTextStyle.copyWith(color: cs.popoverForeground),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: widget.optionBuilder?.call(context, option) ?? Text(option, overflow: TextOverflow.ellipsis),
          ),
        ),
      ),
    );
  }

  Widget _buildSuggestions(BuildContext context, OverlayChildLayoutInfo info, TextStyle effectiveTextStyle) {
    final cs = ShadTheme.of(context).colorScheme;
    final rect = MatrixUtils.transformRect(info.childPaintTransform, Offset.zero & info.childSize);
    final padding = MediaQuery.paddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final viewport = info.overlaySize;
    const gap = 6.0;
    final above = rect.top - padding.top - 2 * gap;
    final below = viewport.height - max(keyboard, padding.bottom) - rect.bottom - 2 * gap;
    final width = min(max(300.0, rect.width), viewport.width - 2 * gap);
    if (width <= 0 || max(above, below) <= 0) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([dropdownMenuItems, status]),
      builder: (context, _) {
        final items = dropdownMenuItems.value;
        final failed = status.value == _SearchStatus.failed;
        final showMessage = failed || items.isEmpty;
        final desiredHeight = min(360.0, items.length * widget.itemHeight + (showMessage ? 44 : 0) + 10);
        final upwards = below < desiredHeight && above > below;
        final height = min(desiredHeight, upwards ? above : below);
        return Stack(
          children: [
            Positioned(
              top: upwards ? rect.top - height - gap : rect.bottom + gap,
              left: rect.left.clamp(gap, viewport.width - width - gap),
              width: width,
              height: height,
              child: TextFieldTapRegion(
                groupId: tapRegionGroupId,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: cs.popover,
                    border: Border.all(color: cs.border),
                    borderRadius: BorderRadius.circular(6),
                    boxShadow: const [BoxShadow(color: Color(0x1A000000), offset: Offset(0, 4), blurRadius: 12)],
                  ),
                  child: Focus(
                    canRequestFocus: false,
                    descendantsAreFocusable: false,
                    child: ValueListenableBuilder<int>(
                      valueListenable: selectedOption,
                      builder: (context, selected, _) => ListView.builder(
                        controller: scrollController,
                        padding: const EdgeInsets.all(4),
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
                        itemCount: items.length + (showMessage ? 1 : 0),
                        itemBuilder: (context, index) => index == items.length
                            ? _buildStatus(context, items.isEmpty)
                            : _buildOption(context, items[index], index == selected, effectiveTextStyle),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ShadTheme.of(context);
    final cs = theme.colorScheme;
    final usesSystemAdaptiveToolbar = _usesSystemAdaptiveTextSelectionToolbar();

    final effectiveTextStyle = theme.textTheme.muted
        .copyWith(color: theme.colorScheme.foreground)
        .merge(theme.inputTheme.style)
        .merge(widget.style);
    final textScaler = MediaQuery.textScalerOf(context);
    final effectivePlaceholderStyle = theme.textTheme.muted
        .merge(theme.inputTheme.placeholderStyle)
        .merge(widget.placeholderStyle)
        .fallback(color: theme.colorScheme.mutedForeground);

    final maxFontSize = max(
      (effectivePlaceholderStyle.fontSize ?? 0) * (effectivePlaceholderStyle.height ?? 0),
      (effectiveTextStyle.fontSize ?? 0) * (effectiveTextStyle.height ?? 0),
    );
    final maxFontSizeScaled = textScaler.scale(maxFontSize);
    final effectiveConstraints = widget.constraints ?? theme.inputTheme.constraints ?? BoxConstraints(minHeight: maxFontSizeScaled);
    final cursorColor = theme.inputTheme.cursorColor ?? cs.primary;

    return Align(
      alignment: Alignment.topLeft,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: effectiveConstraints,
        child: ShadGestureDetector(
          cursor: SystemMouseCursors.text,
          onTap: () {
            if (focusNode.hasFocus && !popoverController.isOpen) {
              onTextChanged(force: true);
            } else {
              focusNode.requestFocus();
            }
          },
          child: OverlayPortal.overlayChildLayoutBuilder(
            controller: overlay,
            overlayChildBuilder: (context, info) => _buildSuggestions(context, info, effectiveTextStyle),
            child: ListenableBuilder(
              listenable: focusNode,
              builder: (context, child) => ShadDecorator(
                decoration: theme.inputTheme.decoration,
                focused: focusNode.hasFocus,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: ValueListenableBuilder<List<String>>(
                    valueListenable: controller,
                    builder: (context, selected, child) {
                      return LayoutBuilder(
                        builder: (context, constraints) {
                          final maxLineWidth = constraints.maxWidth;

                          return Stack(
                            children: [
                              if (selected.isEmpty && widget.placeholder != null)
                                ValueListenableBuilder<TextEditingValue>(
                                  valueListenable: textController,
                                  builder: (context, value, child) => Positioned.fill(
                                    child: value.text.isEmpty
                                        ? IgnorePointer(
                                            child: DefaultTextStyle(style: effectivePlaceholderStyle, child: widget.placeholder!),
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                ),
                              Align(
                                alignment: Alignment.centerLeft,
                                heightFactor: 1,
                                child: Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    for (final item in selected)
                                      ShadBadge(
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          spacing: 4,
                                          children: [
                                            Flexible(
                                              child: DefaultTextStyle(
                                                style: effectiveTextStyle.copyWith(color: cs.background),
                                                child:
                                                    widget.selectedItemBuilder?.call(context, item) ??
                                                    Text(item, overflow: TextOverflow.ellipsis),
                                              ),
                                            ),
                                            ShadGestureDetector(
                                              cursor: SystemMouseCursors.click,
                                              onTap: () => remove(item),
                                              child: Icon(LucideIcons.x, size: 16, color: cs.background),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ConstrainedBox(
                                      constraints: BoxConstraints(minWidth: 24, maxWidth: maxLineWidth),
                                      child: IntrinsicWidth(
                                        child: TextFieldTapRegion(
                                          groupId: tapRegionGroupId,
                                          child: Shortcuts(
                                            shortcuts: shortcuts,
                                            child: Actions(
                                              actions: actions,
                                              child: EditableText(
                                                key: editableTextKey,
                                                autofillHints: null,
                                                autocorrect: false,
                                                enableSuggestions: false,
                                                autofocus: _isOffstageMeasurement ? false : (widget.autofocus ?? false),
                                                backgroundCursorColor: const Color(0xFF9E9E9E),
                                                cursorColor: cursorColor,
                                                style: effectiveTextStyle,
                                                controller: textController,
                                                focusNode: focusNode,
                                                groupId: tapRegionGroupId,
                                                contextMenuBuilder: usesSystemAdaptiveToolbar
                                                    ? _adaptiveEditableTextContextMenuBuilder
                                                    : null,
                                                onTapOutside: _adaptiveInputOnTapOutside(),
                                                onEditingComplete: () {},
                                                onSubmitted: (_) => submit(),
                                                selectionColor: focusNode.hasFocus ? theme.colorScheme.selection : null,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ClosePopoverIntent extends Intent {
  const ClosePopoverIntent();
}

class DeleteLastItemIntent extends Intent {
  const DeleteLastItemIntent();
}

class SubmitTextIntent extends Intent {
  const SubmitTextIntent();
}

class MoveDownIntent extends Intent {
  const MoveDownIntent();
}

class MoveUpIntent extends Intent {
  const MoveUpIntent();
}

class MoveToFirstIntent extends Intent {
  const MoveToFirstIntent();
}

class MoveToLastIntent extends Intent {
  const MoveToLastIntent();
}

class SubmitTextAction extends Action<SubmitTextIntent> {
  SubmitTextAction(this.onSubmit);

  final VoidCallback onSubmit;

  @override
  Object? invoke(covariant SubmitTextIntent intent) {
    onSubmit();
    return null;
  }
}

class ClosePopoverAction extends Action<ClosePopoverIntent> {
  ClosePopoverAction(this.popoverController);

  final ShadPopoverController popoverController;

  @override
  Object? invoke(covariant ClosePopoverIntent intent) {
    if (popoverController.isOpen) {
      popoverController.hide();
    }

    return null;
  }
}

class DeleteLastItemAction extends Action<DeleteLastItemIntent> {
  DeleteLastItemAction(this.shouldDelete, this.onDelete);

  final bool Function() shouldDelete;
  final VoidCallback onDelete;

  @override
  Object? invoke(covariant DeleteLastItemIntent intent) {
    if (shouldDelete()) {
      onDelete();
      return null;
    }

    return Actions.invoke(primaryFocus!.context!, const DeleteCharacterIntent(forward: false));
  }
}

class MoveDownAction extends Action<MoveDownIntent> {
  MoveDownAction(this.selectedOption, this.dropdownMenuItems);

  final ValueNotifier<int> selectedOption;
  final ValueNotifier<List<String>> dropdownMenuItems;

  @override
  Object? invoke(covariant MoveDownIntent intent) {
    selectedOption.value = min(selectedOption.value + 1, max(0, dropdownMenuItems.value.length - 1));
    return null;
  }
}

class MoveUpAction extends Action<MoveUpIntent> {
  MoveUpAction(this.selectedOption, this.dropdownMenuItems);

  final ValueNotifier<int> selectedOption;
  final ValueNotifier<List<String>> dropdownMenuItems;

  @override
  Object? invoke(covariant MoveUpIntent intent) {
    selectedOption.value = max(0, selectedOption.value - 1);
    return null;
  }
}

class MoveToFirstAction extends Action<MoveToFirstIntent> {
  MoveToFirstAction(this.selectedOption, this.dropdownMenuItems);

  final ValueNotifier<int> selectedOption;
  final ValueNotifier<List<String>> dropdownMenuItems;

  @override
  Object? invoke(covariant MoveToFirstIntent intent) {
    if (dropdownMenuItems.value.isNotEmpty) {
      selectedOption.value = 0;
    }
    return null;
  }
}

class MoveToLastAction extends Action<MoveToLastIntent> {
  MoveToLastAction(this.selectedOption, this.dropdownMenuItems);

  final ValueNotifier<int> selectedOption;
  final ValueNotifier<List<String>> dropdownMenuItems;

  @override
  Object? invoke(covariant MoveToLastIntent intent) {
    if (dropdownMenuItems.value.isNotEmpty) {
      selectedOption.value = dropdownMenuItems.value.length - 1;
    }
    return null;
  }
}
