// MacCMS 通用源 template for Hopeapp. This script is NOT an installed
// module: the Go core embeds it and instantiates one provider per
// server-managed source (GET /maccms/sources), substituting the
// __MACCMS_*__ placeholders per instance (see maccms_sources.go).
// Talks to a MacCMS V10 provide/vod JSON API （采集站）: ac=list for
// categories/catalog/search, ac=detail&ids= for detail. Playback lines
// come from vod_play_from / vod_play_url ($$$ lines, # episodes,
// name$url); lines whose episode URLs are direct .m3u8 links are
// playable as-is, share-page lines are skipped for playback.
// Categories: top-level types are tabs, children are a filter
// group; a parent tab's 全部 aggregates its children client-side
// (MacCMS parents return nothing for t=<parent>). APIs that omit
// type_pid fall back to flat probe-filtered tabs.
var API = "__MACCMS_API__";
var API_ORIGIN = "__MACCMS_ORIGIN__";
var SOURCE_NAME = "__MACCMS_NAME__";

// 地址由伺服器管理（/maccms/sources）：核心按清單逐個實例化呢個
// 腳本並將地址寫入上面嘅 API；伺服器改地址後 app 重新同步清單、
// 核心重新註冊，唔使出新版 app。
function apiBase() {
  return API;
}

function apiOrigin() {
  var match = /^(https?:\/\/[^\/]+)/.exec(apiBase());
  return match ? match[1] : API_ORIGIN;
}

var USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36";
var CLASS_CACHE_KEY = "maccms:tree1";
var CLASS_CACHE_TTL = 12 * 60 * 60 * 1000;
var PROBE_CACHE_KEY = "maccms:probe1";
var PROBE_BUDGET_MS = 4000;
var PROBE_TIMEOUT_MS = 2500;

function loadProbeTotals() {
  try {
    var cached = host.cacheGet(PROBE_CACHE_KEY + "@" + apiBase());
    if (typeof cached === "string" && cached) {
      var parsed = JSON.parse(cached);
      if (parsed && typeof parsed === "object") {
        return parsed;
      }
    }
  } catch (error) {}
  return {};
}

function saveProbeTotals(totals) {
  try {
    host.cacheSet(PROBE_CACHE_KEY + "@" + apiBase(), JSON.stringify(totals), CLASS_CACHE_TTL);
  } catch (error) {}
}


function str(value) {
  return value === undefined || value === null ? "" : String(value);
}

function decodeHtml(text) {
  if (!text) {
    return "";
  }
  var value = String(text);
  value = value.replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">");
  value = value.replace(/&quot;/g, "\"").replace(/&#39;/g, "'").replace(/&#43;/g, "+");
  value = value.replace(/&nbsp;/g, " ");
  return value.trim();
}

function stripTags(text) {
  return decodeHtml(String(text || "").replace(/<[^>]+>/g, " ")).replace(/\s+/g, " ").trim();
}

