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

String _storageProbe(String script) => '<script>\n$script\n</script>';

String _storageRecordKey(String scope, String kind) => 'pb:website-preview:v1:${base64Url.encode(utf8.encode(scope))}:$kind';

Future<void> _waitForStorage(String scope, String kind, String key, String value) async {
  final storage = kind == 'local' ? web.window.localStorage : web.window.sessionStorage;
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final raw = storage.getItem(_storageRecordKey(scope, kind));
    if (raw != null && (jsonDecode(raw) as Map<String, dynamic>)[key] == value) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Preview $kind storage was not saved');
}

void _clearStorage(String scope) {
  web.window.localStorage.removeItem(_storageRecordKey(scope, 'local'));
  web.window.sessionStorage.removeItem(_storageRecordKey(scope, 'session'));
}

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

  Future<web.HTMLIFrameElement> frame(WidgetTester tester, {String? html, Uri? url, String? storageScope}) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PbWebsitePreviewFrame(htmlDocument: html, url: url, storageScope: storageScope),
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

  testWidgets('preview storage supports methods and properties without exposing app keys', (tester) async {
    const scope = 'storage-methods';
    _clearStorage(scope);
    final iframe = await frame(
      tester,
      storageScope: scope,
      html: _storageProbe(r'''
const result = {previewProbe: 'storage'};
result.appToken = localStorage.getItem('preview-test-token');
for (const storage of [localStorage, sessionStorage]) {
  storage.setItem('text', 'hello');
  storage.counter = 42;
  storage.setItem('__proto__', 'literal');
  result[storage === localStorage ? 'local' : 'session'] = {
    text: storage.getItem('text'), counter: storage.counter,
    prototype: storage.getItem('__proto__'), length: storage.length,
    first: storage.key(0), absent: storage.key(99), keys: Object.keys(storage),
  };
  delete storage.counter;
  storage.removeItem('text');
  storage.clear();
  if (storage.length !== 0) throw new Error('clear failed');
  storage.setItem('preview-test-token', 'preview-only');
}
parent.postMessage(JSON.stringify(result), '*');
'''),
    );
    await tester.runAsync(() async {
      final probe = _Probe();
      web.window.localStorage.setItem('preview-test-token', 'app-only-secret');
      web.window.sessionStorage.setItem('preview-test-token', 'app-only-session');
      try {
        web.document.body!.append(iframe);
        final result = await probe.next();
        expect(result['appToken'], isNull);
        for (final kind in ['local', 'session']) {
          expect(result[kind], {
            'text': 'hello',
            'counter': '42',
            'prototype': 'literal',
            'length': 3,
            'first': 'text',
            'absent': null,
            'keys': ['text', 'counter', '__proto__'],
          });
          await _waitForStorage(scope, kind, 'preview-test-token', 'preview-only');
        }
        expect(web.window.localStorage.getItem('preview-test-token'), 'app-only-secret');
        expect(web.window.sessionStorage.getItem('preview-test-token'), 'app-only-session');
      } finally {
        iframe.remove();
        _clearStorage(scope);
        web.window.localStorage.removeItem('preview-test-token');
        web.window.sessionStorage.removeItem('preview-test-token');
        await probe.close();
      }
    });
  });

  testWidgets('storage survives iframe reloads and page navigation', (tester) async {
    const scope = 'storage-navigation';
    _clearStorage(scope);
    const pageA = r'''<html><body><a id="next" href="b.html">Next</a><script>
const visits = Number(localStorage.getItem('visits') || 0) + 1;
localStorage.setItem('visits', visits);
sessionStorage.setItem('tab', 'same-tab');
window.addEventListener('message', event => {
  if (event.data === 'next') document.getElementById('next').click();
});
parent.postMessage(JSON.stringify({previewProbe: 'a', visits}), '*');
</script></body></html>''';
    const pageB = r'''<html><body><script>
parent.postMessage(JSON.stringify({previewProbe: 'b', visits: localStorage.visits, tab: sessionStorage.tab}), '*');
localStorage.setItem('after-navigation', 'saved');
</script></body></html>''';
    final iframe = await frame(
      tester,
      storageScope: scope,
      html: buildPbWebsitePreviewHtml(
        entryPath: 'site/index.html',
        html: pageA,
        textContentByPath: const {'site/index.html': pageA, 'site/b.html': pageB},
        urlByPath: const {},
      ),
    );
    await tester.runAsync(() async {
      final probe = _Probe();
      try {
        web.document.body!.append(iframe);
        expect((await probe.next())['visits'], 1);
        await _waitForStorage(scope, 'local', 'visits', '1');
        // Reload the original srcdoc: it must establish a fresh port.
        iframe.srcdoc = iframe.srcdoc;
        expect((await probe.next())['visits'], 2);
        iframe.contentWindow!.postMessage('next'.toJS, '*'.toJS);
        expect(await probe.next(), {'previewProbe': 'b', 'visits': '2', 'tab': 'same-tab'});
        await _waitForStorage(scope, 'local', 'after-navigation', 'saved');
      } finally {
        iframe.remove();
        _clearStorage(scope);
        await probe.close();
      }
    });
  });

  testWidgets('reopening a preview restores only its own account and site scope', (tester) async {
    const original = 'account-a/project-a/room-a/site-a';
    const other = 'account-b/project-a/room-a/site-a';
    _clearStorage(original);
    _clearStorage(other);
    final first = await frame(
      tester,
      storageScope: original,
      html: _storageProbe(r'''
localStorage.setItem('theme', 'dark');
sessionStorage.setItem('draft', 'unfinished');
parent.postMessage(JSON.stringify({previewProbe: 'saved'}), '*');
'''),
    );
    await tester.runAsync(() async {
      final probe = _Probe();
      try {
        web.document.body!.append(first);
        await probe.next();
        await _waitForStorage(original, 'local', 'theme', 'dark');
        await _waitForStorage(original, 'session', 'draft', 'unfinished');
      } finally {
        first.remove();
        await probe.close();
      }
    });
    for (final scope in [other, 'account-a/project-a/room-b/site-a', 'account-a/project-a/room-a/site-b', original]) {
      final reopened = await frame(
        tester,
        storageScope: scope,
        html: _storageProbe(r'''
parent.postMessage(JSON.stringify({previewProbe: 'restored', theme: localStorage.getItem('theme'), draft: sessionStorage.getItem('draft')}), '*');
'''),
      );
      await tester.runAsync(() async {
        final probe = _Probe();
        try {
          web.document.body!.append(reopened);
          expect(await probe.next(), {
            'previewProbe': 'restored',
            'theme': scope == original ? 'dark' : null,
            'draft': scope == original ? 'unfinished' : null,
          });
        } finally {
          reopened.remove();
          await probe.close();
        }
      });
    }
    _clearStorage(original);
    _clearStorage(other);
  });

  testWidgets('preview storage enforces a bounded quota without losing existing values', (tester) async {
    final iframe = await frame(
      tester,
      html: _storageProbe(r'''
localStorage.setItem('kept', 'value');
let failure;
try { localStorage.setItem('huge', 'a'.repeat(256 * 1024)); }
catch (error) { failure = error.name; }
parent.postMessage(JSON.stringify({previewProbe: 'quota', failure, kept: localStorage.kept, huge: localStorage.getItem('huge')}), '*');
'''),
    );
    await tester.runAsync(() async {
      final probe = _Probe();
      try {
        web.document.body!.append(iframe);
        expect(await probe.next(), {'previewProbe': 'quota', 'failure': 'QuotaExceededError', 'kept': 'value', 'huge': null});
      } finally {
        iframe.remove();
        await probe.close();
      }
    });
  });

  testWidgets('previews in the same scope receive changes while other tabs keep their own session storage', (tester) async {
    const scope = 'live-storage';
    _clearStorage(scope);
    final documents = [
      _storageProbe(r'''
window.addEventListener('message', event => {
  if (event.data === 'write') {
    localStorage.setItem('color', 'blue');
    sessionStorage.setItem('tab', 'original');
  }
});
parent.postMessage(JSON.stringify({previewProbe: 'writer-ready'}), '*');
'''),
      _storageProbe(r'''
window.addEventListener('storage', event => {
  parent.postMessage(JSON.stringify({previewProbe: 'change', key: event.key, value: event.newValue,
    local: event.storageArea === localStorage, tab: sessionStorage.getItem('tab')}), '*');
});
parent.postMessage(JSON.stringify({previewProbe: 'reader-ready'}), '*');
'''),
    ];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: [
            for (var i = 0; i < documents.length; i++)
              Expanded(
                child: PbWebsitePreviewFrame(key: ValueKey(i), htmlDocument: documents[i], storageScope: scope),
              ),
          ],
        ),
      ),
    );
    await tester.pump();
    final frames = tester
        .widgetList<HtmlElementView>(find.byType(HtmlElementView))
        .map((widget) => registry.create(widget.viewType))
        .toList();
    await tester.runAsync(() async {
      final probe = _Probe();
      web.Window? otherTab;
      try {
        for (final iframe in frames) {
          web.document.body!.append(iframe);
        }
        expect({(await probe.next())['previewProbe'], (await probe.next())['previewProbe']}, {'writer-ready', 'reader-ready'});
        frames.first.contentWindow!.postMessage('write'.toJS, '*'.toJS);
        final local = await probe.next();
        expect(local['key'], 'color');
        expect(local['value'], 'blue');
        expect(local['local'], isTrue);
        final session = await probe.next();
        expect(session['key'], 'tab');
        expect(session['tab'], 'original');
        expect(session['local'], isFalse);
        await _waitForStorage(scope, 'session', 'tab', 'original');

        // A real second top-level browsing context shares localStorage but
        // owns a separate sessionStorage, even when opened by this tab.
        otherTab = web.window.open('about:blank', '_blank');
        expect(otherTab, isNotNull);
        otherTab!.sessionStorage.setItem(_storageRecordKey(scope, 'session'), jsonEncode({'tab': 'other-tab'}));
        otherTab.localStorage.setItem(_storageRecordKey(scope, 'local'), jsonEncode({'color': 'green'}));
        final external = await probe.next();
        expect(external['key'], 'color');
        expect(external['value'], 'green');
        expect(external['tab'], 'original');
        expect(jsonDecode(web.window.sessionStorage.getItem(_storageRecordKey(scope, 'session'))!), {'tab': 'original'});
      } finally {
        otherTab?.close();
        for (final iframe in frames) {
          iframe.remove();
        }
        _clearStorage(scope);
        await probe.close();
      }
    });
  });

  testWidgets('a sibling frame cannot bootstrap preview storage even with its channel ID', (tester) async {
    final victim = await frame(
      tester,
      storageScope: 'victim',
      html: _storageProbe(r'''
parent.postMessage(JSON.stringify({previewProbe: 'victim-ready'}), '*');
'''),
    );
    final channel = RegExp(r'const channel = ("[^"]+");').firstMatch((victim.srcdoc as JSString).toDart)!.group(1)!;
    final attacker = web.HTMLIFrameElement();
    attacker.setAttribute('sandbox', 'allow-scripts');
    attacker.srcdoc = _storageProbe('''
let receivedStorage = false;
const {port1, port2} = new MessageChannel();
port1.onmessage = () => { receivedStorage = true; };
parent.postMessage($channel, '*', [port2]);
setTimeout(() => parent.postMessage(JSON.stringify({previewProbe: 'attacker', receivedStorage}), '*'), 100);
''').toJS;
    await tester.runAsync(() async {
      final probe = _Probe();
      try {
        web.document.body!.append(victim);
        expect((await probe.next())['previewProbe'], 'victim-ready');
        web.document.body!.append(attacker);
        expect(await probe.next(), {'previewProbe': 'attacker', 'receivedStorage': false});
      } finally {
        victim.remove();
        attacker.remove();
        _clearStorage('victim');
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
