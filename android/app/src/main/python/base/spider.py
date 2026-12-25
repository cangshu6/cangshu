# 仓鼠内嵌 Python：TVBox/FongMi py 源的 base.spider 垫片。
# 83 个样本源实际只用到 from base.spider import Spider 后自带
# _fetch 等实现；这里提供 FongMi 原版 Spider 的常用成员
# （fetch/post/getProxyUrl/localProxy/log/cache/cookie 等），
# 让依赖宿主成员的第三方 py 源也能跑。网络走 urllib。
import gzip
import hashlib
import http.client
import json
import re
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
import os
import threading
import uuid
import zlib
from http.cookiejar import CookieJar

_CTX = ssl.create_default_context()
_CTX.check_hostname = False
_CTX.verify_mode = ssl.CERT_NONE


class _Resp:
    """模拟 requests.Response 的常用面。"""

    def __init__(self, status, headers, body, url):
        self.status_code = status
        self.headers = headers or {}
        self.content = body or b""
        self.url = url
        self._encoding = None

    @property
    def encoding(self):
        return self._encoding

    @encoding.setter
    def encoding(self, value):
        self._encoding = value

    @property
    def text(self):
        enc = self._encoding
        if not enc:
            ctype = ""
            for k, v in self.headers.items():
                if k.lower() == "content-type":
                    ctype = v
                    break
            m = re.search(r"charset=([\w-]+)", ctype or "")
            enc = m.group(1) if m else "utf-8"
        try:
            return self.content.decode(enc, "replace")
        except (LookupError, UnicodeDecodeError):
            return self.content.decode("utf-8", "replace")

    def json(self):
        return json.loads(self.text)


class _Local:
    """self.local：源的持久 KV（文件存 HOME 下，进程内缓存）。"""

    _store = None
    _lock = threading.Lock()

    def _load(self):
        if _Local._store is None:
            _Local._store = {}
            try:
                path = os.path.join(os.environ.get("HOME", "/tmp"), "py-source-local.json")
                with open(path, encoding="utf-8") as f:
                    data = json.load(f)
                if isinstance(data, dict):
                    _Local._store = data
            except Exception:
                pass
        return _Local._store

    def _save(self):
        try:
            path = os.path.join(os.environ.get("HOME", "/tmp"), "py-source-local.json")
            with open(path, "w", encoding="utf-8") as f:
                json.dump(_Local._store, f, ensure_ascii=False)
        except Exception:
            pass

    def get(self, key, default=None):
        with _Local._lock:
            return self._load().get(key, default)

    def set(self, key, value):
        with _Local._lock:
            self._load()[key] = value
            self._save()

    def delete(self, key):
        with _Local._lock:
            self._load().pop(key, None)
            self._save()


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class _Net:
    """self.net：这批 py 源的宿主网络层（req/cached/batch/sleep）。

    req(url, options) -> {code, headers, content, error?}
    options: headers/timeout(毫秒)/method/body(list[int]|str|bytes)/
             data+postType(json|form)/cookie(bool)/redirect(0 不跟随)/
             buffer(3 时 content 为 bytes；不传时为解码后的 str，
             爱瓜等源按 str 做正则，传 bytes 会 TypeError 被源
             自己吞成空详情——2026-12-25 真机实锤)
    """

    def __init__(self, spider):
        self._spider = spider
        self._cache = {}

    def sleep(self, ms):
        time.sleep(max(0, float(ms)) / 1000.0)

    def req(self, url, options=None):
        options = options or {}
        headers = dict(options.get("headers") or {})
        timeout = float(options.get("timeout") or 15000) / 1000.0
        body = options.get("body")
        if body is None and options.get("data") is not None:
            # 宿主契约：data + postType(json/form) 是 POST 体，
            # 漏处理会变成无体 GET，POST 接口源全灭。
            data = options.get("data")
            post_type = str(options.get("postType") or "").lower()
            if isinstance(data, (bytes, bytearray)):
                body = bytes(data)
            elif isinstance(data, list):
                body = bytes(data)
            elif isinstance(data, str):
                body = data.encode()
            elif post_type == "form":
                body = urllib.parse.urlencode(data).encode()
                headers.setdefault(
                    "Content-Type", "application/x-www-form-urlencoded")
            else:
                body = json.dumps(data, ensure_ascii=False).encode()
                headers.setdefault("Content-Type", "application/json")
        if isinstance(body, list):
            body = bytes(body)
        elif isinstance(body, str):
            body = body.encode()
        method = str(
            options.get("method") or ("POST" if body is not None else "GET")
        ).upper()
        follow = options.get("redirect") != 0
        try:
            resp = self._spider._request(
                method, url, headers, None, body, timeout, follow=follow)
            content = resp.content
            if not options.get("buffer"):
                content = resp.text
            return {
                "code": resp.status_code,
                "headers": resp.headers,
                "content": content,
                "url": resp.url,
            }
        except Exception as e:  # noqa: BLE001
            return {"code": 0, "headers": {}, "content": b"", "error": str(e)}

    def cached(self, key, options, producer):
        ttl = float((options or {}).get("ttl") or 0) / 1000.0
        now = time.time()
        hit = self._cache.get(key)
        if hit and (ttl <= 0 or now - hit[0] < ttl):
            return hit[1]
        value = producer()
        self._cache[key] = (now, value)
        return value

    def clearCache(self, key=None):
        if key is None:
            self._cache.clear()
        else:
            self._cache.pop(key, None)

    def batch(self, requests, concurrency=4):
        # requests: [{url, options} | (url, options) | url]
        results = [None] * len(requests)

        def one(index, item):
            if isinstance(item, dict):
                url = item.get("url") or ""
                options = item.get("options") or item
            elif isinstance(item, (list, tuple)):
                url = item[0]
                options = item[1] if len(item) > 1 else None
            else:
                url, options = item, None
            results[index] = self.req(url, options)

        threads = []
        for i, item in enumerate(requests):
            th = threading.Thread(target=one, args=(i, item), daemon=True)
            th.start()
            threads.append(th)
            if len(threads) >= max(1, int(concurrency or 4)):
                for t in threads:
                    t.join()
                threads = []
        for t in threads:
            t.join()
        return results