function apiGet(params, timeoutMs) {
  var query = [];
  for (var key in params) {
    if (params[key] !== undefined && params[key] !== null && params[key] !== "") {
      query.push(encodeURIComponent(key) + "=" + encodeURIComponent(String(params[key])));
    }
  }
  // Some collection APIs rate-limit bursts with HTTP 418 (e.g.
  // aosikazy: ~5 rapid requests, ~5s cooldown; 1 req/s is fine).
  // The parent-tab merge in catalogPage fires one request per
  // child back-to-back, which trips such limits. Retry 418/429
  // after a pause — but only on long-budget calls: categories()
  // quick calls (timeoutMs < 10000) must stay inside their 5s
  // host budget, so they fail fast as before.
  var allowRetry = !(timeoutMs && timeoutMs < 10000);
  var res = null;
  for (var attempt = 0; ; attempt++) {
    try {
      res = host.fetch({
        url: apiBase() + "?" + query.join("&"),
        headers: { Referer: apiOrigin() + "/", "User-Agent": USER_AGENT },
        timeoutMs: timeoutMs || 25000,
        limit: 6 * 1024 * 1024,
        acceptStatus: [400, 403, 404, 500]
      });
      break;
    } catch (error) {
      var status = error && error.status ? Number(error.status) : 0;
      if (!status) {
        var matched = /HTTP (\d{3})/.exec(String((error && error.message) || error || ""));
        status = matched ? Number(matched[1]) : 0;
      }
      if (!allowRetry || (status !== 418 && status !== 429) || attempt >= 2) {
        throw error;
      }
      try {
        host.sleep(attempt === 0 ? 3000 : 5000);
      } catch (sleepError) {}
    }
  }
  var body = String(res.body || "");
  var data = null;
  try {
    data = JSON.parse(body);
  } catch (error) {
    data = null;
  }
  if (!data || typeof data !== "object") {
    throw new Error(SOURCE_NAME + " 接口没有返回有效数据");
  }
  if (data.code !== undefined && Number(data.code) !== 1) {
    throw new Error(SOURCE_NAME + " 接口返回错误：" + str(data.msg || data.code));
  }
  return data;
}

// Category model (user design 2026-12-05): top-level types are the
// tabs (categories()), their children become one filter group
// (filters()), and a parent tab with 全部 selected aggregates its
// children — MacCMS parents do not aggregate server-side
// (t=<parent> returns nothing), so aggregation happens here.
// APIs that omit type_pid entirely (e.g. hongniuzy2) have no tree:
// they fall back to flat tabs with canonical parents probe-filtered
// out, and no filter group.
var PARENT_NAMES = {
  "电影": 1, "电影片": 1, "连续剧": 1, "电视剧": 1, "综艺": 1,
  "综艺片": 1, "动漫": 1, "动漫片": 1, "体育": 1, "体育赛事": 1,
  "短剧": 1
};

var TREE = null; // { tops: [{id,name}], children: {pid: [{id,name}]}, flat: bool }
var TREE_API = ""; // TREE 係邊個 API 地址嘅分類樹，地址變咗要重建

function loadTree() {
  if (TREE && TREE_API === apiBase() && TREE.complete !== false) {
    return TREE;
  }
  var entries = null;
  try {
    var cached = host.cacheGet(CLASS_CACHE_KEY + "@" + apiBase());
    if (typeof cached === "string" && cached) {
      var parsed = JSON.parse(cached);
      if (Array.isArray(parsed) && parsed.length) {
        entries = parsed;
      }
    }
  } catch (error) {}
  if (!entries) {
    // categories() runs under the host's 5s quick-call budget, so
    // keep these fetches short; failures surface as an empty list
    // and the page offers 刷新.
    var data = apiGet({ ac: "list" }, 3500);
    var classes = Array.isArray(data["class"]) ? data["class"] : [];
    entries = [];
    for (var i = 0; i < classes.length; i++) {
      var entry = classes[i] || {};
      var id = str(entry.type_id);
      var name = str(entry.type_name).trim();
      if (!id || !name) {
        continue;
      }
      var pid = entry.type_pid === undefined || entry.type_pid === null ? null : str(entry.type_pid);
      entries.push({ id: id, name: name, pid: pid });
    }
    try {
      host.cacheSet(CLASS_CACHE_KEY + "@" + apiBase(), JSON.stringify(entries), CLASS_CACHE_TTL);
    } catch (error) {}
  }
  TREE = buildTree(entries);
  TREE_API = apiBase();
  return TREE;
}

