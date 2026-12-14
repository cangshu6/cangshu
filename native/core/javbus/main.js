// JavBus 日本AV 資料源（核心內建，tabOnly）：只做目錄/詳情/女優
// metadata，唔抽磁力、唔播放（resolveMedia 直接 throw）。
// 解析規則跟 2026-12-14 prototype 實測（javbus_parse.py）：
//   列表 a.movie-box（兩個 <date>：番號、日期；img title 係標題）
//   女優 a.avatar-box[href=/star/<id>]（img title 係名）
//   詳情 h3 + a.bigImage + div.col-md-3.info p>span.header 欄位
//   類別 span.genre a[href*=/genre/]（演員亦用 span.genre，靠 href 分流）
//   演員 #avatar-waterfall a.avatar-box
//   女優簡介 .photo-info span.pb10 + p（標籤: 值，欄位集逐人不同）
// 注意：200 唔等於成功（部分網絡會被導去 /doc/driver-verify 或
// 年齡驗證頁），每種頁都要驗內容 selector；搜尋無結果回 404，
// 係正常空結果，唔 throw。封面圖要帶 Referer 先載到（核心封面
// 載入預設用 baseUrl 做 Referer，啱啱好）。
"use strict";

var BASE = "https://www.javbus.com";
var USER_AGENT =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

// ---------- 小工具 ----------
function str(value) {
  return value === null || value === undefined ? "" : String(value);
}

function decodeEntities(text) {
  return str(text)
    .replace(/&#x([0-9a-fA-F]+);/g, function (_, hex) {
      return String.fromCharCode(parseInt(hex, 16));
    })
    .replace(/&#(\d+);/g, function (_, dec) {
      return String.fromCharCode(parseInt(dec, 10));
    })
    .replace(/&nbsp;/gi, " ")
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&apos;/gi, "'")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/&amp;/gi, "&");
}

function textOf(html) {
  return decodeEntities(str(html).replace(/<[^>]+>/g, " "))
    .replace(/\s+/g, " ")
    .trim();
}

function attrOf(tag, name) {
  var match = new RegExp("\\b" + name + '\\s*=\\s*"([^"]*)"', "i").exec(tag || "");
  if (!match) {
    match = new RegExp("\\b" + name + "\\s*=\\s*'([^']*)'", "i").exec(tag || "");
  }
  return match ? decodeEntities(match[1]) : "";
}

function absUrl(url) {
  var value = str(url).trim();
  if (!value) {
    return "";
  }
  if (/^https?:\/\//i.test(value)) {
    return value;
  }
  if (value.indexOf("//") === 0) {
    return "https:" + value;
  }
  if (value.charAt(0) === "/") {
    return BASE + value;
  }
  return BASE + "/" + value;
}

// nowprinting.gif 係站方「無頭像」placeholder（兩個 host 形態），當空。
function cleanAvatar(url) {
  var value = absUrl(url);
  return value.indexOf("nowprinting") >= 0 ? "" : value;
}

