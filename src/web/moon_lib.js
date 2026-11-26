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
});
