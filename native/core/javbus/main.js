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

function fetchPage(path, marker) {
  var first = fetchAttempt(path, "zh-TW,zh;q=0.9");
  if (first.kind === "missing") {
    return null;
  }
  if (first.kind === "ok" && (!marker || first.body.indexOf(marker) >= 0)) {
    return first.body;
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
  var html = fetchPage("/" + encodeURIComponent(sid), "bigImage");
  if (html === null) {
    throw new Error("JavBus 找不到这部作品");
  }
  requireContent(html, "bigImage");
  var parsed = parseDetail(html, sid);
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
    ["director", "導演"]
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