function buildTree(entries) {
  var hasPid = false;
  var byId = {};
  var i;
  for (i = 0; i < entries.length; i++) {
    byId[entries[i].id] = entries[i];
    if (entries[i].pid !== null && entries[i].pid !== undefined) {
      hasPid = true;
    }
  }
  var tops = [];
  var children = {};
  if (hasPid) {
    for (i = 0; i < entries.length; i++) {
      var e = entries[i];
      var pid = e.pid === null || e.pid === undefined ? "0" : e.pid;
      if (pid === "0" || pid === "" || !byId[pid]) {
        tops.push({ id: e.id, name: e.name });
      } else {
        if (!children[pid]) {
          children[pid] = [];
        }
        children[pid].push({ id: e.id, name: e.name });
      }
    }
    return { tops: tops, children: children, flat: false };
  }
  // No tree available: probe every category once and hide the
  // ones whose t=<id> returns total==0 or an empty list (MacCMS
  // parents like 连续剧/综艺/动漫 return nothing flat). Probe
  // totals are cached with the tree cache; probing is budgeted
  // (PROBE_BUDGET_MS, plus one probe timeout at most — a probe
  // started just inside budget still runs to its own timeout),
  // and unprobed categories stay visible until a later call
  // probes them (complete=false makes loadTree rebuild next
  // time, and categories() reports incomplete so the core never
  // caches the partial list).
  // Network errors keep the tab (fail-open) and are not cached.
  var totals = loadProbeTotals();
  var changed = false;
  var complete = true;
  var probeStart = Date.now();
  var order = entries.slice().sort(function (a, b) {
    return (PARENT_NAMES[b.name] ? 1 : 0) - (PARENT_NAMES[a.name] ? 1 : 0);
  });
  for (i = 0; i < order.length; i++) {
    var oid = order[i].id;
    if (totals[oid] !== undefined) {
      continue;
    }
    if (Date.now() - probeStart > PROBE_BUDGET_MS) {
      complete = false;
      break;
    }
    try {
      var probe = apiGet({ ac: "list", t: oid, pg: 1 }, PROBE_TIMEOUT_MS);
      var total = Number(probe.total) || 0;
      if (!Array.isArray(probe.list) || !probe.list.length) {
        total = 0;
      }
      totals[oid] = total;
      changed = true;
    } catch (error) {
      complete = false;
    }
  }
  if (changed) {
    saveProbeTotals(totals);
  }
  for (i = 0; i < entries.length; i++) {
    var known = totals[entries[i].id];
    if (known === undefined || known > 0) {
      tops.push({ id: entries[i].id, name: entries[i].name });
    }
  }
  return { tops: tops, children: {}, flat: true, complete: complete };
}

function childrenOf(category) {
  var tree = loadTree();
  return tree.children[str(category)] || [];
}

function validCategory(category) {
  var id = str(category);
  if (id === "") {
    return true;
  }
  if (TREE) {
    for (var i = 0; i < TREE.tops.length; i++) {
      if (TREE.tops[i].id === id) {
        return true;
      }
    }
    return false;
  }
  return /^\d+$/.test(id);
}

function categories() {
  var tree = loadTree();
  var items = tree.tops.slice();
  if (tree.complete === false) {
    // 探測未完成：話俾核心知呢份係未完成嘅部分清單，等核心唔好
    // 將佢快取（Go 側 Categories() 收到 {items, incomplete}
    // 會回 ErrCategoriesIncomplete，nativeCategories 唔入
    // rememberCategories）；下次再攞分類嗰陣繼續探測剩低嘅，
    // 探測完成後 tabs 自動刷新，空分類先至隱藏。未探測嘅分類
    // 呢次照舊顯示（fail-open），只係唔會再被快取鎖死。
    return { items: items, incomplete: true };
  }
  return items;
}

function filters(category) {
  var kids = childrenOf(category);
  if (!kids.length) {
    return [];
  }
  var options = [{ id: "", name: "全部" }];
  for (var i = 0; i < kids.length; i++) {
    options.push({ id: kids[i].id, name: kids[i].name });
  }
  return [{ id: "sub", name: "分類", options: options }];
}

function yearOf(vod) {
  var match = /^\d{4}/.exec(str(vod.vod_year));
  return match ? match[0] : "";
}

function serialOf(vod) {
  var value = parseInt(str(vod.vod_serial), 10);
  return isNaN(value) || value < 0 ? 0 : value;
}

