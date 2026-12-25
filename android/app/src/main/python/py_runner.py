# 仓鼠 py 源运行器：Kotlin 经 Chaquopy 调 call(json) -> json。
# 每源按文件路径独立加载（模块名带 scope+id 哈希，防同名冲突），
# Spider 实例缓存复用（cookie/cache 跨调用保留）；文件 mtime
# 变化时重载。异常转 {error: "..."} 可读文本，不抛给宿主。
import hashlib
import importlib.util
import json
import os
import sys
import threading
import traceback

_LOCK = threading.RLock()
_INSTANCES = {}  # key -> (mtime, spider)
_KEY_LOCKS = {}  # key -> RLock：同源串行、不同源并行


def _key_lock(key):
    with _LOCK:
        lock = _KEY_LOCKS.get(key)
        if lock is None:
            lock = _KEY_LOCKS[key] = threading.RLock()
        return lock


def set_proxy(url):
    # Kotlin 每次调用前写入系统代理（空串=无代理直连），
    # base.spider 每请求现读。Go 核心走系统代理，py 不跟
    # 时大部分源在真机直连被拦、分类页只剩骨架屏。
    os.environ["CANGSHU_PROXY"] = url or ""
    return "ok"


def _load(path, key):
    mtime = os.path.getmtime(path)
    cached = _INSTANCES.get(key)
    if cached and cached[0] == mtime:
        return cached[1]
    mod_name = "cangshu_py_" + hashlib.md5(key.encode()).hexdigest()[:16]
    spec = importlib.util.spec_from_file_location(mod_name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[mod_name] = module
    spec.loader.exec_module(module)
    spider = module.Spider()
    try:
        spider.init("")
    except TypeError:
        spider.init()
    _INSTANCES[key] = (mtime, spider)
    return spider


def _jsonable(value):
    if value is None or isinstance(value, (str, int, float, bool)):
        return value
    if isinstance(value, dict):
        return {str(k): _jsonable(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_jsonable(v) for v in value]
    return str(value)


def call(payload_json):
    try:
        req = json.loads(payload_json)
        path = req["path"]
        key = req.get("key") or path
        action = req["action"]
        args = req.get("args") or []
        # 只锁同源：旧版全局锁 + Kotlin 单线程池时，一个源
        # 网络重试几十秒会堵住后面所有源的分类/列表。
        with _key_lock(key):
            with _LOCK:
                spider = _load(path, key)
            fn = getattr(spider, action)
            result = fn(*args)
        return json.dumps({"ok": True, "result": _jsonable(result)}, ensure_ascii=False)
    except ModuleNotFoundError as e:
        return json.dumps(
            {"ok": False, "error": "该 py 源缺少依赖模块：%s（软件未内置）" % e.name},
            ensure_ascii=False,
        )
    except Exception as e:  # noqa: BLE001 - 转可读错误给 UI
        detail = "".join(traceback.format_exception_only(type(e), e)).strip()
        return json.dumps({"ok": False, "error": "py 源运行出错：%s" % detail}, ensure_ascii=False)


def evict(key):
    with _key_lock(key):
        with _LOCK:
            item = _INSTANCES.pop(key, None)
        if item:
            try:
                item[1].destroy()
            except Exception:
                pass
    return "ok"