class Spider:
    def __init__(self):
        self._jar = CookieJar()
        self._cache = {}
        self.net = _Net(self)
        self.local = _Local()
        self.extend = ""
        self.siteKey = ""
        self.siteType = 3

    # ---- 生命周期（源可覆盖） ----
    def getName(self):
        return ""

    def init(self, extend=""):
        self.extend = extend or ""

    def destroy(self):
        pass

    def isVideoFormat(self, url):
        return bool(re.search(r"\.(m3u8|mp4|mkv|flv|avi|mov|ts)(\?|$)", url or "", re.I))

    def manualVideoCheck(self):
        return False

    def homeContent(self, filter):
        return {}

    def homeVideoContent(self):
        return {}

    def categoryContent(self, tid, pg, filter, extend):
        return {}

    def detailContent(self, ids):
        return {"list": []}

    def searchContent(self, key, quick, pg="1"):
        return {}

    def playerContent(self, flag, id, vipFlags):
        return {}

    def liveContent(self, url):
        return {}

    def localProxy(self, params):
        return [404, "text/plain", "", {}]

    # ---- 宿主工具 ----
    def log(self, *args):
        print("[py-source]", *args)

    def deviceId(self):
        return uuid.uuid4().hex

    def getProxyUrl(self, local=False, params=None):
        # 仓鼠没有本地代理服务器：回空串，源应走直链；
        # 依赖 localProxy 转发的源会在播放层如实失败。
        return ""

    def proxyUrl(self, params=None):
        # 图片代理直接回原图 URL（封面直连）；分片/清单代理
        # (seg/pl) 无本地代理服务器，回空串让源走直链或如实报错。
        params = params or {}
        if params.get("type") == "img":
            return str(params.get("url") or params.get("u") or "")
        return ""

    def getCache(self, key):
        return self._cache.get(key)

    def setCache(self, key, value):
        self._cache[key] = value

    def delCache(self, key):
        self._cache.pop(key, None)

    def getCookie(self, url):
        host = urllib.parse.urlsplit(url).hostname or ""
        pairs = [f"{c.name}={c.value}" for c in self._jar if host.endswith(c.domain.lstrip("."))]
        return "; ".join(pairs)

    def md5(self, text):
        return hashlib.md5(str(text).encode()).hexdigest()

    def regStr(self, reg, text, group=1):
        m = re.search(reg, text or "", re.S)
        return m.group(group) if m else ""

    def cleanText(self, text):
        return re.sub(r"<[^>]+>", "", text or "").strip()

    # ---- 网络 ----
    def fetch(self, url, headers=None, cookies=None, timeout=15, **kwargs):
        return self._request("GET", url, headers, cookies, None, timeout)

    def post(self, url, data=None, headers=None, cookies=None, timeout=15, **kwargs):
        body = None
        hdrs = dict(headers or {})
        if isinstance(data, dict):
            body = urllib.parse.urlencode(data).encode()
            hdrs.setdefault("Content-Type", "application/x-www-form-urlencoded")
        elif isinstance(data, str):
            body = data.encode()
        elif isinstance(data, (bytes, bytearray)):
            body = bytes(data)
        return self._request("POST", url, hdrs, cookies, body, timeout)

    def _opener(self, follow=True):
        # 每请求现建 opener：系统代理（Kotlin 写入
        # CANGSHU_PROXY，空串=无代理）可能随 VPN 开关变化，
        # 实例缓存的 opener 会一直用旧代理/直连。Go 核心走
        # 系统代理，py 直连时大部分站源在真机连不上只剩骨架屏。
        # 环境变量未设时（云端测试）走 urllib 默认 env 代理。
        handlers = [
            urllib.request.HTTPCookieProcessor(self._jar),
            urllib.request.HTTPSHandler(context=_CTX),
        ]
        if "CANGSHU_PROXY" in os.environ:
            proxy = os.environ.get("CANGSHU_PROXY") or ""
            handlers.append(urllib.request.ProxyHandler(
                {"http": proxy, "https": proxy} if proxy else {}))
        if not follow:
            handlers.append(_NoRedirect())
        return urllib.request.build_opener(*handlers)

    def _request(self, method, url, headers, cookies, body, timeout,
                 follow=True):
        hdrs = {
            "User-Agent": "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 "
                          "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36",
            "Accept-Encoding": "gzip",
        }
        if headers:
            hdrs.update(headers)
        if cookies:
            if isinstance(cookies, dict):
                hdrs["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
            else:
                hdrs["Cookie"] = str(cookies)
        try:
            resp, truncated = self._open_once(
                method, url, hdrs, body, timeout, follow)
        except http.client.IncompleteRead as e:
            resp, truncated = None, True
            partial = e.partial or b""
            if partial and (hdrs.get("Accept-Encoding") or "").lower() == "identity":
                return self._resp(e._status, e._headers, partial, e._url)[0]
        if not truncated:
            return resp
        # chunked+gzip 被中间链路截断时 urllib 整包丢弃或只剩
        # 半包（茶杯虎/爱瓜云端实测）；改 identity 重取一次，
        # 仍截断就用较长的那份 partial，至少能解析出部分列表。
        if (hdrs.get("Accept-Encoding") or "").lower() == "identity":
            return resp
        retry = dict(hdrs)
        retry["Accept-Encoding"] = "identity"
        try:
            resp2, _ = self._open_once(
                method, url, retry, body, timeout, follow)
            if resp is None or len(resp2.content) >= len(resp.content):
                return resp2
            return resp
        except http.client.IncompleteRead as e:
            partial = e.partial or b""
            if resp is not None and len(resp.content) >= len(partial):
                return resp
            return self._resp(e._status, e._headers, partial, e._url)[0]

    def _open_once(self, method, url, hdrs, body, timeout, follow):
        req = urllib.request.Request(url, data=body, headers=hdrs, method=method)
        try:
            with self._opener(follow).open(req, timeout=timeout) as r:
                try:
                    raw = r.read()
                except http.client.IncompleteRead as e:
                    e._status, e._headers, e._url = r.status, r.headers, r.geturl()
                    if not (e.partial or b""):
                        raise
                    resp, _ = self._resp(r.status, r.headers, e.partial, r.geturl())
                    return resp, True
                return self._resp(r.status, r.headers, raw, r.geturl())
        except urllib.error.HTTPError as e:
            try:
                raw = e.read() if hasattr(e, "read") else b""
            except http.client.IncompleteRead as partial_err:
                partial_err._status = e.code
                partial_err._headers = e.headers
                partial_err._url = url
                if not (partial_err.partial or b""):
                    raise
                resp, _ = self._resp(e.code, e.headers, partial_err.partial, url)
                return resp, True
            return self._resp(e.code, e.headers, raw, url)

    @staticmethod
    def _resp(status, headers, raw, url):
        hdrs = dict(headers.items()) if headers else {}
        enc = ""
        for key, value in hdrs.items():
            if key.lower() == "content-encoding":
                enc = (value or "").lower()
                break
        decoded = None
        truncated = False
        if raw[:2] == b"\x1f\x8b" or "gzip" in enc:
            try:
                decoded = gzip.decompress(raw)
            except (OSError, EOFError, zlib.error):
                decoded = None
                truncated = raw[:2] == b"\x1f\x8b"
        elif "deflate" in enc:
            try:
                decoded = zlib.decompress(raw)
            except zlib.error:
                try:
                    decoded = zlib.decompress(raw, -zlib.MAX_WBITS)
                except zlib.error:
                    decoded = None
        if decoded is not None:
            raw = decoded
            # 正文已解压就必须剥掉编码/长度头：北斗等源见
            # Content-Encoding: gzip 会二次解压、失败返回空，
            # 分类页永远空列表（云端实测 list=0）。
            hdrs = {
                k: v for k, v in hdrs.items()
                if k.lower() not in ("content-encoding", "content-length")
            }
        return _Resp(status, hdrs, raw, url), truncated