function itemOf(vod) {
  var sourceId = str(vod.vod_id);
  var title = str(vod.vod_name).trim();
  var item = {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title,
    name: title,
    cover: str(vod.vod_pic),
    remark: str(vod.vod_remarks),
    categoryName: str(vod.type_name),
    onlineDate: yearOf(vod),
    totalEpisode: serialOf(vod)
  };
  // 列表帶演員名（站方有回 vod_actor 先有）：按演員名搜尋嗰陣
  // 核心關鍵字過濾要查到演員欄，先唔會將站方搵到嘅結果誤殺。
  var actorsText = str(vod.vod_actor).trim();
  if (actorsText) {
    var cast = [];
    var names = actorsText.split(/[,，、\/]+/);
    for (var a = 0; a < names.length && cast.length < 30; a++) {
      var actorName = names[a].trim();
      if (actorName) {
        cast.push({ name: actorName });
      }
    }
    if (cast.length > 0) {
      item.cast = cast;
    }
  }
  return item;
}

function pageOf(data, page) {
  var list = Array.isArray(data.list) ? data.list : [];
  var items = [];
  for (var i = 0; i < list.length; i++) {
    var item = itemOf(list[i] || {});
    if (item.sourceId && item.title) {
      items.push(item);
    }
  }
  var pageCount = Number(data.pagecount) || 0;
  return { items: items, hasMore: items.length > 0 && page < pageCount };
}

function catalogPage(page, category, filters) {
  var current = page > 0 ? page : 1;
  var sub = filters && filters.sub ? str(filters.sub) : "";
  if (sub) {
    return pageOf(apiGet({ ac: "list", t: sub, pg: current }), current);
  }
  var cat = str(category);
  var kids = cat ? childrenOf(cat) : [];
  if (kids.length) {
    // 全部 under a parent tab: merge the same page from every
    // child (parents return nothing server-side).
    var merged = [];
    var seen = {};
    var hasMore = false;
    for (var i = 0; i < kids.length; i++) {
      var part = pageOf(apiGet({ ac: "list", t: kids[i].id, pg: current }), current);
      if (part.hasMore) {
        hasMore = true;
      }
      for (var j = 0; j < part.items.length; j++) {
        var item = part.items[j];
        if (!seen[item.sourceId]) {
          seen[item.sourceId] = true;
          merged.push(item);
        }
      }
    }
    return { items: merged, hasMore: hasMore };
  }
  var params = { ac: "list", pg: current };
  if (cat) {
    params.t = cat;
  }
  return pageOf(apiGet(params), current);
}

function search(page, query) {
  var keyword = str(query).trim();
  if (!keyword) {
    return { items: [], hasMore: false };
  }
  var current = page > 0 ? page : 1;
  return pageOf(apiGet({ ac: "list", wd: keyword, pg: current }), current);
}

// vod_play_from / vod_play_url: lines separated by "$$$" (detail) or
// "," (list), episodes by "#", each episode "name$url".
function playLines(vod) {
  var fromRaw = str(vod.vod_play_from);
  var urlRaw = str(vod.vod_play_url);
  var froms = fromRaw.indexOf("$$$") >= 0 ? fromRaw.split("$$$") : fromRaw.split(",");
  var urls = urlRaw.indexOf("$$$") >= 0 ? urlRaw.split("$$$") : urlRaw.split(",");
  var lines = [];
  for (var i = 0; i < urls.length; i++) {
    var eps = [];
    var parts = str(urls[i]).split("#");
    for (var j = 0; j < parts.length; j++) {
      var part = parts[j];
      if (!part) {
        continue;
      }
      var dollar = part.indexOf("$");
      var name = dollar >= 0 ? part.slice(0, dollar) : "";
      var url = dollar >= 0 ? part.slice(dollar + 1) : part;
      url = url.trim();
      if (/^https?:\/\//.test(url)) {
        eps.push({ name: name.trim(), url: url });
      }
    }
    if (eps.length) {
      lines.push({ name: str(froms[i]).trim() || ("線路" + (i + 1)), eps: eps });
    }
  }
  return lines;
}

