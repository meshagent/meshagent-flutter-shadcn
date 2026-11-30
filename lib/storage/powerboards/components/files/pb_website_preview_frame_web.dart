import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import 'pb_file_preview_menu_scope.dart';
import 'pb_website_preview_storage_web.dart';

class PbWebsitePreviewFrame extends StatefulWidget {
  const PbWebsitePreviewFrame({super.key, this.htmlDocument, this.url, this.storageScope}) : assert(htmlDocument != null || url != null);

  final String? htmlDocument;
  final Uri? url;

  /// Trusted account/site identity. Omit for storage limited to this frame.
  final String? storageScope;

  @override
  State<PbWebsitePreviewFrame> createState() => _PbWebsitePreviewFrameState();
}

class _PbWebsitePreviewFrameState extends State<PbWebsitePreviewFrame> {
  static int _nextViewId = 0;

  web.HTMLIFrameElement? _iframe;
  PbWebsitePreviewStorage? _storage;
  bool _pointerEventsEnabled = true;
  late String _viewType = _registerViewType(htmlDocument: widget.htmlDocument, url: widget.url);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _setPointerEventsEnabled(!PbFilePreviewMenuScope.menuOpen(context));
  }

  @override
  void didUpdateWidget(covariant PbWebsitePreviewFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.htmlDocument != widget.htmlDocument || oldWidget.url != widget.url || oldWidget.storageScope != widget.storageScope) {
      _storage?.dispose();
      _storage = null;
      _viewType = _registerViewType(htmlDocument: widget.htmlDocument, url: widget.url);
    }
  }

  String _registerViewType({required String? htmlDocument, required Uri? url}) {
    final viewType = 'pb-website-preview-${_nextViewId++}';
    final storageScope = widget.storageScope;
    ui_web.platformViewRegistry.registerViewFactory(viewType, (viewId) {
      _storage?.dispose();
      _storage = null;
      final iframe = web.HTMLIFrameElement()
        ..style.border = '0'
        ..style.width = '100%'
        ..style.height = '100%'
        ..style.backgroundColor = 'white';
      // Inline and app-origin content must not inherit the application's origin.
      final hasSeparateOrigin =
          url != null &&
          (url.scheme == 'https' || url.scheme == 'http') &&
          url.hasAuthority &&
          url.host.isNotEmpty &&
          web.URL(url.toString()).origin != web.window.location.origin;
      iframe.setAttribute(
        'sandbox',
        '${hasSeparateOrigin ? 'allow-same-origin ' : ''}allow-scripts allow-forms allow-popups allow-popups-to-escape-sandbox',
      );
      if (url != null) {
        iframe.src = url.toString();
      } else {
        final storage = PbWebsitePreviewStorage(iframe: iframe, scope: storageScope);
        _storage = storage;
        iframe.srcdoc = storage.wrap(htmlDocument ?? '').toJS;
      }
      _iframe = iframe;
      _applyPointerEvents();
      return iframe;
    });
    return viewType;
  }

  @override
  void dispose() {
    _storage?.dispose();
    super.dispose();
  }

  void _setPointerEventsEnabled(bool enabled) {
    if (_pointerEventsEnabled == enabled) {
      return;
    }
    _pointerEventsEnabled = enabled;
    _applyPointerEvents();
  }

  void _applyPointerEvents() {
    _iframe?.style.pointerEvents = _pointerEventsEnabled ? 'auto' : 'none';
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(key: ValueKey<String>(_viewType), viewType: _viewType);
  }
}