function slugOf(href) {
  var path = str(href).split(/[?#]/)[0].replace(/\/+$/, "");
  var slug = path.slice(path.lastIndexOf("/") + 1);
  try {
    return decodeURIComponent(slug);
  } catch (error) {
    return slug;
  }
}

// href 路徑 -> ref kind/id：/genre/1 -> {kind:"genre",id:"1"}；
// /uncensored/studio/3h -> {kind:"uncensored-studio",id:"3h"}。
// uncensored 前綴保留，Dart 撳 tag 時用返同一 kind 砌 category。
function refOfHref(href) {
  var path = str(href).replace(/^https?:\/\/[^/]+/i, "").split(/[?#]/)[0];
  var parts = path.split("/").filter(function (part) { return part !== ""; });
  var prefix = "";
  if (parts[0] === "uncensored") {
    prefix = "uncensored-";
    parts = parts.slice(1);
  }
  if (parts.length >= 2 && /^(genre|studio|label|series|director|star)$/.test(parts[0])) {
    return { kind: prefix + parts[0], id: parts[1] };
  }
  return null;
}

// ---------- fetch ----------
// 回 HTML 字串；404 回 null（搜尋/女優搜尋無結果係正常空結果）。
// 磁力區一攞到就剔走，解析層永遠唔接觸磁力表/magnet URI。
// Accept-Language 必須係中文：實測 en/ja/無語言會被導去
// /doc/driver-verify，zh-TW 同 zh-CN 都直接回內容。所以第一路
// zh-TW 撞驗證頁/內容唔啱 marker 時，後備路換 zh-CN 再試一次；
// 兩路都唔得先 throw，錯誤訊息分明網絡/驗證/內容三類。
function fetchAttempt(path, language) {
  var res;
  try {
    res = host.fetch({
      url: BASE + path,
      headers: {
        "User-Agent": USER_AGENT,
        "Accept-Language": language,
        Referer: BASE + "/"
      },
      timeoutMs: 25000,
      limit: 6 * 1024 * 1024,
      acceptStatus: [404]
    });
  } catch (error) {
    var status = error && error.status ? Number(error.status) : 0;
    if (!status) {
      var matched = /HTTP (\d{3})/.exec(str((error && error.message) || error));
      status = matched ? Number(matched[1]) : 0;
    }
    if (status === 404) {
      return { kind: "missing" };
    }
    if (status === 429 || status === 503) {
      return { kind: "ratelimit", status: status };
    }
    var errBody = str(error && error.body);
    if ((error && error.blocked) || errBody.indexOf("driver-verify") >= 0) {
      return { kind: "verify" };
    }
    return {
      kind: "network",
      message: str((error && error.message) || error)
    };
  }
  if (res && Number(res.status) === 404) {
    return { kind: "missing" };
  }
  if (res && (Number(res.status) === 429 || Number(res.status) === 503)) {
    return { kind: "ratelimit", status: Number(res.status) };
  }
  var body = str(res && res.body);
  if ((res && res.blocked) || body.indexOf("driver-verify") >= 0) {
    return { kind: "verify" };
  }
  return {
    kind: "ok",
    body: body
      .replace(/<table[^>]+id="magnet-table"[\s\S]*?<\/table>/gi, "")
      .replace(/magnet:\?[^\s"'<>]+/gi, "")
  };
}

function fetchPageOnce(path, marker) {
  var first = fetchAttempt(path, "zh-TW,zh;q=0.9");
  if (first.kind === "missing") {
    return null;
  }
  if (first.kind === "ok" && (!marker || first.body.indexOf(marker) >= 0)) {
    return first.body;
  }
  if (first.kind === "ratelimit") {
    var limited = new Error("ratelimit");
    limited.ratelimit = true;
    throw limited;
  }
  // 後備路：換 zh-CN 再試一次（驗證頁/內容異常先行，網絡錯誤
  // 唔重試，避免兩次 25 秒 timeout 撞模組 60 秒上限）。
  if (first.kind === "network") {
    throw new Error("JavBus 网络请求失败：" + first.message);
  }
  var second = fetchAttempt(path, "zh-CN,zh;q=0.9");
  if (second.kind === "missing") {
    return null;
  }
  if (second.kind === "ok" && (!marker || second.body.indexOf(marker) >= 0)) {
    return second.body;
  }
  if (second.kind === "ratelimit") {
    var limited2 = new Error("ratelimit");
    limited2.ratelimit = true;
    throw limited2;
  }
  if (second.kind === "network") {
    throw new Error("JavBus 网络请求失败：" + second.message);
  }
  if (first.kind === "verify" || second.kind === "verify") {
    throw new Error("JavBus 需要先完成网站验证，暂时无法读取资料，请稍后再试");
  }
  // 兩路都攞到頁但冇預期內容：交返第二路俾 requireContent
  // 出內容異常錯誤（解析/站方改版類，唔同驗證混埋）。
  return second.body;
}

// 頁面快取：同頁 10 分鐘內唔重複打站（入 tab／翻頁／女優檢查
// 共用），減少請求密度；撞限流時 6 小時內舊快取照出，唔好成版
// 失敗。快取喺 JS 模組記憶體，App 重啟即清。
var pageCache = {};
var CACHE_FRESH_MS = 10 * 60 * 1000;
var CACHE_STALE_MS = 6 * 60 * 60 * 1000;

function fetchPage(path, marker) {
  var cached = pageCache[path];
  var now = Date.now();
  if (cached && now - cached.at < CACHE_FRESH_MS) {
    return cached.body;
  }
  // 503/429 係站方限流（實測 javbus.com 密打回 503、停一陣
  // 自動恢復；javbus.org 係歐美版唔係日本版鏡像，唔可用）：
  // 指數退避重試兩次（0.8 秒、2.5 秒），上限約 3.3 秒等待，
  // 唔撞模組 60 秒上限；仍限流就出舊快取，無快取先報錯。
  var delays = [800, 2500];
  for (var attempt = 0; ; attempt++) {
    try {
      var body = fetchPageOnce(path, marker);
      if (body !== null) {
        pageCache[path] = { at: Date.now(), body: body };
      }
      return body;
    } catch (error) {
      if (!error || !error.ratelimit) {
        if (cached && now - cached.at < CACHE_STALE_MS) {
          return cached.body;
        }
        throw error;
      }
      if (attempt < delays.length) {
        if (host.sleep) {
          host.sleep(delays[attempt]);
        }
        continue;
      }
      if (cached && now - cached.at < CACHE_STALE_MS) {
        return cached.body;
      }
      throw new Error(
        "JavBus 站方限流（HTTP 503），请求太频繁，请稍后再试"
      );
    }
  }
}

function requireContent(html, marker) {
  if (html.indexOf(marker) < 0) {
    throw new Error("JavBus 页面内容异常：未找到预期资料（可能需要年龄验证或网站已改版），请稍后再试");
  }
}

// ---------- 解析（純函數，可獨立測試） ----------
// 列表 img 係 /pics/thumb/<code>.jpg 細縮圖（147×200），直圖卡
// 放大必糊；同一張圖嘅大版係 /pics/cover/<code>_b.jpg（800×536
// 橫圖），列表直圖經 coverAlign right 裁右側主體。只改符合 thumb
// 形態嘅 URL，唔符合（其他路徑／副檔名）原樣保留。
function largeCover(url) {
  return str(url).replace(
    /\/pics\/thumb\/([^/?#]+)\.jpg(?=$|[?#])/i,
    "/pics/cover/$1_b.jpg"
  );
}

function parseMovieList(html) {
  var items = [];
  var re = /<a\b([^>]*\bclass="movie-box"[^>]*)>([\s\S]*?)<\/a>/g;
  var match;
  while ((match = re.exec(html)) !== null) {
    var href = attrOf(match[1], "href");
    var body = match[2];
    var slug = slugOf(href);
    if (!slug) {
      continue;
    }
    var dates = [];
    var dateRe = /<date>([^<]*)<\/date>/g;
    var dateMatch;
    while ((dateMatch = dateRe.exec(body)) !== null) {
      dates.push(textOf(dateMatch[1]));
    }
    var img = /<img\b[^>]*>/i.exec(body);
    var title = img ? attrOf(img[0], "title") : "";
    var cover = img ? largeCover(absUrl(attrOf(img[0], "src"))) : "";
    var tags = [];
    var tagDiv = /class="item-tag">([\s\S]*?)<\/div>/.exec(body);
    if (tagDiv) {
      var btnRe = /<button[^>]*>([^<]+)<\/button>/g;
      var btn;
      while ((btn = btnRe.exec(tagDiv[1])) !== null) {
        var tag = textOf(btn[1]);
        if (tag && tags.indexOf(tag) < 0) {
          tags.push(tag);
        }
      }
    }
    var code = dates[0] || "";
    items.push({
      id: host.dramaId(slug),
      source: host.source,
      sourceId: slug,
      title: title || code || slug,
      name: title || code || slug,
      cover: cover,
      onlineDate: dates[1] || "",
      tags: tags,
      remark: code,
      badge: code,
      description: "",
      desc: "",
      intro: "",
      folder: false
    });
  }
  return items;
}

function parseActressList(html) {
  var items = [];
  var seen = {};
  var re = /<a\b([^>]*\bclass="avatar-box[^"]*"[^>]*)>([\s\S]*?)<\/a>/g;
  var match;
  while ((match = re.exec(html)) !== null) {
    var href = attrOf(match[1], "href");
    var ref = refOfHref(href);
    if (!ref || ref.kind !== "star" || seen[ref.id]) {
      continue;
    }
    seen[ref.id] = true;
    var body = match[2];
    var img = /<img\b[^>]*>/i.exec(body);
    var name = img ? attrOf(img[0], "title") : "";
    if (!name) {
      // searchstar 個名夾住 button，剝走 button 先取文字。
      name = textOf(body.replace(/<button[\s\S]*?<\/button>/g, ""));
    }
    var sourceId = "actress:" + ref.id;
    var item = {
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: name || ref.id,
      name: name || ref.id,
      cover: img ? cleanAvatar(attrOf(img[0], "src")) : "",
      onlineDate: "",
      remark: "",
      description: "",
      desc: "",
      intro: "",
      folder: false
    };
    var btn = /<button[^>]*>([^<]+)<\/button>/.exec(body);
    if (btn && textOf(btn[1])) {
      item.tags = [textOf(btn[1])];
    }
    items.push(item);
  }
  return items;
}

function hasNext(html) {
  return html.indexOf('id="next"') >= 0;
}

var FIELD_LABELS = {
  "識別碼": "code", "识别码": "code",
  "發行日期": "releaseDate", "发行日期": "releaseDate",
  "長度": "duration", "长度": "duration",
  "導演": "director", "导演": "director",
  "製作商": "studio", "制作商": "studio",
  "發行商": "label", "发行商": "label",
  "系列": "series"
};

function parseDetail(html, slug) {
  var h3 = /<h3>([\s\S]*?)<\/h3>/.exec(html);
  var title = h3 ? textOf(h3[1]) : "";
  var big = /<a\b([^>]*\bclass="bigImage"[^>]*)>/.exec(html);
  var cover = big ? absUrl(attrOf(big[1], "href")) : "";

  var infoStart = html.indexOf('class="col-md-3 info"');
  var infoEnd = html.indexOf('id="star-div"', infoStart);
  var segment = infoStart >= 0
    ? html.slice(infoStart, infoEnd > infoStart ? infoEnd : undefined)
    : html;
  var fields = {};
  var pRe = /<p[^>]*>([\s\S]*?)<\/p>/g;
  var p;
  while ((p = pRe.exec(segment)) !== null) {
    var labelMatch = /<span class="header"[^>]*>([^<]+)<\/span>/.exec(p[1]);
    if (!labelMatch) {
      continue;
    }
    var label = textOf(labelMatch[1]).replace(/[:：]$/, "").trim();
    var key = FIELD_LABELS[label];
    if (!key || fields[key]) {
      continue;
    }
    var rest = p[1].replace(/<span class="header"[^>]*>[^<]+<\/span>/, "");
    var link = /<a\b([^>]*)>([\s\S]*?)<\/a>/.exec(rest);
    var value = textOf(rest).replace(/^[:：]\s*/, "").trim();
    var ref = link ? refOfHref(attrOf(link[1], "href")) : null;
    fields[key] = {
      label: label,
      value: value,
      // 連結型欄位 id 在 href 尾段；純文字欄位 id 空，kind 用欄位名。
      kind: ref ? ref.kind : key,
      id: ref ? ref.id : "",
      name: link ? textOf(link[2]) : value
    };
  }

  var genres = [];
  var genreRe = /<span class="genre"><label>[\s\S]*?<a\b([^>]*)>([^<]+)<\/a>/g;
  var genre;
  while ((genre = genreRe.exec(html)) !== null) {
    var genreRef = refOfHref(attrOf(genre[1], "href"));
    if (genreRef && /genre$/.test(genreRef.kind)) {
      genres.push({ kind: genreRef.kind, id: genreRef.id, name: textOf(genre[2]) });
    }
  }

  var cast = [];
  var castStart = html.indexOf('id="avatar-waterfall"');
  if (castStart >= 0) {
    var castEnd = html.indexOf("</div>", html.indexOf("</a>", castStart));
    // avatar-waterfall 內每個演員一個 avatar-box；逐個抽，唔靠 div 邊界。
    var castRe = /<a\b([^>]*\bclass="avatar-box[^"]*"[^>]*)>([\s\S]*?)<\/a>/g;
    castRe.lastIndex = castStart;
    var castMatch;
    var seenCast = {};
    while ((castMatch = castRe.exec(html)) !== null) {
      // 推薦區/頁尾唔會有 avatar-box；但磁力投稿區之後嘅唔算演員。
      var magnetAt = html.indexOf('id="mag-submit"', castStart);
      if (magnetAt >= 0 && castMatch.index > magnetAt) {
        break;
      }
      var castRef = refOfHref(attrOf(castMatch[1], "href"));
      if (!castRef || castRef.kind !== "star" || seenCast[castRef.id]) {
        continue;
      }
      seenCast[castRef.id] = true;
      var castImg = /<img\b[^>]*>/i.exec(castMatch[2]);
      cast.push({
        name: castImg ? attrOf(castImg[0], "title") : textOf(castMatch[2]),
        avatar: castImg ? cleanAvatar(attrOf(castImg[0], "src")) : "",
        actor: castRef.id
      });
    }
    void castEnd;
  }

  return { title: title, cover: cover, fields: fields, genres: genres, cast: cast, slug: slug };
}

function parseStar(html, starId) {
  var nameMatch = /class="pb10">([^<]+)<\/span>/.exec(html);
  var name = nameMatch ? textOf(nameMatch[1]) : "";
  var avatarMatch = new RegExp(
    '<img[^>]+src="([^"]*/actress/' + starId.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + '_a\\.jpg)"'
  ).exec(html);
  var lines = [];
  var infoStart = html.indexOf('class="photo-info"');
  if (infoStart >= 0) {
    var infoEnd = html.indexOf("</div>", infoStart);
    var segment = html.slice(infoStart, infoEnd > infoStart ? infoEnd : undefined);
    var pRe = /<p>([^<]+)<\/p>/g;
    var p;
    while ((p = pRe.exec(segment)) !== null) {
      var line = textOf(p[1]);
      if (line) {
        lines.push(line.replace(/\s*[:：]\s*/, ": "));
      }
    }
  }
  return {
    name: name,
    avatar: avatarMatch ? cleanAvatar(avatarMatch[1]) : "",
    lines: lines
  };
}

// ---------- contract ----------
function categories() {
  return [
    { id: "censored", name: "有碼" },
    { id: "uncensored", name: "無碼" },
    { id: "actresses", name: "女優" }
  ];
}

var LIST_KINDS = { genre: 1, studio: 1, label: 1, series: 1, director: 1, star: 1 };

function validCategory(category) {
  var cat = str(category).trim();
  if (!cat || cat === "censored" || cat === "uncensored" || cat === "actresses") {
    return true;
  }
  if (cat.indexOf("searchstar:") === 0) {
    return cat.length > "searchstar:".length;
  }
  var match = /^(uncensored-)?([a-z]+):([A-Za-z0-9_-]+)$/.exec(cat);
  if (match && LIST_KINDS[match[2]]) {
    return true;
  }
  return /^actor:[A-Za-z0-9_-]+$/.test(cat);
}

// category -> {path, actresses:boolean, paged:boolean}，唔認得回 null。
function catalogPath(page, category) {
  var cat = str(category).trim() || "censored";
  if (cat === "censored") {
    return { path: page > 1 ? "/page/" + page : "/", actresses: false };
  }
  if (cat === "uncensored") {
    return { path: page > 1 ? "/uncensored/page/" + page : "/uncensored", actresses: false };
  }
  if (cat === "actresses") {
    return { path: page > 1 ? "/actresses/" + page : "/actresses", actresses: true };
  }
  if (cat.indexOf("searchstar:") === 0) {
    var name = cat.slice("searchstar:".length).trim();
    if (!name || page > 1) {
      return { empty: true };
    }
    return { path: "/searchstar/" + encodeURIComponent(name), actresses: true, single: true };
  }
  var actor = /^actor:([A-Za-z0-9_-]+)$/.exec(cat);
  if (actor) {
    cat = "star:" + actor[1];
  }
  var match = /^(uncensored-)?([a-z]+):([A-Za-z0-9_-]+)$/.exec(cat);
  if (match && LIST_KINDS[match[2]]) {
    var base = (match[1] ? "/uncensored/" : "/") + match[2] + "/" + match[3];
    return { path: page > 1 ? base + "/" + page : base, actresses: false };
  }
  return null;
}

function catalogPage(page, category) {
  var current = page > 0 ? Math.floor(page) : 1;
  var dbTarget = dbCatalogPath(current, category);
  if (dbTarget) {
    if (dbTarget.empty) return { items: [], hasMore: false };
    try {
      var dbHtml = fetchDB(dbTarget.path);
      if (dbHtml === null) return { items: [], hasMore: false };
      var dbItems = dbTarget.actresses
        ? parseDBActresses(dbHtml)
        : parseDBList(dbHtml);
      if (dbItems.length > 0 || current > 1) {
        return {
          items: dbItems,
          hasMore: !dbTarget.single && dbItems.length > 0 &&
            dbHasNext(dbHtml, current)
        };
      }
      // JavDB 回空（可能改版/擋），跌返 JavBus。
    } catch (error) {
      // db- 女優/片商等 JavBus 無對應 id，唔可以跌返錯頁。
      if (/:(db-)/.test(str(category))) throw error;
    }
  }
  var target = catalogPath(current, category);
  if (!target) {
    throw new Error("JavBus 未知分类：" + str(category));
  }
  if (target.empty) {
    return { items: [], hasMore: false };
  }
  var html = fetchPage(target.path, 'id="waterfall"');
  if (html === null) {
    return { items: [], hasMore: false };
  }
  requireContent(html, 'id="waterfall"');
  var items = target.actresses ? parseActressList(html) : parseMovieList(html);
  return { items: items, hasMore: !target.single && items.length > 0 && hasNext(html) };
}

function search(page, query) {
  var current = page > 0 ? Math.floor(page) : 1;
  var q = str(query).trim();
  if (!q) {
    return { items: [], hasMore: false };
  }
  try {
    var dbHtml = fetchDB(
      "/search?q=" + encodeURIComponent(q) + "&f=all" +
        (current > 1 ? "&page=" + current : "")
    );
    if (dbHtml !== null) {
      var dbItems = parseDBList(dbHtml);
      if (dbItems.length > 0 || current > 1) {
        return {
          items: dbItems,
          hasMore: dbItems.length > 0 && dbHasNext(dbHtml, current)
        };
      }
    }
  } catch (error) {
    // 跌返 JavBus 搜尋。
  }
  var path = "/search/" + encodeURIComponent(q) + (current > 1 ? "/" + current : "");
  var html = fetchPage(path, 'id="waterfall"');
  if (html === null) {
    return { items: [], hasMore: false };
  }
  requireContent(html, 'id="waterfall"');
  var items = parseMovieList(html);
  return { items: items, hasMore: items.length > 0 && hasNext(html) };
}

function detail(sourceId) {
  var sid = str(sourceId).trim();
  if (!sid) {
    throw new Error("JavBus 条目 ID 为空");
  }
  if (sid.indexOf("actress:db-") === 0) {
    var dbActorId = sid.slice("actress:db-".length);
    var actorHtml = fetchDB("/actors/" + dbActorId);
    if (actorHtml === null) {
      throw new Error("JavDB 找不到这位女优");
    }
    var actorName = /<title>\s*([^|<]+?)\s*\|/.exec(actorHtml);
    var actorAvatar = new RegExp(
      'src="(https://c0\.jdbstatic\.com/avatars/[^"]*/' + dbActorId + '\.jpg)"'
    ).exec(actorHtml);
    var works = parseDBList(actorHtml).length;
    var bio = works > 0 ? "作品: " + works + " 部（第一页）" : "";
    return {
      drama: {
        id: host.dramaId(sid),
        source: host.source,
        sourceId: sid,
        title: actorName ? textOf(actorName[1]) : dbActorId,
        name: actorName ? textOf(actorName[1]) : dbActorId,
        cover: actorAvatar ? actorAvatar[1] : "",
        onlineDate: "",
        tags: [],
        remark: "actress",
        description: bio,
        desc: bio,
        intro: bio,
        cast: [],
        totalEpisode: 0
      },
      cast: [],
      chapters: []
    };
  }
  if (sid.indexOf("actress:") === 0) {
    var starId = sid.slice("actress:".length);
    if (!/^[A-Za-z0-9_-]+$/.test(starId)) {
      throw new Error("JavBus 女优 ID 无效");
    }
    var starHtml = fetchPage("/star/" + starId, 'class="pb10"');
    if (starHtml === null) {
      throw new Error("JavBus 找不到这位女优");
    }
    requireContent(starHtml, 'class="pb10"');
    var star = parseStar(starHtml, starId);
    var bio = star.lines.join("\n");
    return {
      drama: {
        id: host.dramaId(sid),
        source: host.source,
        sourceId: sid,
        title: star.name || starId,
        name: star.name || starId,
        cover: star.avatar,
        onlineDate: "",
        tags: [],
        remark: "actress",
        description: bio,
        desc: bio,
        intro: bio,
        cast: [],
        totalEpisode: 0
      },
      cast: [],
      chapters: []
    };
  }

  if (/[\/\s]/.test(sid)) {
    throw new Error("JavBus 条目 ID 无效");
  }
  var parsed = null;
  try {
    var searchHtml = fetchDB(
      "/search?q=" + encodeURIComponent(sid) + "&f=all"
    );
    var videoId = null;
    if (searchHtml !== null) {
      var itemRe = /<a\b[^>]*href="\/v\/([A-Za-z0-9]+)"[^>]*>([\s\S]*?)<\/a>/g;
      var item;
      while ((item = itemRe.exec(searchHtml)) !== null) {
        var codeInItem = /class="video-title"><strong>([^<]+)<\/strong>/.exec(item[2]);
        if (codeInItem && textOf(codeInItem[1]).toUpperCase() ===
            sid.toUpperCase()) {
          videoId = item[1];
          break;
        }
      }
    }
    if (videoId) {
      var dbDetailHtml = fetchDB("/v/" + videoId);
      if (dbDetailHtml !== null) {
        var candidate = parseDBDetail(dbDetailHtml);
        if (candidate.fields.code) parsed = candidate;
      }
    }
  } catch (error) {
    parsed = null;
  }
  var html = null;
  if (!parsed) {
    html = fetchPage("/" + encodeURIComponent(sid), "bigImage");
  }
  if (!parsed) {
    if (html === null) {
      throw new Error("JavBus 找不到这部作品");
    }
    requireContent(html, "bigImage");
    parsed = parseDetail(html, sid);
  }
  var fields = parsed.fields;
  var code = fields.code ? fields.code.value : "";

  // tags 係編碼 refs：'genre|<id>|<名>'，無連結純文字 id 空
  // 'studio||<名>'；uncensored 頁 kind 帶 uncensored- 前綴。
  var tags = [];
  parsed.genres.forEach(function (genre) {
    tags.push(genre.kind + "|" + genre.id + "|" + genre.name);
  });
  ["studio", "label", "series", "director"].forEach(function (key) {
    var field = fields[key];
    if (field && field.name) {
      tags.push(field.kind + "|" + field.id + "|" + field.name);
    }
  });

  var lines = [];
  [
    ["code", "識別碼"],
    ["releaseDate", "發行日期"],
    ["duration", "長度"],
    ["studio", "製作商"],
    ["label", "發行商"],
    ["series", "系列"],
    ["director", "導演"],
    ["score", "評分"]
  ].forEach(function (pair) {
    var field = fields[pair[0]];
    if (field && field.value) {
      lines.push(pair[1] + ": " + field.value);
    }
  });
  var description = lines.join("\n");

  return {
    drama: {
      id: host.dramaId(sid),
      source: host.source,
      sourceId: sid,
      title: parsed.title || code || sid,
      name: parsed.title || code || sid,
      cover: parsed.cover,
      onlineDate: fields.releaseDate ? fields.releaseDate.value : "",
      tags: tags,
      remark: code,
      badge: code,
      description: description,
      desc: description,
      intro: description,
      cast: parsed.cast,
      totalEpisode: 0
    },
    cast: parsed.cast,
    chapters: []
  };
}

function resolveMedia() {
  throw new Error("JavBus 只提供资料，不提供播放");
}

function needsExtraMetadata(drama) {
  if (!drama || typeof drama !== "object") {
    return false;
  }
  var sid = str(drama.sourceId);
  if (!sid || sid.indexOf("actress:") === 0) {
    return false;
  }
  var desc = str(drama.description) || str(drama.intro) || str(drama.desc);
  var tags = Array.isArray(drama.tags) ? drama.tags : [];
  var hasRefs = tags.some(function (tag) { return str(tag).indexOf("|") >= 0; });
  return !desc || !hasRefs;
}

function extraMetadata(drama, id) {
  try {
    var sid = str(drama && drama.sourceId) || str(id);
    if (!sid || sid.indexOf("actress:") === 0 || /[\/\s]/.test(sid)) {
      return null;
    }
    var d = detail(sid).drama;
    return {
      id: host.dramaId(sid),
      source: host.source,
      sourceId: sid,
      title: d.title,
      name: d.title,
      cover: d.cover,
      coverUrl: d.cover,
      description: d.description,
      desc: d.desc,
      intro: d.intro,
      tags: d.tags,
      onlineDate: d.onlineDate,
      remark: d.remark,
      badge: d.badge
    };
  } catch (error) {
    return null;
  }
}

module.exports = {
  validCategory: validCategory,
  categories: categories,
  catalogPage: catalogPage,
  search: search,
  detail: detail,
  resolveMedia: resolveMedia,
  needsExtraMetadata: needsExtraMetadata,
  extraMetadata: extraMetadata
};

// ---------- JavDB 主源（JavBus 後備） ----------
// 實測 2026-12-14：javdb.com 有碼/女優/搜尋/詳情/片商/系列/
// 導演公開，連打 8 頁無限流（每頁約 0.3 秒）；無碼同類別列表
// 要登入（302 /login），嗰兩類自動行 JavBus。鏡像 javdb581.com
// 實測 200，主域名網絡/限流失敗時輪換。封面 c0.jdbstatic.com
// 800x539 橫圖，列表直圖 coverAlign right 裁右側同 JavBus 一致。
// 磁力：HTML 一攞到剔走 magnet 連結同磁鏈標籤，解析層唔接觸。
var DB_BASES = ["https://javdb.com", "https://javdb581.com"];

function fetchDBOnce(base, path) {
  var res;
  try {
    res = host.fetch({
      url: base + path,
      headers: {
        "User-Agent": USER_AGENT,
        "Accept-Language": "zh-TW,zh;q=0.9",
        Referer: base + "/"
      },
      timeoutMs: 20000,
      limit: 6 * 1024 * 1024,
      acceptStatus: [404]
    });
  } catch (error) {
    var status = error && error.status ? Number(error.status) : 0;
    if (!status) {
      var matched = /HTTP (\d{3})/.exec(str((error && error.message) || error));
      status = matched ? Number(matched[1]) : 0;
    }
    if (status === 404) return { kind: "missing" };
    if (status === 429 || status === 503) return { kind: "ratelimit" };
    return { kind: "network", message: str((error && error.message) || error) };
  }
  if (res && Number(res.status) === 404) return { kind: "missing" };
  if (res && (Number(res.status) === 429 || Number(res.status) === 503)) {
    return { kind: "ratelimit" };
  }
  var body = str(res && res.body);
  if (body.indexOf("openAuthModal") >= 0 || /<title>\s*登入/.test(body)) {
    return { kind: "loginwall" };
  }
  return {
    kind: "ok",
    body: body
      .replace(/<a\b[^>]*href="magnet:[^"]*"[^>]*>[\s\S]*?<\/a>/gi, "")
      .replace(/magnet:\?[^\s"'<>]+/gi, "")
  };
}

function fetchDB(path) {
  var key = "db:" + path;
  var cached = pageCache[key];
  var now = Date.now();
  if (cached && now - cached.at < CACHE_FRESH_MS) return cached.body;
  var delays = [800, 2500];
  var lastError = null;
  for (var attempt = 0; attempt <= delays.length; attempt++) {
    for (var b = 0; b < DB_BASES.length; b++) {
      var result = fetchDBOnce(DB_BASES[b], path);
      if (result.kind === "ok") {
        pageCache[key] = { at: Date.now(), body: result.body };
        return result.body;
      }
      if (result.kind === "missing") return null;
      if (result.kind === "loginwall") {
        var wall = new Error("JavDB loginwall");
        wall.loginwall = true;
        throw wall;
      }
      lastError = result;
      // 網絡錯誤先試鏡像；限流唔好即刻打鏡像，退避先。
      if (result.kind === "ratelimit") break;
    }
    if (attempt < delays.length && host.sleep) host.sleep(delays[attempt]);
  }
  if (cached && now - cached.at < CACHE_STALE_MS) return cached.body;
  if (lastError && lastError.kind === "ratelimit") {
    throw new Error("JavDB 站方限流（HTTP 503），请求太频繁，请稍后再试");
  }
  throw new Error(
    "JavDB 网络请求失败：" + (lastError ? lastError.message || "" : "")
  );
}

function parseDBList(html) {
  var items = [];
  var re = /<a\b([^>]*href="\/v\/([A-Za-z0-9]+)"[^>]*)>([\s\S]*?)<\/a>/g;
  var match;
  var seen = {};
  while ((match = re.exec(html)) !== null) {
    var body = match[3];
    if (body.indexOf("video-title") < 0 || seen[match[2]]) continue;
    seen[match[2]] = true;
    var codeMatch = /class="video-title"><strong>([^<]+)<\/strong>([\s\S]*?)<\/div>/.exec(body);
    var code = codeMatch ? textOf(codeMatch[1]) : "";
    var title = codeMatch ? textOf(codeMatch[2]) : textOf(attrOf(match[1], "title"));
    var img = /<img\b[^>]*src="([^"]+)"/i.exec(body);
    var date = /class="meta">\s*([0-9-]+)/.exec(body);
    if (!code) continue;
    items.push({
      id: host.dramaId(code),
      source: host.source,
      sourceId: code,
      title: title || code,
      name: title || code,
      cover: img ? img[1] : "",
      onlineDate: date ? date[1] : "",
      tags: [],
      remark: code,
      badge: code,
      description: "",
      desc: "",
      intro: "",
      folder: false
    });
  }
  return items;
}

function parseDBActresses(html) {
  var items = [];
  var seen = {};
  var re = /<a\b([^>]*href="\/actors\/([A-Za-z0-9]+)"[^>]*)>([\s\S]*?)<\/a>/g;
  var match;
  while ((match = re.exec(html)) !== null) {
    var id = match[2];
    if (seen[id] || match[3].indexOf("avatar") < 0) continue;
    seen[id] = true;
    var name = textOf(attrOf(match[1], "title")) ||
      textOf((/<strong>([\s\S]*?)<\/strong>/.exec(match[3]) || [])[1]);
    var img = /<img\b[^>]*src="([^"]+)"/i.exec(match[3]);
    var sourceId = "actress:db-" + id;
    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: name || id,
      name: name || id,
      cover: img ? img[1] : "",
      onlineDate: "",
      remark: "",
      description: "",
      desc: "",
      intro: "",
      folder: false
    });
  }
  return items;
}

function dbHasNext(html, page) {
  return html.indexOf("page=" + (page + 1)) >= 0;
}

// category -> JavDB path；null = JavDB 唔支援（無碼/類別要登入），
// 直接行 JavBus。
function dbCatalogPath(page, category) {
  var cat = str(category).trim() || "censored";
  var q = page > 1 ? "?page=" + page : "";
  if (cat === "censored") return { path: "/censored" + q, actresses: false };
  if (cat === "actresses") return { path: "/actors" + q, actresses: true };
  if (cat.indexOf("searchstar:") === 0) {
    var name = cat.slice("searchstar:".length).trim();
    if (!name || page > 1) return { empty: true };
    return {
      path: "/search?q=" + encodeURIComponent(name) + "&f=actor",
      actresses: true,
      single: true
    };
  }
  var actor = /^actor:db-([A-Za-z0-9]+)$/.exec(cat) ||
    /^star:db-([A-Za-z0-9]+)$/.exec(cat);
  if (actor) return { path: "/actors/" + actor[1] + q, actresses: false };
  // 類別列表 JavDB 要登入，改用搜尋該類別名（公開）出列表。
  var genre = /^genre:db-[a-z0-9]+-[0-9]+_([A-Za-z0-9_-]+)$/.exec(cat);
  if (genre) {
    return {
      path: "/search?q=" + encodeURIComponent(b64urlDecode(genre[1])) +
        "&f=all" + (page > 1 ? "&page=" + page : ""),
      actresses: false
    };
  }
  var kinds = { studio: "makers", series: "series", director: "directors" };
  var match = /^([a-z]+):([A-Za-z0-9_-]+)$/.exec(cat);
  if (match && kinds[match[1]] && match[2].indexOf("db-") === 0) {
    return {
      path: "/" + kinds[match[1]] + "/" + match[2].slice(3) + q,
      actresses: false
    };
  }
  return null;
}

function parseDBDetail(html) {
  var titleMatch = /<title>\s*([A-Z0-9-]+)\s+([\s\S]*?)\s*\|\s*JavDB/.exec(html);
  var cover = /property="og:image" content="([^"]+)"/.exec(html) ||
    /<img[^>]+src="(https:\/\/c0\.jdbstatic\.com\/covers\/[^"]+)"/.exec(html);
  var fields = {};
  var genres = [];
  var cast = [];
  var blockRe = /<div class="panel-block[^"]*">\s*<strong>([^<:]+):<\/strong>([\s\S]*?)<\/div>/g;
  var block;
  var labels = {
    "番號": "code", "日期": "releaseDate", "時長": "duration",
    "導演": "director", "片商": "studio", "系列": "series", "評分": "score"
  };
  while ((block = blockRe.exec(html)) !== null) {
    var label = textOf(block[1]);
    var inner = block[2];
    if (label === "類別") {
      var genreRe = /<a\b[^>]*href="\/tags\?([a-z0-9]+)=([0-9]+)"[^>]*>([^<]+)<\/a>/g;
      var genre;
      while ((genre = genreRe.exec(inner)) !== null) {
        genres.push({
          kind: "genre",
          id: "db-" + genre[1] + "-" + genre[2] + "_" + b64url(textOf(genre[3])),
          name: textOf(genre[3])
        });
      }
      continue;
    }
    if (label === "演員") {
      var castRe = /<a\b[^>]*href="\/actors\/([A-Za-z0-9]+)"[^>]*>([^<]+)<\/a>/g;
      var member;
      while ((member = castRe.exec(inner)) !== null) {
        cast.push({ name: textOf(member[2]), avatar: "", actor: "db-" + member[1] });
      }
      continue;
    }
    var key = labels[label];
    if (!key || fields[key]) continue;
    var link = /<a\b([^>]*)>([\s\S]*?)<\/a>/.exec(inner);
    var value = textOf(inner).replace(/\s+/g, " ").trim();
    if (key === "code") value = value.replace(/\s+/g, "");
    var kind = key;
    var id = "";
    if (link) {
      var href = attrOf(link[1], "href");
      var ref = /^\/(makers|series|directors)\/([A-Za-z0-9]+)/.exec(href);
      if (ref) {
        kind = { makers: "studio", series: "series", directors: "director" }[ref[1]];
        id = "db-" + ref[2];
      }
    }
    fields[key] = {
      label: label,
      value: value,
      kind: kind,
      id: id,
      name: link ? textOf(link[2]) : value
    };
  }
  return {
    title: titleMatch ? textOf(titleMatch[2]) : "",
    cover: cover ? cover[1] : "",
    fields: fields,
    genres: genres,
    cast: cast
  };
}

function b64url(text) {
  var bytes = unescape(encodeURIComponent(text));
  var chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
  var out = "";
  for (var i = 0; i < bytes.length; i += 3) {
    var a = bytes.charCodeAt(i);
    var b = i + 1 < bytes.length ? bytes.charCodeAt(i + 1) : 0;
    var c = i + 2 < bytes.length ? bytes.charCodeAt(i + 2) : 0;
    out += chars[a >> 2] + chars[((a & 3) << 4) | (b >> 4)];
    if (i + 1 < bytes.length) out += chars[((b & 15) << 2) | (c >> 6)];
    if (i + 2 < bytes.length) out += chars[c & 63];
  }
  return out;
}

function b64urlDecode(value) {
  var chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
  var bytes = "";
  var buffer = 0;
  var bits = 0;
  for (var i = 0; i < value.length; i++) {
    buffer = (buffer << 6) | chars.indexOf(value[i]);
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      bytes += String.fromCharCode((buffer >> bits) & 255);
    }
  }
  try {
    return decodeURIComponent(escape(bytes));
  } catch (error) {
    return bytes;
  }
}
