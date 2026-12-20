/// LX Music 自定义源宿主 shim（注入 QuickJS 后再运行用户脚本）。
/// 实现 globalThis.lx：EVENT_NAMES / on / send / request（回调式）/
/// utils.crypto（md5/sha1/sha256/randomBytes/aesEncrypt 纯 JS，
/// rsaEncrypt 经同步桥回 Dart）/ utils.buffer / currentScriptInfo，
/// 外加 Buffer / btoa / atob / setTimeout / fetch / XMLHttpRequest /
/// console。Dart 侧通道：lxSend / lxRequest / lxTimer / lxResult /
/// lxCrypto，见 lx_host.dart。
const lxShimJs = r'''
(function () {
  'use strict';
  var pendingRequests = {};
  var pendingTimers = {};
  var nextId = 1;
  var requestHandler = null;

  function sendToDart(channel, payload) {
    return sendMessage(channel, JSON.stringify(payload));
  }

  // ---------- Buffer ----------
  // QuickJS 没有 TextEncoder/TextDecoder/btoa/atob，全部纯 JS 实现，
  // 不能依赖宿主（Node 里有会掩盖问题，真机 QuickJS 没有）。
  var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  function utf8Encode(str) {
    var bytes = [];
    for (var i = 0; i < str.length; i++) {
      var code = str.charCodeAt(i);
      if (code < 0x80) {
        bytes.push(code);
      } else if (code < 0x800) {
        bytes.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
      } else if (code >= 0xd800 && code <= 0xdbff && i + 1 < str.length) {
        var next = str.charCodeAt(i + 1);
        if (next >= 0xdc00 && next <= 0xdfff) {
          var cp = 0x10000 + ((code - 0xd800) << 10) + (next - 0xdc00);
          bytes.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f),
                     0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
          i++;
        } else {
          bytes.push(0xef, 0xbf, 0xbd);
        }
      } else {
        bytes.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f),
                   0x80 | (code & 0x3f));
      }
    }
    return new Uint8Array(bytes);
  }
  function utf8Decode(bytes) {
    var out = '';
    var i = 0;
    while (i < bytes.length) {
      var b = bytes[i];
      if (b < 0x80) {
        out += String.fromCharCode(b);
        i++;
      } else if (b >= 0xc2 && b <= 0xdf && i + 1 < bytes.length) {
        out += String.fromCharCode(((b & 0x1f) << 6) | (bytes[i + 1] & 0x3f));
        i += 2;
      } else if (b >= 0xe0 && b <= 0xef && i + 2 < bytes.length) {
        out += String.fromCharCode(((b & 0x0f) << 12) |
          ((bytes[i + 1] & 0x3f) << 6) | (bytes[i + 2] & 0x3f));
        i += 3;
      } else if (b >= 0xf0 && b <= 0xf4 && i + 3 < bytes.length) {
        var cp = ((b & 0x07) << 18) | ((bytes[i + 1] & 0x3f) << 12) |
          ((bytes[i + 2] & 0x3f) << 6) | (bytes[i + 3] & 0x3f);
        cp -= 0x10000;
        out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
        i += 4;
      } else {
        out += '\ufffd';
        i++;
      }
    }
    return out;
  }
  function base64Encode(bytes) {
    var out = '';
    for (var i = 0; i < bytes.length; i += 3) {
      var a = bytes[i];
      var b = i + 1 < bytes.length ? bytes[i + 1] : 0;
      var c = i + 2 < bytes.length ? bytes[i + 2] : 0;
      out += B64[a >> 2] + B64[((a & 3) << 4) | (b >> 4)] +
        (i + 1 < bytes.length ? B64[((b & 15) << 2) | (c >> 6)] : '=') +
        (i + 2 < bytes.length ? B64[c & 63] : '=');
    }
    return out;
  }
  function base64Decode(str) {
    var clean = String(str).replace(/[^A-Za-z0-9+/=]/g, '');
    var bytes = [];
    for (var i = 0; i < clean.length; i += 4) {
      var a = B64.indexOf(clean[i]);
      var b = B64.indexOf(clean[i + 1]);
      var c = clean[i + 2] === '=' || clean[i + 2] == null ? -1 : B64.indexOf(clean[i + 2]);
      var d = clean[i + 3] === '=' || clean[i + 3] == null ? -1 : B64.indexOf(clean[i + 3]);
      if (a < 0 || b < 0) break;
      bytes.push(((a << 2) | (b >> 4)) & 0xff);
      if (c >= 0) bytes.push((((b & 15) << 4) | (c >> 2)) & 0xff);
      if (d >= 0) bytes.push((((c & 3) << 6) | d) & 0xff);
    }
    return new Uint8Array(bytes);
  }
  function bytesFromString(str, encoding) {
    encoding = (encoding || 'utf8').toLowerCase().replace('-', '');
    if (encoding === 'hex') {
      var out = new Uint8Array(Math.floor(str.length / 2));
      for (var i = 0; i < out.length; i++) out[i] = parseInt(str.substr(i * 2, 2), 16);
      return out;
    }
    if (encoding === 'base64') return base64Decode(str);
    if (encoding === 'latin1' || encoding === 'binary' || encoding === 'ascii') {
      var c = new Uint8Array(str.length);
      for (var k = 0; k < str.length; k++) c[k] = str.charCodeAt(k) & 0xff;
      return c;
    }
    return utf8Encode(str);
  }
  function stringFromBytes(bytes, encoding) {
    encoding = (encoding || 'utf8').toLowerCase().replace('-', '');
    if (encoding === 'hex') {
      var s = '';
      for (var i = 0; i < bytes.length; i++) s += ('0' + bytes[i].toString(16)).slice(-2);
      return s;
    }
    if (encoding === 'base64') return base64Encode(bytes);
    if (encoding === 'latin1' || encoding === 'binary' || encoding === 'ascii') {
      var out = '';
      for (var k = 0; k < bytes.length; k++) out += String.fromCharCode(bytes[k]);
      return out;
    }
    return utf8Decode(bytes);
  }
  if (typeof globalThis.TextEncoder !== 'function') {
    globalThis.TextEncoder = function () {};
    globalThis.TextEncoder.prototype.encode = function (str) {
      return utf8Encode(String(str == null ? '' : str));
    };
  }
  if (typeof globalThis.TextDecoder !== 'function') {
    globalThis.TextDecoder = function () {};
    globalThis.TextDecoder.prototype.decode = function (bytes) {
      return utf8Decode(bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes || []));
    };
  }
  globalThis.btoa = function (str) {
    return base64Encode(bytesFromString(String(str), 'latin1'));
  };
  globalThis.atob = function (str) {
    return stringFromBytes(base64Decode(String(str)), 'latin1');
  };
  if (typeof globalThis.URL !== 'function') {
    globalThis.URLSearchParams = function (init) {
      this._pairs = [];
      var self = this;
      if (typeof init === 'string') {
        init.replace(/^\?/, '').split('&').forEach(function (part) {
          if (!part) return;
          var idx = part.indexOf('=');
          self._pairs.push(idx < 0
            ? [decodeURIComponent(part.replace(/\+/g, ' ')), '']
            : [decodeURIComponent(part.slice(0, idx).replace(/\+/g, ' ')),
               decodeURIComponent(part.slice(idx + 1).replace(/\+/g, ' '))]);
        });
      } else if (init && typeof init === 'object') {
        Object.keys(init).forEach(function (key) { self._pairs.push([key, String(init[key])]); });
      }
    };
    globalThis.URLSearchParams.prototype.get = function (name) {
      for (var i = 0; i < this._pairs.length; i++) {
        if (this._pairs[i][0] === name) return this._pairs[i][1];
      }
      return null;
    };
    globalThis.URLSearchParams.prototype.has = function (name) { return this.get(name) !== null; };
    globalThis.URLSearchParams.prototype.set = function (name, value) {
      this.delete(name);
      this._pairs.push([name, String(value)]);
    };
    globalThis.URLSearchParams.prototype.append = function (name, value) {
      this._pairs.push([name, String(value)]);
    };
    globalThis.URLSearchParams.prototype.delete = function (name) {
      this._pairs = this._pairs.filter(function (pair) { return pair[0] !== name; });
    };
    globalThis.URLSearchParams.prototype.toString = function () {
      return this._pairs.map(function (pair) {
        return encodeURIComponent(pair[0]) + '=' + encodeURIComponent(pair[1]);
      }).join('&');
    };
    globalThis.URL = function (url, base) {
      var full = String(url);
      if (base && !/^[a-z][a-z0-9+.-]*:/i.test(full)) {
        full = String(base).replace(/\/[^/]*$/, '/') + full.replace(/^\//, '');
      }
      var match = full.match(/^([a-z][a-z0-9+.-]*:)\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/i);
      if (!match) throw new Error('Invalid URL: ' + full);
      this.protocol = match[1].toLowerCase();
      this.host = match[2];
      this.hostname = match[2].split(':')[0];
      this.port = match[2].indexOf(':') >= 0 ? match[2].split(':')[1] : '';
      this.pathname = match[3] || '/';
      this.search = match[4] || '';
      this.hash = match[5] || '';
      this.origin = this.protocol + '//' + this.host;
      this.searchParams = new globalThis.URLSearchParams(this.search);
      this.href = full;
    };
    globalThis.URL.prototype.toString = function () { return this.href; };
  }
  function LxBuffer(bytes) {
    var buf = new Uint8Array(bytes.length);
    buf.set(bytes);
    buf.toString = function (encoding) { return stringFromBytes(buf, encoding); };
    return buf;
  }
  function bufferFrom(data, encoding) {
    if (typeof data === 'string') return LxBuffer(bytesFromString(data, encoding));
    if (data instanceof Uint8Array) return LxBuffer(data);
    if (Array.isArray(data)) return LxBuffer(new Uint8Array(data));
    if (data && typeof data.length === 'number') return LxBuffer(new Uint8Array(data));
    return LxBuffer(new Uint8Array(0));
  }
  globalThis.Buffer = {
    from: bufferFrom,
    alloc: function (size) { return LxBuffer(new Uint8Array(size)); },
    concat: function (list) {
      var total = 0;
      list.forEach(function (b) { total += b.length; });
      var out = new Uint8Array(total);
      var offset = 0;
      list.forEach(function (b) { out.set(b, offset); offset += b.length; });
      return LxBuffer(out);
    },
    isBuffer: function (value) { return value instanceof Uint8Array; },
  };
  globalThis.console = globalThis.console || { log: function () {}, warn: function () {}, error: function () {} };

  // ---------- 定时器（经 Dart Timer 回调） ----------
  globalThis.setTimeout = function (fn, delay) {
    var id = nextId++;
    pendingTimers[id] = fn;
    sendToDart('lxTimer', { id: id, delay: Math.max(50, delay | 0) });
    return id;
  };
  globalThis.clearTimeout = function (id) { delete pendingTimers[id]; };
  globalThis.setInterval = function (fn, delay) {
    var id = nextId++;
    var tick = function () {
      if (!pendingTimers[id]) return;
      fn();
      if (pendingTimers[id]) sendToDart('lxTimer', { id: id, delay: Math.max(50, delay | 0) });
    };
    pendingTimers[id] = tick;
    sendToDart('lxTimer', { id: id, delay: Math.max(50, delay | 0) });
    return id;
  };
  globalThis.clearInterval = function (id) { delete pendingTimers[id]; };
  globalThis.__lxFireTimer = function (id) {
    var fn = pendingTimers[id];
    if (fn) fn();
  };

  // ---------- request（回调式，Dart 发 HTTP） ----------
  function lxRequest(url, options, callback) {
    if (typeof options === 'function') { callback = options; options = {}; }
    options = options || {};
    var id = nextId++;
    pendingRequests[id] = callback;
    var headers = options.headers || {};
    var body = options.body;
    if (body != null && typeof body !== 'string') {
      var contentType = '';
      Object.keys(headers).forEach(function (key) {
        if (key.toLowerCase() === 'content-type') contentType = String(headers[key]);
      });
      if (contentType.indexOf('application/x-www-form-urlencoded') >= 0) {
        body = Object.keys(body).map(function (key) {
          return encodeURIComponent(key) + '=' + encodeURIComponent(body[key]);
        }).join('&');
      } else {
        body = JSON.stringify(body);
      }
    }
    sendToDart('lxRequest', {
      id: id,
      url: String(url),
      method: (options.method || 'GET').toUpperCase(),
      headers: headers,
      body: body == null ? null : String(body),
      timeout: options.timeout || 20000,
    });
    return function cancel() { delete pendingRequests[id]; };
  }
  globalThis.__lxDeliverRequest = function (id, error, resp) {
    var callback = pendingRequests[id];
    delete pendingRequests[id];
    if (!callback) return;
    if (error) { callback(new Error(error), null, null); return; }
    var body = resp.body;
    if (typeof body === 'string') {
      var trimmed = body.trim();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        try { body = JSON.parse(trimmed); } catch (e) { /* 保持字符串 */ }
      }
    }
    resp.body = body;
    callback(null, resp, body);
  };

  // fetch / XHR 垫片（部分脚本用）
  globalThis.fetch = function (url, options) {
    options = options || {};
    return new Promise(function (resolve, reject) {
      lxRequest(url, {
        method: options.method || 'GET',
        headers: options.headers || {},
        body: options.body,
        timeout: options.timeout,
      }, function (err, resp, body) {
        if (err) { reject(err); return; }
        var text = typeof body === 'string' ? body : JSON.stringify(body);
        resolve({
          ok: resp.statusCode >= 200 && resp.statusCode < 300,
          status: resp.statusCode,
          headers: resp.headers || {},
          text: function () { return Promise.resolve(text); },
          json: function () { return Promise.resolve(typeof body === 'string' ? JSON.parse(body) : body); },
        });
      });
    });
  };
  globalThis.XMLHttpRequest = function () {
    var self = this;
    this.headers = {};
    this.readyState = 0;
    this.status = 0;
    this.responseText = '';
    this.open = function (method, url) { self.method = method; self.url = url; self.readyState = 1; };
    this.setRequestHeader = function (name, value) { self.headers[name] = value; };
    this.send = function (body) {
      lxRequest(self.url, { method: self.method, headers: self.headers, body: body }, function (err, resp, respBody) {
        self.readyState = 4;
        if (err) { if (self.onerror) self.onerror(err); return; }
        self.status = resp.statusCode;
        self.responseText = typeof respBody === 'string' ? respBody : JSON.stringify(respBody);
        self.response = self.responseText;
        if (self.onload) self.onload();
        if (self.onreadystatechange) self.onreadystatechange();
      });
    };
  };

  // ---------- crypto（纯 JS） ----------
  function toBytes(data) {
    if (typeof data === 'string') return bytesFromString(data, 'utf8');
    if (data instanceof Uint8Array) return data;
    return bufferFrom(data);
  }
  function rotl(x, n) { return (x << n) | (x >>> (32 - n)); }
  function md5(input) {
    var bytes = toBytes(input);
    var origLen = bytes.length;
    var padded = new Uint8Array(((origLen + 9 + 63) >> 6) << 6);
    padded.set(bytes);
    padded[origLen] = 0x80;
    var bitLen = origLen * 8;
    for (var i = 0; i < 8; i++) padded[padded.length - 8 + i] = (bitLen / Math.pow(2, 8 * i)) & 0xff;
    var S = [7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22,5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20,4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23,6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21];
    var K = [];
    for (var k = 0; k < 64; k++) K[k] = Math.floor(Math.abs(Math.sin(k + 1)) * 4294967296);
    var a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
    for (var chunk = 0; chunk < padded.length; chunk += 64) {
      var M = [];
      for (var j = 0; j < 16; j++) {
        M[j] = padded[chunk + j * 4] | (padded[chunk + j * 4 + 1] << 8) |
               (padded[chunk + j * 4 + 2] << 16) | (padded[chunk + j * 4 + 3] << 24);
      }
      var A = a0, B = b0, C = c0, D = d0;
      for (var t = 0; t < 64; t++) {
        var F, g;
        if (t < 16) { F = (B & C) | (~B & D); g = t; }
        else if (t < 32) { F = (D & B) | (~D & C); g = (5 * t + 1) % 16; }
        else if (t < 48) { F = B ^ C ^ D; g = (3 * t + 5) % 16; }
        else { F = C ^ (B | ~D); g = (7 * t) % 16; }
        var tmp = D;
        D = C; C = B;
        B = (B + rotl((A + F + K[t] + M[g]) | 0, S[t])) | 0;
        A = tmp;
      }
      a0 = (a0 + A) | 0; b0 = (b0 + B) | 0; c0 = (c0 + C) | 0; d0 = (d0 + D) | 0;
    }
    var out = new Uint8Array(16);
    [a0, b0, c0, d0].forEach(function (word, index) {
      for (var i = 0; i < 4; i++) out[index * 4 + i] = (word >>> (8 * i)) & 0xff;
    });
    return stringFromBytes(out, 'hex');
  }
  function sha256(input) {
    var bytes = toBytes(input);
    var K = [0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2];
    var H = [0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19];
    var origLen = bytes.length;
    var padded = new Uint8Array(((origLen + 9 + 63) >> 6) << 6);
    padded.set(bytes);
    padded[origLen] = 0x80;
    var bitLen = origLen * 8;
    for (var i = 0; i < 8; i++) padded[padded.length - 1 - i] = (bitLen / Math.pow(2, 8 * i)) & 0xff;
    function rotr(x, n) { return (x >>> n) | (x << (32 - n)); }
    for (var chunk = 0; chunk < padded.length; chunk += 64) {
      var w = new Array(64);
      for (var t = 0; t < 16; t++) {
        w[t] = (padded[chunk + t * 4] << 24) | (padded[chunk + t * 4 + 1] << 16) |
               (padded[chunk + t * 4 + 2] << 8) | padded[chunk + t * 4 + 3];
      }
      for (var u = 16; u < 64; u++) {
        var s0 = rotr(w[u - 15], 7) ^ rotr(w[u - 15], 18) ^ (w[u - 15] >>> 3);
        var s1 = rotr(w[u - 2], 17) ^ rotr(w[u - 2], 19) ^ (w[u - 2] >>> 10);
        w[u] = (w[u - 16] + s0 + w[u - 7] + s1) | 0;
      }
      var a = H[0], b = H[1], c = H[2], d = H[3], e = H[4], f = H[5], g = H[6], h = H[7];
      for (var v = 0; v < 64; v++) {
        var S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        var ch = (e & f) ^ (~e & g);
        var temp1 = (h + S1 + ch + K[v] + w[v]) | 0;
        var S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        var maj = (a & b) ^ (a & c) ^ (b & c);
        var temp2 = (S0 + maj) | 0;
        h = g; g = f; f = e; e = (d + temp1) | 0;
        d = c; c = b; b = a; a = (temp1 + temp2) | 0;
      }
      H = [(H[0] + a) | 0, (H[1] + b) | 0, (H[2] + c) | 0, (H[3] + d) | 0,
           (H[4] + e) | 0, (H[5] + f) | 0, (H[6] + g) | 0, (H[7] + h) | 0];
    }
    var out = new Uint8Array(32);
    H.forEach(function (word, index) {
      for (var i = 0; i < 4; i++) out[index * 4 + i] = (word >>> (24 - 8 * i)) & 0xff;
    });
    return stringFromBytes(out, 'hex');
  }
  function sha1(input) {
    var bytes = toBytes(input);
    var origLen = bytes.length;
    var padded = new Uint8Array(((origLen + 9 + 63) >> 6) << 6);
    padded.set(bytes);
    padded[origLen] = 0x80;
    var bitLen = origLen * 8;
    for (var i = 0; i < 8; i++) padded[padded.length - 1 - i] = (bitLen / Math.pow(2, 8 * i)) & 0xff;
    var H = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0];
    for (var chunk = 0; chunk < padded.length; chunk += 64) {
      var w = new Array(80);
      for (var t = 0; t < 16; t++) {
        w[t] = (padded[chunk + t * 4] << 24) | (padded[chunk + t * 4 + 1] << 16) |
               (padded[chunk + t * 4 + 2] << 8) | padded[chunk + t * 4 + 3];
      }
      for (var u = 16; u < 80; u++) w[u] = rotl(w[u - 3] ^ w[u - 8] ^ w[u - 14] ^ w[u - 16], 1);
      var a = H[0], b = H[1], c = H[2], d = H[3], e = H[4];
      for (var v = 0; v < 80; v++) {
        var f, k;
        if (v < 20) { f = (b & c) | (~b & d); k = 0x5a827999; }
        else if (v < 40) { f = b ^ c ^ d; k = 0x6ed9eba1; }
        else if (v < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8f1bbcdc; }
        else { f = b ^ c ^ d; k = 0xca62c1d6; }
        var tmp = (rotl(a, 5) + f + e + k + w[v]) | 0;
        e = d; d = c; c = rotl(b, 30); b = a; a = tmp;
      }
      H = [(H[0] + a) | 0, (H[1] + b) | 0, (H[2] + c) | 0, (H[3] + d) | 0, (H[4] + e) | 0];
    }
    var out = new Uint8Array(20);
    H.forEach(function (word, index) {
      for (var i = 0; i < 4; i++) out[index * 4 + i] = (word >>> (24 - 8 * i)) & 0xff;
    });
    return stringFromBytes(out, 'hex');
  }
  // AES 加密（ECB/CBC，PKCS7）
  var SBOX = (function () {
    function gfMul(a, b) {
      var result = 0;
      while (b) {
        if (b & 1) result ^= a;
        a = ((a << 1) ^ (a & 0x80 ? 0x1b : 0)) & 0xff;
        b >>= 1;
      }
      return result;
    }
    var sbox = new Uint8Array(256);
    for (var i = 0; i < 256; i++) {
      var inverse = 0;
      if (i !== 0) {
        for (var j = 1; j < 256; j++) {
          if (gfMul(i, j) === 1) { inverse = j; break; }
        }
      }
      var x = inverse;
      x ^= ((inverse << 1) | (inverse >> 7)) & 0xff;
      x ^= ((inverse << 2) | (inverse >> 6)) & 0xff;
      x ^= ((inverse << 3) | (inverse >> 5)) & 0xff;
      x ^= ((inverse << 4) | (inverse >> 4)) & 0xff;
      sbox[i] = (x ^ 0x63) & 0xff;
    }
    return sbox;
  })();
  function aesEncrypt(data, mode, key, iv) {
    var plain = toBytes(data);
    var keyBytes = toBytes(key);
    var ivBytes = iv == null || iv === '' ? new Uint8Array(16) : toBytes(iv);
    var isCbc = String(mode || '').toLowerCase().indexOf('cbc') >= 0;
    var Nk = keyBytes.length / 4;
    var Nr = Nk + 6;
    var w = new Uint8Array(16 * (Nr + 1));
    w.set(keyBytes);
    var rcon = 1;
    for (var i = Nk; i < 4 * (Nr + 1); i++) {
      var temp = [w[(i - 1) * 4], w[(i - 1) * 4 + 1], w[(i - 1) * 4 + 2], w[(i - 1) * 4 + 3]];
      if (i % Nk === 0) {
        temp = [SBOX[temp[1]] ^ rcon, SBOX[temp[2]], SBOX[temp[3]], SBOX[temp[0]]];
        rcon = ((rcon << 1) ^ (rcon & 0x80 ? 0x1b : 0)) & 0xff;
      } else if (Nk > 6 && i % Nk === 4) {
        temp = [SBOX[temp[0]], SBOX[temp[1]], SBOX[temp[2]], SBOX[temp[3]]];
      }
      for (var j = 0; j < 4; j++) w[i * 4 + j] = w[(i - Nk) * 4 + j] ^ temp[j];
    }
    function xtime(x) { return ((x << 1) ^ (x & 0x80 ? 0x1b : 0)) & 0xff; }
    function encryptBlock(block) {
      var state = new Uint8Array(16);
      for (var i = 0; i < 16; i++) state[i] = block[i] ^ w[i];
      for (var round = 1; round <= Nr; round++) {
        var sub = new Uint8Array(16);
        for (var s = 0; s < 16; s++) sub[s] = SBOX[state[s]];
        var shifted = new Uint8Array(16);
        for (var r = 0; r < 4; r++) {
          for (var c = 0; c < 4; c++) shifted[c * 4 + r] = sub[((c + r) % 4) * 4 + r];
        }
        state = shifted;
        if (round < Nr) {
          var mixed = new Uint8Array(16);
          for (var col = 0; col < 4; col++) {
            var a0 = state[col * 4], a1 = state[col * 4 + 1], a2 = state[col * 4 + 2], a3 = state[col * 4 + 3];
            mixed[col * 4] = xtime(a0) ^ (xtime(a1) ^ a1) ^ a2 ^ a3;
            mixed[col * 4 + 1] = a0 ^ xtime(a1) ^ (xtime(a2) ^ a2) ^ a3;
            mixed[col * 4 + 2] = a0 ^ a1 ^ xtime(a2) ^ (xtime(a3) ^ a3);
            mixed[col * 4 + 3] = (xtime(a0) ^ a0) ^ a1 ^ a2 ^ xtime(a3);
          }
          state = mixed;
        }
        for (var k = 0; k < 16; k++) state[k] ^= w[round * 16 + k];
      }
      return state;
    }
    var padLen = 16 - (plain.length % 16);
    var padded = new Uint8Array(plain.length + padLen);
    padded.set(plain);
    for (var p = plain.length; p < padded.length; p++) padded[p] = padLen;
    var out = new Uint8Array(padded.length);
    var previous = ivBytes;
    for (var offset = 0; offset < padded.length; offset += 16) {
      var block = padded.subarray(offset, offset + 16);
      if (isCbc) {
        var xored = new Uint8Array(16);
        for (var b = 0; b < 16; b++) xored[b] = block[b] ^ previous[b];
        block = xored;
      }
      var encrypted = encryptBlock(block);
      out.set(encrypted, offset);
      previous = encrypted;
    }
    return LxBuffer(out);
  }

  // ---------- lx 对象 ----------
  globalThis.lx = {
    EVENT_NAMES: { inited: 'inited', request: 'request', updateAlert: 'updateAlert' },
    env: 'mobile',
    version: '2.0.0',
    currentScriptInfo: { name: '', version: '', author: '', description: '', rawScript: '' },
    on: function (eventName, handler) {
      if (eventName === 'request') requestHandler = handler;
    },
    send: function (eventName, data) {
      sendToDart('lxSend', { event: eventName, data: data || null });
    },
    request: lxRequest,
    utils: {
      crypto: {
        md5: md5,
        sha1: sha1,
        sha256: sha256,
        randomBytes: function (size) {
          var bytes = new Uint8Array(size);
          if (globalThis.crypto && crypto.getRandomValues) crypto.getRandomValues(bytes);
          else for (var i = 0; i < size; i++) bytes[i] = Math.floor(Math.random() * 256);
          return LxBuffer(bytes);
        },
        aesEncrypt: aesEncrypt,
        rsaEncrypt: function (data, key) {
          var result = sendToDart('lxCrypto', {
            op: 'rsaEncrypt',
            data: stringFromBytes(toBytes(data), 'base64'),
            key: String(key),
          });
          if (!result) throw new Error('rsaEncrypt 不可用');
          return bufferFrom(String(result), 'base64');
        },
      },
      buffer: {
        from: bufferFrom,
        bufToString: function (buf, encoding) {
          return stringFromBytes(toBytes(buf), encoding);
        },
      },
    },
  };

  globalThis.__lxSetScriptInfo = function (info) {
    globalThis.lx.currentScriptInfo = info;
  };
  // Dart 调脚本 handler，结果经 lxResult 回传（不依赖 Promise 桥）。
  globalThis.__lxCallHandler = function (callId, payload) {
    if (!requestHandler) {
      sendToDart('lxResult', { id: callId, ok: false, error: '音源未注册 request handler' });
      return;
    }
    try {
      var result = requestHandler(payload);
      Promise.resolve(result).then(function (value) {
        sendToDart('lxResult', { id: callId, ok: true, value: value == null ? null : String(value) });
      }, function (error) {
        sendToDart('lxResult', { id: callId, ok: false, error: String(error && error.message || error) });
      });
    } catch (error) {
      sendToDart('lxResult', { id: callId, ok: false, error: String(error && error.message || error) });
    }
  };
})();
''';
