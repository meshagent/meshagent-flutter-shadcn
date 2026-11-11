import 'dart:convert';
import 'dart:js_interop';

import 'package:uuid/uuid.dart';
import 'package:web/web.dart' as web;

// Bound both the bootstrap data and writes from untrusted preview scripts.
const _maxStorageLength = 256 * 1024;

/// Storage for an opaque-origin inline preview. The parent chooses the scope;
/// the child gets a port that can only mutate that scope, never arbitrary app
/// storage. The port also survives document.open/write preview navigation.
class PbWebsitePreviewStorage {
  PbWebsitePreviewStorage({required this.iframe, required String? scope})
    : _key = scope == null ? null : 'pb:website-preview:v1:${base64Url.encode(utf8.encode(scope))}' {
    _readyListener = ((web.Event event) {
      final message = event as web.MessageEvent;
      // Dart's overloaded == may access properties on a cross-origin Window.
      if (!message.source.strictEquals(iframe.contentWindow).toDart || message.origin != 'null') return;
      if (message.data == null || !message.data.isA<JSString>() || (message.data as JSString).toDart != _channelId) return;
      final channel = web.MessageChannel();
      _port?.close();
      _port = channel.port1;
      _port!.onmessage = ((web.MessageEvent event) => _receive(event.data)).toJS;
      var writable = true;
      var local = <String, String>{};
      var session = <String, String>{};
      try {
        local = _read('local');
        session = _read('session');
      } catch (_) {
        writable = false;
      }
      iframe.contentWindow!.postMessage(
        jsonEncode({'channel': _channelId, 'local': local, 'session': session, 'writable': writable}).toJS,
        '*'.toJS,
        [channel.port2].toJS,
      );
    }).toJS;
    web.window.addEventListener('message', _readyListener);
    _storageListener = ((web.Event event) {
      final change = event as web.StorageEvent;
      if (_key == null || (change.key != null && change.key != '$_key:local' && change.key != '$_key:session')) return;
      for (final kind in ['local', 'session']) {
        try {
          if (change.storageArea.strictEquals(_storage(kind)).toDart) _send(kind, _read(kind));
        } catch (_) {
          _port?.postMessage('storage-error'.toJS);
        }
      }
    }).toJS;
    web.window.addEventListener('storage', _storageListener);
    _instances.add(this);
  }

  static final _instances = <PbWebsitePreviewStorage>{};
  final web.HTMLIFrameElement iframe;
  final String? _key;
  final _channelId = const Uuid().v4();
  final _ephemeral = <String, Map<String, String>>{};
  late final JSFunction _readyListener;
  late final JSFunction _storageListener;
  web.MessagePort? _port;

  web.Storage _storage(String kind) => kind == 'local' ? web.window.localStorage : web.window.sessionStorage;

  Map<String, String> _read(String kind) {
    if (_key == null) return _ephemeral[kind] ?? <String, String>{};
    final raw = _storage(kind).getItem('$_key:$kind');
    if (raw == null || raw.length > _maxStorageLength) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic> && decoded.values.every((value) => value is String)) {
        return decoded.cast<String, String>();
      }
    } on FormatException {
      // Ignore a corrupt preview record, without reading any other app keys.
    }
    return {};
  }

  void _receive(JSAny? data) {
    if (data == null || !data.isA<JSString>()) return;
    final text = (data as JSString).toDart;
    if (text.length > _maxStorageLength + 1024) return;
    try {
      final message = jsonDecode(text);
      if (message is! Map<String, dynamic>) return;
      if (message['id'] is! int) return;
      final kind = message['kind'];
      if (kind != 'local' && kind != 'session') return;
      final values = Map<String, String>.of(_read(kind as String));
      final key = message['key'];
      switch (message['op']) {
        case 'set':
          final value = message['value'];
          if (key is! String || value is! String) return;
          values[key] = value;
        case 'remove':
          if (key is! String) return;
          values.remove(key);
        case 'clear':
          values.clear();
        default:
          return;
      }
      final encoded = jsonEncode(values);
      if (encoded.length > _maxStorageLength) throw StateError('Preview storage quota exceeded');
      if (_key == null) {
        _ephemeral[kind] = values;
      } else {
        _storage(kind).setItem('$_key:$kind', encoded);
      }
      for (final instance in _instances) {
        if (instance == this || (_key != null && instance._key == _key)) {
          instance._send(kind, values, acknowledgment: instance == this ? message['id'] as int : null);
        }
      }
    } catch (_) {
      // A browser quota/privacy restriction can fail an asynchronous write.
      // Surface it in the preview and fail subsequent writes, rather than
      // silently pretending that the data has been persisted.
      _port?.postMessage('storage-error'.toJS);
    }
  }

  void _send(String kind, Map<String, String> values, {int? acknowledgment}) {
    _port?.postMessage(jsonEncode({'kind': kind, 'values': values, 'ack': acknowledgment}).toJS);
  }

  String wrap(String html) {
    // Bootstrap before any user script. Transfer the port before rendering the
    // document, so even immediate document.write navigation cannot lose it.
    final encodedHtml = jsonEncode(html).replaceAll('<', r'\u003c');
    return '''<!doctype html><script>
(function () {
  const channel = ${jsonEncode(_channelId)};
  const html = $encodedHtml;
  const limit = $_maxStorageLength;
  $_bootstrap
})();
</script>''';
  }

  void dispose() {
    web.window.removeEventListener('message', _readyListener);
    web.window.removeEventListener('storage', _storageListener);
    _instances.remove(this);
    _port?.close();
    _port = null;
  }
}

