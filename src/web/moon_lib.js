// JavaScript side of moon2d's web build (linked with --js-library).
// Functions here are called from Zig (extern fn) and call back into exported Zig functions.

addToLibrary({
  // moon.http on the web: the browser's fetch. `headers` is "name\nvalue\n..." text.
  // Calls _moon_http_done(id, status, dataPtr, len, errPtr) when finished.
  moon_http_fetch__deps: ['$UTF8ToString', '$stringToNewUTF8', 'malloc', 'free'],
  moon_http_fetch: function (id, method, url, headers, body, bodyLen) {
    const m = UTF8ToString(method);
    const u = UTF8ToString(url);
    const lines = UTF8ToString(headers).split('\n');
    const h = {};
    for (let i = 0; i + 1 < lines.length; i += 2) h[lines[i]] = lines[i + 1];
    const init = { method: m, headers: h };
    if (bodyLen > 0) init.body = HEAPU8.slice(body, body + bodyLen);
    const done = (status, bytes, err) => {
      const n = bytes ? bytes.length : 0;
      const p = n > 0 ? _malloc(n) : 0;
      if (n > 0) HEAPU8.set(bytes, p);
      const e = err ? stringToNewUTF8(err) : 0;
      _moon_http_done(id, status, p, n, e);
      if (p) _free(p);
      if (e) _free(e);
    };
    fetch(u, init)
      .then((res) => res.arrayBuffer().then((buf) => done(res.status, new Uint8Array(buf), null)))
      .catch((err) => done(0, null, String(err && err.message ? err.message : err)));
  },

  // moon.net on the web: the browser's WebSocket (binary frames). Events go back through
  // _moon_net_event(id, kind, dataPtr, len): kind 0 = open, 1 = message, 2 = close (data = reason).
  $moonNet: { sockets: {} },
  moon_net_open__deps: ['$moonNet', '$UTF8ToString', 'malloc', 'free'],
  moon_net_open: function (id, url) {
    const event = (kind, bytes) => {
      const n = bytes ? bytes.length : 0;
      const p = n > 0 ? _malloc(n) : 0;
      if (n > 0) HEAPU8.set(bytes, p);
      _moon_net_event(id, kind, p, n);
      if (p) _free(p);
    };
    let ws;
    try {
      ws = new WebSocket(UTF8ToString(url));
    } catch (err) {
      event(2, new TextEncoder().encode(String(err && err.message ? err.message : err)));
      return;
    }
    ws.binaryType = 'arraybuffer';
    moonNet.sockets[id] = ws;
    let closed = false;
    ws.onopen = () => event(0, null);
    ws.onmessage = (e) => {
      if (typeof e.data === 'string') event(1, new TextEncoder().encode(e.data));
      else event(1, new Uint8Array(e.data));
    };
    ws.onclose = (e) => {
      if (closed) return;
      closed = true;
      delete moonNet.sockets[id];
      event(2, new TextEncoder().encode(e.reason || (e.wasClean ? 'closed' : 'connection lost')));
    };
    ws.onerror = () => {};
  },
  moon_net_send__deps: ['$moonNet'],
  moon_net_send: function (id, data, len) {
    const ws = moonNet.sockets[id];
    if (ws && ws.readyState === 1) ws.send(HEAPU8.slice(data, data + len));
  },
  moon_net_close__deps: ['$moonNet'],
  moon_net_close: function (id) {
    const ws = moonNet.sockets[id];
    if (!ws) return;
    delete moonNet.sockets[id];
    ws.onclose = null;
    try { ws.close(1000, 'closed'); } catch (err) {}
  },
});