function isM3u8Line(line) {
  for (var i = 0; i < line.eps.length; i++) {
    if (line.eps[i].url.indexOf(".m3u8") >= 0) {
      return true;
    }
  }
  return false;
}

// Prefer direct-m3u8 lines (share-page lines are not playable
// directly); among candidates take the one with most episodes.
function bestLineIndex(lines) {
  var best = -1;
  for (var i = 0; i < lines.length; i++) {
    if (!isM3u8Line(lines[i])) {
      continue;
    }
    if (best < 0 || lines[i].eps.length > lines[best].eps.length) {
      best = i;
    }
  }
  if (best >= 0) {
    return best;
  }
  for (var j = 0; j < lines.length; j++) {
    if (best < 0 || lines[j].eps.length > lines[best].eps.length) {
      best = j;
    }
  }
  return best;
}

// Same episode-number extraction as kkys: resolution tokens are not
// episode numbers.
function episodeNumberOf(label) {
  var text = str(label).trim();
  if (!text) {
    return null;
  }
  var match = /第\s*(\d+)\s*[集話话期回]/.exec(text);
  if (match) {
    return parseInt(match[1], 10);
  }
  match = /(?:EP|E)\s*(\d+)/i.exec(text);
  if (match) {
    return parseInt(match[1], 10);
  }
  if (/^\d+$/.test(text)) {
    var bare = parseInt(text, 10);
    // Date-like labels (20221106) are not episode numbers.
    return bare <= 9999 ? bare : null;
  }
  match = /(\d+)/.exec(text);
  if (match) {
    var value = parseInt(match[1], 10);
    if (value <= 9999 && [480, 720, 1080, 1440, 2160].indexOf(value) < 0) {
      return value;
    }
  }
  return null;
}

function fetchDetail(sourceId) {
  var data = apiGet({ ac: "detail", ids: sourceId });
  var list = Array.isArray(data.list) ? data.list : [];
  if (!list.length) {
    throw new Error(SOURCE_NAME + " 没有找到这一部影片");
  }
  return list[0];
}

function detail(sourceId) {
  var sid = str(sourceId).trim();
  if (!sid) {
    throw new Error(SOURCE_NAME + " 剧集 ID 为空");
  }
  var vod = fetchDetail(sid);
  var title = str(vod.vod_name).trim() || sid;
  var actorsText = str(vod.vod_actor).trim();
  var directorText = str(vod.vod_director).trim();
  var desc = stripTags(vod.vod_content);
  var tags = [];
  var classParts = str(vod.vod_class).split(/[,，、\s]+/);
  for (var t = 0; t < classParts.length; t++) {
    var tag = classParts[t].trim();
    if (tag && tags.indexOf(tag) < 0) {
      tags.push(tag);
    }
  }
  var intro = desc;
  var castLines = [];
  if (actorsText) {
    castLines.push("主演：" + actorsText);
  }
  if (directorText) {
    castLines.push("导演：" + directorText);
  }
  if (castLines.length && intro) {
    intro = castLines.join("\n") + "\n\n" + intro;
  } else if (castLines.length) {
    intro = castLines.join("\n");
  }
  var drama = {
    id: host.dramaId(sid),
    source: host.source,
    sourceId: sid,
    title: title,
    name: title,
    intro: intro,
    cover: str(vod.vod_pic),
    tags: tags,
    categoryName: str(vod.type_name),
    onlineDate: yearOf(vod),
    totalEpisode: 0
  };
  var cast = [];
  if (actorsText) {
    var names = actorsText.split(/[,，、\/]+/);
    for (var a = 0; a < names.length && cast.length < 30; a++) {
      var actorName = names[a].trim();
      if (actorName) {
        cast.push({ name: actorName });
      }
    }
  }
  if (cast.length > 0) {
    drama.cast = cast;
  }
  var lines = playLines(vod);
  var best = bestLineIndex(lines);
  if (best < 0) {
    throw new Error(SOURCE_NAME + " 这一部影片暂无可播放的线路");
  }
  var line = lines[best];
  var chapters = [];
  for (var c = 0; c < line.eps.length; c++) {
    var ep = line.eps[c];
    var extracted = episodeNumberOf(ep.name);
    var number = extracted !== null ? extracted : (c + 1);
    // Display titles are plain episode numbers only (user convention
    // 2026-12-03); a single-item title becomes "1".
    var episodeTitle;
    if (line.eps.length === 1) {
      episodeTitle = "1";
    } else if (extracted !== null) {
      episodeTitle = String(extracted);
    } else if (ep.name) {
      episodeTitle = ep.name;
    } else {
      episodeTitle = String(number);
    }
    chapters.push({
      id: host.chapterId(sid, best + "-" + c),
      source: host.source,
      title: episodeTitle,
      currentEpisode: number,
      pageUrl: ep.url,
      referer: apiOrigin() + "/",
      vip: false
    });
  }
  drama.totalEpisode = chapters.length;
  return { drama: drama, chapters: chapters };
}