const _bootstrap = r'''
  function connect(event) {
    if (event.source !== parent || typeof event.data !== 'string') return;
    let initial;
    try { initial = JSON.parse(event.data); } catch (_) { return; }
    if (initial.channel !== channel || event.ports.length !== 1) return;
    window.removeEventListener('message', connect);
    const port = event.ports[0];
    let writable = initial.writable;
    let nextId = 0;
    const stores = {};
    port.onmessage = function (event) {
      if (event.data === 'storage-error') {
        writable = false;
        console.error('Website preview storage could not be saved. Browser storage may be full or disabled.');
        return;
      }
      const update = JSON.parse(event.data);
      stores[update.kind].receive(update);
    };

    function makeStorage(kind, initialValues) {
      let values = new Map(Object.entries(initialValues));
      let pending = [];
      function apply(values, change) {
        if (change.op === 'clear') values.clear();
        if (change.op === 'remove') values.delete(change.key);
        if (change.op === 'set') values.set(change.key, change.value);
      }
      function mutate(op, key, value) {
        const next = new Map(values);
        const change = {id: ++nextId, kind, op, key, value};
        apply(next, change);
        if (!writable || JSON.stringify(Object.fromEntries(next)).length > limit) {
          throw new DOMException('Website preview storage quota exceeded or storage is unavailable.', 'QuotaExceededError');
        }
        values = next;
        pending.push(change);
        port.postMessage(JSON.stringify(change));
      }
      const api = Object.create(Storage.prototype);
      Object.defineProperties(api, {
        length: {configurable: true, get: () => values.size},
        key: {configurable: true, value: index => Array.from(values.keys())[Number(index) >>> 0] ?? null},
        getItem: {configurable: true, value: key => values.get(String(key)) ?? null},
        setItem: {configurable: true, value: (key, value) => mutate('set', String(key), String(value))},
        removeItem: {configurable: true, value: key => mutate('remove', String(key))},
        clear: {configurable: true, value: () => mutate('clear')},
      });
      const storage = new Proxy(api, {
        get: (target, key) => key in target ? Reflect.get(target, key) : values.get(key),
        set: (_, key, value) => { mutate('set', String(key), String(value)); return true; },
        deleteProperty: (_, key) => { mutate('remove', String(key)); return true; },
        has: (target, key) => key in target || values.has(key),
        ownKeys: () => Array.from(values.keys()),
        getOwnPropertyDescriptor: (_, key) => values.has(key)
          ? {configurable: true, enumerable: true, writable: true, value: values.get(key)}
          : undefined,
      });
      stores[kind] = {receive(update) {
        const previous = values;
        if (update.ack !== null) pending = pending.filter(change => change.id > update.ack);
        values = new Map(Object.entries(update.values));
        pending.forEach(change => apply(values, change));
        if (update.ack === null) {
          const keys = new Set([...previous.keys(), ...values.keys()]);
          keys.forEach(key => {
            const oldValue = previous.get(key) ?? null;
            const newValue = values.get(key) ?? null;
            if (oldValue === newValue) return;
            const event = new StorageEvent('storage', {key, oldValue, newValue, url: location.href});
            Object.defineProperty(event, 'storageArea', {value: storage});
            window.dispatchEvent(event);
          });
        }
      }};
      return storage;
    }
    Object.defineProperties(window, {
      localStorage: {value: makeStorage('local', initial.local)},
      sessionStorage: {value: makeStorage('session', initial.session)},
    });
    document.open();
    document.write(html);
    document.close();
  }
  window.addEventListener('message', connect);
  parent.postMessage(channel, '*');
''';
