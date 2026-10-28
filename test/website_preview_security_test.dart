@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshagent_flutter_shadcn/storage/powerboards/components/files/pb_website_preview_document.dart';
import 'package:meshagent_flutter_shadcn/storage/powerboards/components/files/pb_website_preview_frame_web.dart';
import 'package:web/web.dart' as web;

// Flutter's widget test harness does not mount platform views. Capture the
// actual production factory, then attach its iframe to the browser document.
class _PreviewRegistry implements ui_web.PlatformViewRegistry {
  final factories = <String, Function>{};

  @override
  bool registerViewFactory(String viewType, Function viewFactory, {bool isVisible = true}) {
    factories[viewType] = viewFactory;
    return true;
  }

  @override
  Object getViewById(int viewId) => throw UnsupportedError('Views are mounted by the test');

  web.HTMLIFrameElement create(String type) => (factories[type]! as web.HTMLIFrameElement Function(int))(0);
}

class _Probe {
  _Probe() {
    listener = ((web.Event event) {
      final data = (event as web.MessageEvent).data;
      if (data != null && data.isA<JSString>()) {
        final text = (data as JSString).toDart;
        if (text.startsWith('{"previewProbe":')) {
          messages.add(jsonDecode(text) as Map<String, dynamic>);
        }
      }
    }).toJS;
    web.window.addEventListener('message', listener);
  }

  final messages = StreamController<Map<String, dynamic>>();
  late final iterator = StreamIterator(messages.stream);
  late final JSFunction listener;

  Future<Map<String, dynamic>> next() async {
    expect(await iterator.moveNext().timeout(const Duration(seconds: 10)), isTrue);
    return iterator.current;
  }

  Future<void> close() async {
    web.window.removeEventListener('message', listener);
    await iterator.cancel();
    await messages.close();
  }
}

const _accessProbe = '''
<body><script>
const result = {previewProbe: 'access', scriptsRun: true};
try { result.parentDom = !!parent.document.body; } catch (_) { result.parentDom = false; }
try { result.parentStorage = parent.localStorage.getItem('preview-test-token'); } catch (_) { result.parentStorage = null; }
try { result.ownStorage = localStorage.getItem('preview-test-token'); } catch (_) { result.ownStorage = null; }
try { result.frameAccessible = !!window.frameElement; } catch (_) { result.frameAccessible = false; }
parent.postMessage(JSON.stringify(result), '*');
const nested = document.createElement('iframe');
nested.setAttribute('sandbox', 'allow-scripts allow-same-origin');
nested.srcdoc = '<scr' + 'ipt>let allowed = false; try { allowed = !!parent.parent.document.body; } catch (_) {} parent.parent.postMessage(JSON.stringify({previewProbe: "nested", parentDom: allowed}), "*");</scr' + 'ipt>';
document.body.append(nested);
</script></body>
''';

String _page(String name, String link) =>
    '''
<html><body><h1 id="target">$name</h1><a id="next" href="$link">Next</a>
<script>
window.addEventListener('message', function (event) {
  if (event.data === 'next') document.getElementById('next').click();
});
setTimeout(function () {
  parent.postMessage(JSON.stringify({previewProbe: '$name', hash: location.hash}), '*');
}, 100);
</script></body></html>
''';

void main() {
  late _PreviewRegistry registry;
  setUp(() {
    registry = _PreviewRegistry();
    ui_web.debugOverridePlatformViewRegistry(registry);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (_) async => null,
    );
  });
  tearDown(() {
    ui_web.debugOverridePlatformViewRegistry(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
  });

  Future<web.HTMLIFrameElement> frame(WidgetTester tester, {String? html, Uri? url}) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PbWebsitePreviewFrame(htmlDocument: html, url: url),
      ),
    );
    await tester.pump();
    return registry.create(tester.widget<HtmlElementView>(find.byType(HtmlElementView)).viewType);
  }

  testWidgets('inline preview scripts cannot access app DOM or storage', (tester) async {
    final iframe = await frame(tester, html: _accessProbe);
    await tester.runAsync(() async {
      final probe = _Probe();
      web.window.localStorage.setItem('preview-test-token', 'test-only-secret');
      try {
        web.document.body!.append(iframe);
        final result = await probe.next();
        expect(result['scriptsRun'], isTrue);
        expect(result['parentDom'], isFalse);
        expect(result['parentStorage'], isNull);
        expect(result['ownStorage'], isNull);
        expect(result['frameAccessible'], isFalse);
        final nested = await probe.next();
        expect(nested['previewProbe'], 'nested');
        expect(nested['parentDom'], isFalse);
      } finally {
        iframe.remove();
        web.window.localStorage.removeItem('preview-test-token');
        await probe.close();
      }
    });
  });

  testWidgets('inline pages navigate and restore fragments without origin storage', (tester) async {
    final pageA = _page('a', 'b.html#target');
    final document = buildPbWebsitePreviewHtml(
      entryPath: 'site/index.html',
      html: pageA,
      textContentByPath: {'site/index.html': pageA, 'site/b.html': _page('b', 'index.html')},
      urlByPath: const {},
    );
    final iframe = await frame(tester, html: document);
    await tester.runAsync(() async {
      final probe = _Probe();
      try {
        web.document.body!.append(iframe);
        expect((await probe.next())['previewProbe'], 'a');
        iframe.contentWindow!.postMessage('next'.toJS, '*'.toJS);
        final pageB = await probe.next();
        expect(pageB['previewProbe'], 'b');
        expect(pageB['hash'], '#target');
        iframe.contentWindow!.postMessage('next'.toJS, '*'.toJS);
        expect((await probe.next())['previewProbe'], 'a');
      } finally {
        iframe.remove();
        await probe.close();
      }
    });
  });

  testWidgets('changing URL mode to inline mode restores origin isolation', (tester) async {
    final published = await frame(tester, html: _accessProbe, url: Uri.parse('https://preview.example.test/'));
    expect(published.src, 'https://preview.example.test/');
    expect(published.sandbox.contains('allow-same-origin'), isTrue);
    final inline = await frame(tester, html: _accessProbe);
    expect(inline.sandbox.contains('allow-same-origin'), isFalse);
    final sameOrigin = await frame(tester, url: Uri.parse(web.window.location.href));
    expect(sameOrigin.sandbox.contains('allow-same-origin'), isFalse);
    for (final url in [Uri.parse('javascript:void(0)'), Uri.parse('data:text/html,preview'), Uri.parse('/preview')]) {
      expect((await frame(tester, url: url)).sandbox.contains('allow-same-origin'), isFalse);
    }
  });
}