function chapterKey(chapter) {
  var id = chapter && chapter.id ? String(chapter.id) : "";
  var pos = id.lastIndexOf(":");
  return pos >= 0 ? id.slice(pos + 1) : id;
}

function sourceIdOf(chapter) {
  var parts = String((chapter && chapter.id) || "").split(":");
  return parts.length >= 3 ? parts[1] : "";
}

function lineQuality(name) {
  var text = str(name);
  if (/4\s?K/i.test(text)) {
    return 2160;
  }
  var matched = /(2160|1440|1080|720|480)/.exec(text);
  if (!matched) {
    return 0;
  }
  var value = Number(matched[1]);
  return value >= 480 && value <= 2160 ? value : 0;
}

function resolveMedia(task) {
  var chapter = (task && task.chapter) || {};
  var key = chapterKey(chapter);
  var keyMatch = /^(\d+)-(\d+)$/.exec(key);
  var sid = sourceIdOf(chapter);
  var options = [];
  var lastError = null;
  if (keyMatch && sid) {
    try {
      var vod = fetchDetail(sid);
      var lines = playLines(vod);
      var ownLine = parseInt(keyMatch[1], 10);
      var epIndex = parseInt(keyMatch[2], 10);
      var order = [];
      if (ownLine >= 0 && ownLine < lines.length) {
        order.push(ownLine);
      }
      for (var i = 0; i < lines.length; i++) {
        if (i !== ownLine && isM3u8Line(lines[i])) {
          order.push(i);
        }
      }
      var seen = {};
      for (var o = 0; o < order.length; o++) {
        var line = lines[order[o]];
        var ep = line.eps[epIndex];
        if (!ep || seen[ep.url]) {
          continue;
        }
        seen[ep.url] = true;
        options.push({
          url: ep.url,
          referer: apiOrigin() + "/",
          quality: lineQuality(line.name),
          label: line.name
        });
      }
    } catch (error) {
      lastError = error;
    }
  }
  if (options.length === 0 && /^https?:\/\//.test(str(chapter.pageUrl))) {
    // Re-fetch unavailable (or chapter predates the key scheme): the
    // direct episode URL captured at detail time still plays.
    options.push({
      url: str(chapter.pageUrl),
      referer: str(chapter.referer) || (apiOrigin() + "/"),
      quality: 0,
      label: ""
    });
  }
  if (options.length === 0) {
    throw lastError || new Error(SOURCE_NAME + " 这一集缺少播放地址");
  }
  // Fresh root object (never hang variants off options[0] itself, or
  // media.variants[0] === media and host serialization fails).
  var primary = options[0];
  var media = { url: primary.url, referer: primary.referer, quality: primary.quality, label: primary.label };
  media.variants = options.slice();
  return media;
}

module.exports = {
  validCategory: validCategory,
  categories: categories,
  filters: filters,
  catalogPage: catalogPage,
  search: search,
  detail: detail,
  resolveMedia: resolveMedia
};
