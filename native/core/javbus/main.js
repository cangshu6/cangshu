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
      timeoutMs: 15000,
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
// 列表 img 係細縮圖（147×200），直圖卡放大必糊；同一張圖嘅大版
// 係 /pics/cover/<id>_b.jpg（800×536 橫圖），列表直圖經
// coverAlign right 裁右側主體。實測 2026-12-14：有碼列表縮圖係
// /pics/thumb/<id>.jpg，無碼列表係 /imgs/thumbs/<id>.jpg、無碼
// 詳情 bigImage 係 /imgs/cover/<id>_b.jpg。兩個命名空間都
// 要帶 Referer https://www.javbus.com/ 先 200，唔帶回 403
// （封面 Referer 由核心按 host 帶，見 app_covers.go
// nativeCoverReferer）。正規化保留各自命名空間：有碼
// /pics/thumb -> /pics/cover/<id>_b.jpg，無碼 /imgs/thumbs
// -> /imgs/cover/<id>_b.jpg；唔符合嘅 URL 原樣保留。
function largeCover(url) {
  var value = str(url).trim();
  // 無碼 /imgs/thumbs|cover/<id> 嘅 id 空間同有碼 /pics/ 唔同：
  // 實測 2026-12-14 無碼 121026_001 縮圖 id 22xy，正規化做
  // /pics/cover/22xy_b.jpg 出嘅係另一部有碼作品（VNDS-974），
  // 所以絕對唔可以跨命名空間。但 /imgs/ 本身唔係死路：
  // 2026-12-15 實測帶 Referer https://www.javbus.com/（封面
  // 載入按 host 帶，見 app_covers.go）/imgs/thumbs/22xy.jpg
  // 回 200（180x240）、/imgs/cover/22xy_b.jpg 回 200
  // （960x540），而且同詳情頁 bigImage 逐部對得上（抽樣
  // 121026_001 等 8 部日期型番號，列表縮圖 id 同詳情
  // bigImage id 全部一致）。之前判 404 係冇帶 Referer
  // （實際回 403）。所以無碼縮圖正規化做同命名空間大圖，
  // 唔再回空 placeholder。
  var uncThumb = /\/imgs\/thumbs\/([^/?#]+)\.jpg(?=$|[?#])/i.exec(value);
  if (uncThumb) {
    return BASE + "/imgs/cover/" + uncThumb[1] + "_b.jpg";
  }
  if (/\/imgs\/cover\/[^/?#]+_b\.jpg(?=$|[?#])/i.test(value)) {
    return absUrl(value);
  }
  if (/\/imgs\/(?:sample|bigsample)\//i.test(value)) {
    return "";
  }
  var match = /\/pics\/thumb\/([^/?#]+)\.jpg(?=$|[?#])/i.exec(value);
  if (!match) {
    return value;
  }
  var query = /\?[^#]*/.exec(value);
  return BASE + "/pics/cover/" + match[1] + "_b.jpg" + (query ? query[0] : "");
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
    if (!ref || (ref.kind !== "star" && ref.kind !== "uncensored-star") ||
        seen[ref.kind + ":" + ref.id]) {
      continue;
    }
    seen[ref.kind + ":" + ref.id] = true;
    var starId = ref.kind === "uncensored-star" ? "u-" + ref.id : ref.id;
    var body = match[2];
    var img = /<img\b[^>]*>/i.exec(body);
    var name = img ? attrOf(img[0], "title") : "";
    if (!name) {
      // searchstar 個名夾住 button，剝走 button 先取文字。
      name = textOf(body.replace(/<button[\s\S]*?<\/button>/g, ""));
    }
    var sourceId = "actress:" + starId;
    var item = {
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: name || starId,
      name: name || starId,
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

// 內部編號唔係名：JavDB 導演欄實測有啲作品直接寫
// y.10432（SDHS-061，純文字冇連結，站方資料本身係編號），
// 片商／系列／發行商／類別／演員同類漏出都要擋：值等於
// ref id、或形態係 <字母>.<數字> 編號，就當攞唔到名，
// 詳情唔顯示嗰行、唔出 tag chip，唔好出編號俾用戶睇。
function isInternalIdName(value, id) {
  var text = str(value).trim();
  if (!text) return true;
  if (id && (text === id || text === str(id).replace(/^db-/, ""))) return true;
  return /^[A-Za-z]{1,3}\.\d+$/.test(text);
}

function parseDetail(html, slug) {
  var h3 = /<h3>([\s\S]*?)<\/h3>/.exec(html);
  var title = h3 ? textOf(h3[1]) : "";
  var big = /<a\b([^>]*\bclass="bigImage"[^>]*)>/.exec(html);
  var cover = big ? largeCover(absUrl(attrOf(big[1], "href"))) : "";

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

  // 劇照：有碼 /pics/sample/<id>_<n>.jpg；無碼 id 空間唔同，
  // 係 /imgs/sample/<id>_<n>.jpg（120x80）同大圖
  // /imgs/bigsample/<id>_b_<n>.jpg（1200x800，實測
  // 2026-12-15 帶 Referer 200；/pics/sample 同 id 回 404，
  // 之前統一正規化去 /pics/ 令無碼劇照全滅）。兩個命名
  // 空間分開正規化，唔好跨。
  var images = [];
  var imgSeen = {};
  var sampleRe =
    /\/(pics|imgs)\/(sample|bigsample)\/([A-Za-z0-9_-]+?)(?:_b)?_(\d+)\.(?:jpg|jpeg|png|webp)/g;
  var sample;
  while ((sample = sampleRe.exec(html)) !== null) {
    var sampleUrl = sample[1] === "imgs"
      ? BASE + "/imgs/bigsample/" + sample[3] + "_b_" + sample[4] + ".jpg"
      : BASE + "/pics/sample/" + sample[3] + "_" + sample[4] + ".jpg";
    if (imgSeen[sampleUrl]) continue;
    imgSeen[sampleUrl] = true;
    images.push({ n: Number(sample[4]), url: sampleUrl });
  }
  images.sort(function (a, b) { return a.n - b.n; });
  return {
    title: title, cover: cover, fields: fields, genres: genres,
    cast: cast, slug: slug,
    images: images.map(function (row) { return row.url; })
  };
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
  if (avIsAvbaseMode()) {
    // avbase 模式：只出番號＋女優（無碼／FC2／排行榜唔做）。
    return [
      { id: "censored", name: "番號" },
      { id: "actresses", name: "女優" }
    ];
  }
  var rows = [
    { id: "censored", name: "有碼" },
    { id: "uncensored", name: "無碼" }
  ];
  // FC2 列表要登入：未登入唔出分類，唔好俾用戶撳入死路。
  if (dbLoggedIn()) rows.push({ id: "fc2", name: "FC2" });
  rows.push(
    { id: "actresses", name: "女優" },
    { id: "actresses-uncensored", name: "無碼女優" },
    { id: "rank:daily", name: "排行榜" }
  );
  return rows;
}

var LIST_KINDS = { genre: 1, studio: 1, label: 1, series: 1, director: 1, star: 1 };

function validCategory(category) {
  var cat = str(category).trim();
  if (!cat || cat === "actresses" || cat === "actresses-uncensored" ||
      cat === "makers-index" || cat === "series-index") {
    return true;
  }
  // 番號列表 filter：有碼加可選後綴 |sub（含字幕）|review
  // （含短評）|date（發布日期排序），可組合 sub+date；無碼
  // 基本分類。FC2／熱播要登入，已刪走唔再係合法分類。
  // 年份／時長係登入後 /tags 篩選（fix14）：category 後綴
  // |year=YYYY、|dur=<code>，可同 date 組合（+ 連接）。
  var flag = "(sub|review|date|year=\\d{4}|dur=(lt60|60-90|90-120|120-180|gt180))";
  if (new RegExp("^(censored|uncensored|fc2)(\\|" + flag +
        "(\\+" + flag + ")*)?$").test(cat) ||
      /^rank:(daily|weekly|monthly|fanza|playback|top|uncensored-(daily|weekly|monthly)|fc2-(daily|weekly|monthly))$/.test(cat)) {
    return true;
  }
  if (cat.indexOf("searchstar:") === 0) {
    return cat.length > "searchstar:".length;
  }
  var match = /^(uncensored-)?([a-z]+):([A-Za-z0-9_-]+)(\|date)?$/.exec(cat);
  if (match && LIST_KINDS[match[2]]) {
    return true;
  }
  return /^actor:[A-Za-z0-9_-]+$/.test(cat);
}

// category -> {path, actresses:boolean, paged:boolean}，唔認得回 null。
function catalogPath(page, category) {
  var cat = (str(category).trim() || "censored").split("|")[0];
  if (cat === "all") {
    cat = "censored";
  }
  if (cat === "censored") {
    return { path: page > 1 ? "/page/" + page : "/", actresses: false };
  }
  if (cat === "uncensored") {
    return { path: page > 1 ? "/uncensored/page/" + page : "/uncensored", actresses: false };
  }
  if (cat === "actresses") {
    return { path: page > 1 ? "/actresses/" + page : "/actresses", actresses: true };
  }
  if (cat === "actresses-uncensored") {
    return {
      path: page > 1 ? "/uncensored/actresses/" + page : "/uncensored/actresses",
      actresses: true
    };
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
  var uStar = /^star:u-([A-Za-z0-9_-]+)$/.exec(cat);
  if (uStar) {
    var uBase = "/uncensored/star/" + uStar[1];
    return { path: page > 1 ? uBase + "/" + page : uBase, actresses: false };
  }
  var match = /^(uncensored-)?([a-z]+):([A-Za-z0-9_-]+)$/.exec(cat);
  if (match && LIST_KINDS[match[2]]) {
    var base = (match[1] ? "/uncensored/" : "/") + match[2] + "/" + match[3];
    return { path: page > 1 ? base + "/" + page : base, actresses: false };
  }
  return null;
}

function catalogPageDirect(page, category) {
  var current = page > 0 ? Math.floor(page) : 1;
  var dbTarget = dbCatalogPath(current, category);
  if (dbTarget) {
    if (dbTarget.empty) return { items: [], hasMore: false };
    try {
      var dbHtml = fetchDB(dbTarget.path, dbTarget.tryOnce);
      if (dbHtml === null) return { items: [], hasMore: false };
      var dbItems = dbTarget.index
        ? parseDBIndex(dbHtml, dbTarget.index)
        : dbTarget.actresses
          ? parseDBActresses(dbHtml)
          : parseDBList(dbHtml);
      if (dbItems.length > 0 || current > 1) {
        return {
          items: dbItems,
          hasMore: !dbTarget.single && dbItems.length > 0 &&
            (dbHasNext(dbHtml, current) ||
              (!dbTarget.rankSingle && dbFullPage(dbItems)))
        };
      }
      // JavDB 回空（可能改版/擋），跌返 JavBus。
    } catch (error) {
      // db- 女優/片商等 JavBus 無對應 id，唔可以跌返錯頁。
      if (/:(db-)/.test(str(category))) throw error;
      // FC2／熱播／TOP250／無碼榜／FC2榜／年份時長冇 JavBus
      // 後備：撞登入牆要講明登入過期／未登入，唔好跌去未知
      // 分類錯誤或者誤報冇內容。
      if (error && error.loginwall && dbLoginRequiredCategory(category)) {
        throw dbLoginError();
      }
      if (dbLoginRequiredCategory(category) &&
          !/^(censored|uncensored)(\||$)/.test(str(category))) {
        throw error;
      }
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
  return {
    items: items,
    hasMore: !target.single && items.length > 0 &&
      (hasNext(html) || dbFullPage(items))
  };
}

function searchDirect(page, query) {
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
          hasMore: dbItems.length > 0 &&
            (dbHasNext(dbHtml, current) || dbFullPage(dbItems))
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
  return {
    items: items,
    hasMore: items.length > 0 && (hasNext(html) || dbFullPage(items))
  };
}

function detailDirect(sourceId) {
  // fix20：逐域名嘗試分類由呢度重新記，詳情診斷帶出
  // （邊個域名回登入版／匿名版／登入牆／限流／網絡錯誤）。
  dbAttemptLog = [];
  var sid = str(sourceId).trim();
  if (!sid) {
    throw new Error("JavBus 条目 ID 为空");
  }
  if (sid.indexOf("actress:db-") === 0) {
    var dbActorId = sid.slice("actress:db-".length);
    var actorHtml;
    try {
      actorHtml = fetchDB("/actors/" + dbActorId);
    } catch (actorError) {
      if (actorError && actorError.loginwall) throw dbLoginError();
      throw actorError;
    }
    if (actorHtml === null) {
      throw new Error("JavDB 找不到这位女优");
    }
    var actorName = /<title>\s*([^|<]+?)\s*\|/.exec(actorHtml);
    // 詳情 header 顯示全部別名：actor-section-name 本身已係
    // 逗號分隔別名，其後 section-meta 第一段可能係另一別名、
    // 最後一段先係「N 部影片」（實測三上悠亜）。逐段收集，
    // 作品數段唔入別名。
    var sectionName = /class="actor-section-name">([^<]+)</.exec(actorHtml);
    var aliasParts = [];
    var pushAlias = function (value) {
      var text = textOf(value || "");
      text.split(/[,，、]/).forEach(function (part) {
        var name = part.trim();
        if (name && aliasParts.indexOf(name) < 0) aliasParts.push(name);
      });
    };
    if (sectionName) pushAlias(sectionName[1]);
    var metaRe = /class="section-meta">([^<]+)</g;
    var metaMatch;
    var totalMatch = null;
    while ((metaMatch = metaRe.exec(actorHtml)) !== null) {
      var metaText = textOf(metaMatch[1]);
      var worksMatch = /^([0-9][0-9,]*)\s*部影片$/.exec(metaText);
      if (worksMatch) {
        totalMatch = worksMatch;
      } else if (metaText) {
        pushAlias(metaText);
      }
    }
    var fullActorName = aliasParts.length
      ? aliasParts.join(", ")
      : actorName
        ? textOf(actorName[1])
        : dbActorId;
    // 詳情頭像唔係 <img src>，係 span.avatar 嘅 style
    // background-image（實測）；舊 regex 永遠攞唔到，女優頁
    // 冇頭像就係咁嚟。攞唔到再按 URL 規律 construct 兜底。
    var actorAvatar =
      new RegExp(
        'background-image:\\s*url\\(?(https://c0\\.jdbstatic\\.com/avatars/[^")]+/' +
          dbActorId +
          '\\.jpg)'
      ).exec(actorHtml) ||
      new RegExp(
        'src="(https://c0\.jdbstatic\.com/avatars/[^"]*/' + dbActorId + '\.jpg)"'
      ).exec(actorHtml);
    var actorAvatarUrl = actorAvatar
      ? actorAvatar[1]
      : "https://c0.jdbstatic.com/avatars/" +
        dbActorId.slice(0, 2).toLowerCase() +
        "/" +
        dbActorId +
        ".jpg";
    var works = parseDBList(actorHtml).length;
    var bio = totalMatch
      ? "作品: " + totalMatch[1] + " 部"
      : works > 0
        ? "作品: 已载入 " + works + " 部"
        : "";
    return {
      drama: {
        id: host.dramaId(sid),
        source: host.source,
        sourceId: sid,
        title: fullActorName,
        name: fullActorName,
        cover: actorAvatarUrl,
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
    // 無碼女優 id 帶 u- 前綴，行 /uncensored/star/<id>。
    var starPath = starId.indexOf("u-") === 0
      ? "/uncensored/star/" + starId.slice(2)
      : "/star/" + starId;
    var starHtml = fetchPage(starPath, 'class="pb10"');
    if (starHtml === null) {
      throw new Error("JavBus 找不到这位女优");
    }
    requireContent(starHtml, 'class="pb10"');
    var star = parseStar(starHtml, starId.replace(/^u-/, ""));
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

  // sourceId 形態：番號 或 番號|v:<JavDB video id>（列表帶入）。
  var sidParts = sid.split("|v:");
  var code0 = sidParts[0].trim();
  var knownVideoId = sidParts.length > 1 ? sidParts[1].trim() : "";
  if (!code0 || /[\/\s]/.test(code0)) {
    throw new Error("JavBus 条目 ID 无效");
  }
  sid = code0;
  var normCode = function (value) {
    return str(value).toUpperCase().replace(/[-_\s.]/g, "");
  };
  // fix13：日期型番號底線同 hyphen 係唔同製作商嘅唔同作品
  // （121026_001 一本道 vs 121026-001 Caribbeancom，實測
  // JavDB 搜尋兩邊都有），正規化抹走分隔符會配錯部。日期型
  // 必須逐字相等；有碼番號照舊正規化配對。
  var codeMatches = function (a, b) {
    var dateRe = /^\d{6}[_-]\d{2,3}$/;
    if (dateRe.test(str(a).trim()) || dateRe.test(str(b).trim())) {
      return str(a).trim().toUpperCase() === str(b).trim().toUpperCase();
    }
    return normCode(a) === normCode(b);
  };
  var parsed = null;
  var parsedFromDB = false;
  var resolvedVideoId = "";
  // fix18 診斷快照：詳情來源域名／頁面狀態／快取／
  // 預告片格形態，喺攞到詳情嗰刻記低，之後官網／後備
  // 請求唔會覆蓋。只記分類，唔記 cookie／帳號資料。
  var diag = {
    source: "", page: "unknown", cache: false,
    tile: "none", box: false
  };
  // JavDB 失敗原因（loginwall/ratelimit/network）：最後兩邊都
  // 攞唔到時分明報「站方限制請稍後」定「真係找不到」，唔好
  // 將登入牆誤報做作品不存在（用戶以為部片冇咗）。
  var dbFailure = "";
  var noteDbFailure = function (error) {
    if (error && error.geoblock) dbFailure = "geoblock";
    else if (error && error.loginwall) dbFailure = "loginwall";
    else if (/限流/.test(str(error && error.message))) dbFailure = "ratelimit";
    else if (!dbFailure) dbFailure = "network";
  };
  var tryDbDetail = function (videoId) {
    if (!videoId) return false;
    try {
      var dbDetailHtml = fetchDB("/v/" + videoId);
      if (dbDetailHtml === null) return false;
      var candidate = parseDBDetail(dbDetailHtml);
      var meta = dbLastFetchMeta;
      candidate.trailer = resolveDbTrailer(candidate, videoId);
      if (!candidate.trailer) candidate.trailerSource = "none";
      diag = {
        source: str(meta.base).replace(/^https?:\/\//, "") || "javdb.com",
        page: candidate.authState || meta.authState || "unknown",
        cache: !!meta.cached,
        tile: candidate.previewTile || "none",
        box: !!candidate.previewBox
      };
      // 欄位解析唔到番號都照收（標題/封面喺度就係詳情），
      // 唔好跌去 JavBus 404 先報找不到。
      if (candidate.fields.code || candidate.title || candidate.cover) {
        parsed = candidate;
        parsedFromDB = true;
        resolvedVideoId = videoId;
        rememberCodeVid(sid, videoId);
        return true;
      }
    } catch (error) {
      noteDbFailure(error);
    }
    return false;
  };
  var searchVideoId = function () {
    // 搜尋反查只行 f=all 一次：f=code 實測回登入頁/無可解析
    // 結果，行多一次只會加深登入牆。第一次搜尋成功但冇精確
    // 配對（番號形態差異）先試去 dash 形態。
    var queries = [sid];
    var noDash = sid.replace(/[-_]/g, "");
    if (noDash !== sid) queries.push(noDash);
    for (var qi = 0; qi < queries.length; qi++) {
      // 精確番號未必排搜尋第一頁（同前綴作品多時俾其他
      // 番號擠走，MVG-184 實測第一頁冇精確配對）：有下一
      // 頁就多睇一頁，上限兩頁唔好連打觸發登入牆。
      for (var page = 1; page <= 2; page++) {
        var searchHtml;
        try {
          searchHtml = fetchDB(
            "/search?q=" + encodeURIComponent(queries[qi]) + "&f=all" +
              (page > 1 ? "&page=" + page : "")
          );
        } catch (searchError) {
          noteDbFailure(searchError);
          return null;
        }
        if (searchHtml === null) break;
        var hits = parseDBList(searchHtml);
        for (var hi = 0; hi < hits.length; hi++) {
          if (!codeMatches(hits[hi].remark, sid)) continue;
          var vid = str(hits[hi].sourceId).split("|v:")[1];
          if (vid && /^[A-Za-z0-9_-]+$/.test(vid)) return vid;
        }
        if (!dbHasNext(searchHtml, page)) break;
      }
    }
    return null;
  };
  // 直達優先序：列表帶入 vid > 記憶快取 vid > 搜尋反查。
  // 已知 vid 失效（詳情攞唔到）再反查一次攞新 id，唔好
  // 一失敗就跌去 JavBus（新番號嗰邊未必有）。
  var directVideoId = /^[A-Za-z0-9_-]+$/.test(knownVideoId)
    ? knownVideoId
    : codeVidCache[normCode(sid)] || null;
  if (!tryDbDetail(directVideoId)) {
    var searchedVideoId = searchVideoId();
    if (searchedVideoId && searchedVideoId !== directVideoId) {
      tryDbDetail(searchedVideoId);
    }
  }
  if (!parsed) {
    // JavBus 後備：番號原樣/大寫/小寫逐個試，仲唔得就搜尋番號
    // 攞列表第一個正規化配對嘅 slug 再入詳情。
    var variants = [sid, sid.toUpperCase(), sid.toLowerCase()];
    var tried = {};
    for (var vi = 0; vi < variants.length && !parsed; vi++) {
      var variant = variants[vi];
      if (tried[variant]) continue;
      tried[variant] = true;
      try {
        var pageHtml = fetchPage("/" + encodeURIComponent(variant), "bigImage");
        if (pageHtml !== null && pageHtml.indexOf("bigImage") >= 0) {
          parsed = parseDetail(pageHtml, sid);
          diag = { source: "www.javbus.com", page: "fallback",
            cache: false, tile: "none", box: false };
        }
      } catch (error) {
        // 試下一個形態。
      }
    }
    if (!parsed) {
      try {
        var searchPage = fetchPage(
          "/search/" + encodeURIComponent(sid),
          'id="waterfall"'
        );
        if (searchPage !== null) {
          var found = parseMovieList(searchPage).filter(function (entry) {
            return codeMatches(entry.remark, sid) ||
              codeMatches(entry.sourceId, sid);
          })[0];
          if (found) {
            var foundHtml = fetchPage(
              "/" + encodeURIComponent(found.sourceId),
              "bigImage"
            );
            if (foundHtml !== null && foundHtml.indexOf("bigImage") >= 0) {
              parsed = parseDetail(foundHtml, sid);
              diag = { source: "www.javbus.com", page: "fallback",
                cache: false, tile: "none", box: false };
            }
          }
        }
      } catch (error) {
        // 落去統一報錯。
      }
    }
  }
  // JavBus 後備攞到嘅可能係空殼（實測 SIRO-5687：發行日期
  // 0000-00-00、長度 0 分鐘、其餘欄位冇，JavDB 網頁有齊）：
  // 欄位太少／假日期嗰陣再試一次 JavDB（搜尋＋詳情），
  // 成功就用 JavDB，唔好將空殼當詳情交出去。
  var fieldCount = parsed
    ? Object.keys(parsed.fields).filter(function (key) {
        var value = parsed.fields[key].value;
        return value && value !== "0000-00-00" &&
          !/^0\s*分/.test(value);
      }).length
    : 0;
  var hasPlaceholder = parsed && Object.keys(parsed.fields).some(
    function (key) {
      var value = parsed.fields[key].value;
      return value === "0000-00-00" || /^0\s*分/.test(value || "");
    }
  );
  if (parsed && (hasPlaceholder || fieldCount === 0)) {
    try {
      var retryHtml = fetchDB(
        "/search?q=" + encodeURIComponent(sid) + "&f=all"
      );
      if (retryHtml !== null) {
        var retryRe = /<a\b[^>]*href="\/v\/([A-Za-z0-9]+)"[^>]*>([\s\S]*?)<\/a>/g;
        var retryItem;
        while ((retryItem = retryRe.exec(retryHtml)) !== null) {
          var retryCode = /class="video-title"><strong>([^<]+)<\/strong>/.exec(retryItem[2]);
          if (retryCode && codeMatches(textOf(retryCode[1]), sid)) {
            var retryDetail = fetchDB("/v/" + retryItem[1]);
            if (retryDetail !== null) {
              var retryParsed = parseDBDetail(retryDetail);
              if (Object.keys(retryParsed.fields).length > fieldCount) {
                parsed = retryParsed;
                parsedFromDB = true;
                diag = {
                  source: str(dbLastFetchMeta.base)
                    .replace(/^https?:\/\//, "") || "javdb.com",
                  page: retryParsed.authState || "unknown",
                  cache: !!dbLastFetchMeta.cached,
                  tile: retryParsed.previewTile || "none",
                  box: !!retryParsed.previewBox
                };
              }
            }
            break;
          }
        }
      }
    } catch (error) {
      // 重試失敗照出後備結果（空值下面會剔走）。
    }
  }
  if (!parsed) {
    if (dbFailure === "loginwall" && dbAuthExpired()) {
      throw dbLoginError();
    }
    if (dbFailure === "loginwall" || dbFailure === "ratelimit") {
      throw new Error(
        "JavDB 暂时限制读取这部作品（网站登录限制或请求太频繁），请稍后再试"
      );
    }
    if (dbFailure === "network") {
      throw new Error("JavDB 网络请求失败，暂时无法读取这部作品，请稍后再试");
    }
    throw new Error("找不到这部作品，请稍后再试");
  }
  // fix11 官網優先：封面（無碼）/劇照/預告片行官網直鏈，
  // 官網冇先跌返下面跨源後備。
  applyOfficialMedia(sid, parsed);
  // 劇照跨源後備：用戶實測 10 套有 8 套冇劇照——主源詳情
  // 攞到但劇照空（版式變／該源冇劇照）時，試另一源同一部
  // 嘅劇照補返，唔好成版冇劇照。只補 images/trailer，
  // 欄位唔換；失敗靜默，唔阻詳情顯示。
  // fix13：無碼劇照官網冇（一本道等）嗰陣 parsed.images
  // 係 JavDB samples 水印圖，唔好等到空先補——JavBus
  // bigsample 實測帶 Referer 200，優先過 JavDB samples。
  var imagesAreDbSamples = parsed.images && parsed.images.length > 0 &&
    /jdbstatic\.com\/samples\//.test(parsed.images[0]);
  if (!parsed.images || parsed.images.length === 0 ||
      (/^\d{6}[_-]\d{2,3}$/.test(str(sid).trim()) && imagesAreDbSamples)) {
    try {
      var altImages = [];
      var altTrailer = "";
      // 主源係 JavDB 就試 JavBus 劇照；主源係 JavBus 就試
      // JavDB 劇照。唔好兩邊都試（多餘搜尋拖慢／撞限流）。
      if (parsedFromDB) try {
        var altHtml = fetchPage("/" + encodeURIComponent(sid), "bigImage");
        if (altHtml !== null && altHtml.indexOf("bigImage") >= 0) {
          altImages = parseDetail(altHtml, sid).images || [];
        }
      } catch (altError) {}
      if (!parsedFromDB && altImages.length === 0) {
        try {
          var altSearch = fetchDB("/search?q=" + encodeURIComponent(sid) + "&f=all");
          if (altSearch !== null) {
            var altHits = parseDBList(altSearch);
            for (var ai = 0; ai < altHits.length; ai++) {
              if (!codeMatches(altHits[ai].remark, sid)) continue;
              var altVid = str(altHits[ai].sourceId).split("|v:")[1];
              if (!altVid) break;
              var altDetail = fetchDB("/v/" + altVid);
              if (altDetail !== null) {
                var altParsed = parseDBDetail(altDetail);
                altImages = altParsed.images || [];
                altTrailer = resolveDbTrailer(altParsed, altVid);
              }
              break;
            }
          }
        } catch (altError2) {}
      }
      if (altImages.length > 0) parsed.images = altImages;
      if (!parsed.trailer && altTrailer) {
        parsed.trailer = altTrailer;
        parsed.trailerSource = "page";
      }
    } catch (altOuter) {}
  }
  // fix15 劇照最後守衛（官網／JavBus 後備層都適用）：去重、
  // 剔走同詳情封面逐字相同嗰張，唔好第一張劇照重複封面。
  // 冇預告片作品嘅第一張真劇照唔受影響（只剔封面本身）。
  if (parsed.images && parsed.images.length > 0) {
    var seenImage = {};
    parsed.images = parsed.images.filter(function (url) {
      if (!url || url === parsed.cover || seenImage[url]) return false;
      seenImage[url] = true;
      return true;
    });
  }
  var fields = parsed.fields;
  var code = fields.code ? fields.code.value : "";

  // tags 係編碼 refs：'genre|<id>|<名>'，無連結純文字 id 空
  // 'studio||<名>'；uncensored 頁 kind 帶 uncensored- 前綴。
  var tags = [];
  parsed.genres.forEach(function (genre) {
    if (!isInternalIdName(genre.name, genre.id)) {
      tags.push(genre.kind + "|" + genre.id + "|" + genre.name);
    }
  });
  ["studio", "label", "series", "director"].forEach(function (key) {
    var field = fields[key];
    if (field && field.name && !isInternalIdName(field.name, field.id)) {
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
    // 空殼假值唔顯示：0000-00-00 日期、0 分鐘長度。
    // 製作商／發行商／系列／導演值係內部編號（y.10432 類）
    // 唔顯示嗰行，攞唔到名好過出編號。
    var idField = ["studio", "label", "series", "director"]
      .indexOf(pair[0]) >= 0;
    if (field && field.value && field.value !== "0000-00-00" &&
        !/^0\s*分/.test(field.value) &&
        !(idField && isInternalIdName(field.value, field.id))) {
      lines.push(pair[1] + ": " + field.value);
    }
  });
  var description = lines.join("\n");
  var cast = (parsed.cast || []).filter(function (member) {
    return member && !isInternalIdName(member.name, member.actor);
  });

  // fix18 診斷字串：分類 token，前端解析成人話顯示俾
  // 用戶截圖（來源域名／頁面登入狀態／預告片直鏈來源／
  // 預告片格形態／保存 cookie 數目／係咪過期／快取／
  // JavDB 失敗原因／劇照數）。唔含 cookie 內容、帳號
  // 資料、直鏈 URL。
  var authNow = dbLoadAuth();
  var diagnostic = [
    "source=" + (diag.source || "unknown"),
    "page=" + diag.page,
    "trailer=" + (parsed.trailer
      ? (parsed.trailerSource || "page") : "none"),
    "tile=" + diag.tile,
    "box=" + (diag.box ? "1" : "0"),
    "cookies=" + (authNow ? dbCookieCount(authNow.cookie) : 0),
    "expired=" + (authNow && authNow.expired ? "1" : "0"),
    "ua=" + (authNow && authNow.ua ? "1" : "0"),
    "cache=" + (diag.cache ? "1" : "0"),
    "fail=" + (dbFailure || "none"),
    "probe=" + (authNow && authNow.probe ? authNow.probe : "none"),
    "attempts=" + (dbAttemptLog.length ? dbAttemptLog.join("/") : "none"),
    "stills=" + (parsed.images ? parsed.images.length : 0)
  ].join(";");
  return {
    drama: {
      id: host.dramaId(sid),
      source: host.source,
      diagnostic: diagnostic,
      // sourceId 帶返 JavDB video id 持久化（歷史/追劇再入
      // 詳情直達，唔使搜尋反查）；drama id 仍以番號計。
      sourceId: resolvedVideoId ? sid + "|v:" + resolvedVideoId : sid,
      title: parsed.title || code || sid,
      name: parsed.title || code || sid,
      cover: parsed.cover,
      trailerUrl: parsed.trailer || "",
      images: parsed.images || [],
      onlineDate: fields.releaseDate &&
          fields.releaseDate.value !== "0000-00-00"
        ? fields.releaseDate.value
        : "",
      tags: tags,
      remark: code,
      badge: code,
      description: description,
      desc: description,
      intro: description,
      cast: cast,
      totalEpisode: 0
    },
    cast: cast,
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
      id: d.id,
      source: host.source,
      sourceId: d.sourceId || sid,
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
      badge: d.badge,
      images: d.images || [],
      trailerUrl: d.trailerUrl || "",
      diagnostic: d.diagnostic || ""
    };
  } catch (error) {
    return null;
  }
}

module.exports = {
  account: account,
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
// 備用域名清單（主域失敗自動輪換）：javdb.com 主域、
// javdb581.com、javdb582.com 鏡像。實測 2026-12-15 三個
// 域名列表 /censored 同詳情 /v/r3YvRA 都 200、封面
// c0.jdbstatic.com 200；無碼 tag 頁三邊都係登入牆。
// fix20 搬機：中間層喺 Oracle 第二部機，實測 javdb.com
// HTTP 451 地區封鎖、鏡像 581/582 HTTP 200 唔擋，詳情／
// 列表／搜尋鏡像出到。中間層（host.isMiddleware）鏡像
// 優先、主域最後；App 直連維持主域優先（cookie 喺主域
// 登入擷取），鏡像作輪換後備。同一 cookie 帶去鏡像，
// 鏡像認唔認由站方決定，診斷 attempts 逐域名講明。
var DB_BASES = host.isMiddleware
  ? [
      "https://javdb581.com",
      "https://javdb582.com",
      "https://javdb.com"
    ]
  : [
      "https://javdb.com",
      "https://javdb581.com",
      "https://javdb582.com"
    ];


// ---------- JavDB 登入（fix14，跟其他模組同一套） ----------
// manifest auth type=browser/manual（見 javbus_source.go）：
// 用戶喺 WebView 登入 JavDB 後撳「保存」，App 經
// account("setCookies", {cookie, ua}) 交回呢度，存入本機
// module state（host.saveState，唔同步、唔入備份，同其他
// 模組登入狀態一樣只存本機）。之後所有 JavDB 請求（列表／
// 詳情／搜尋／女優／tag／排行榜／預告片 endpoint）都帶
// 保存嘅 cookie＋UA。登出經 account("clearCookies") 清走。
// cookie 係喺 javdb.com 登入擷取、綁該域名：登入後請求
// 固定先行 javdb.com（唔再三域名輪換分散），主域網絡／
// 限流失敗先試鏡像（同一 cookie 帶過去，鏡像認唔認由
// 站方決定，認唔到撞牆唔會當登入過期）；匿名照舊輪換。
var dbAuth = null;
var dbAuthLoaded = false;
var dbAuthProbeAt = 0;

function dbLoadAuth() {
  // fix15 根因：Go core 嘅 JS provider 有最多 4 個 VM instance
  // 輪住用，每個 instance 嘅全域變數互相獨立。fix14 將登入
  // 狀態 cache 喺 instance 記憶體（dbAuthLoaded），setCookies
  // 只更新到其中一個 instance；其餘 instance 登入前已經
  // load 過匿名狀態，之後永遠唔再讀 state，詳情請求唔帶
  // cookie、頁面快取又係匿名版，登入後詳情冇 previewVideo
  // endpoint，預告片掣就唔出（邊個 instance 派到邊次 call
  // 係隨機，所以症狀係「登入咗都冇」）。修法：每次都重讀
  // 本機 state（細檔案，成本低），偵測到登入／登出／過期
  // 轉換就清走本 instance 嘅頁面快取；session cookie 輪換
  // （savedAt 不變、只 cookie 變）靜默更新唔清快取。
  var next = null;
  try {
    var raw = host.loadState ? host.loadState("auth") : "";
    var data = raw ? JSON.parse(raw) : null;
    if (data && str(data.cookie).trim()) {
      next = {
        cookie: str(data.cookie).trim(),
        ua: str(data.ua).trim(),
        savedAt: Number(data.savedAt) || 0,
        expired: data.expired === true,
        probe: data.probe === "authed" || data.probe === "unknown"
          ? data.probe : ""
      };
    }
  } catch (error) {
    next = null;
  }
  var transition = (!!next !== !!dbAuth) ||
    (next && dbAuth &&
      (next.savedAt !== dbAuth.savedAt || next.expired !== dbAuth.expired));
  dbAuth = next;
  dbAuthLoaded = true;
  if (transition) {
    dbAuthProbeAt = 0;
    dbClearCaches();
  }
  return dbAuth;
}

function dbSaveAuth() {
  try {
    if (!host.saveState) return;
    host.saveState("auth", dbAuth ? JSON.stringify(dbAuth) : "");
  } catch (error) {}
}

function dbLoggedIn() {
  var auth = dbLoadAuth();
  return !!(auth && auth.cookie && !auth.expired);
}

function dbAuthExpired() {
  var auth = dbLoadAuth();
  return !!(auth && auth.cookie && auth.expired);
}

function dbLoginError() {
  var error = new Error(
    dbAuthExpired()
      ? "JavDB 登录已过期，请重新登录后再试"
      : "JavDB 需要登录，请先登录后再试"
  );
  error.loginRequired = true;
  error.loginwall = true;
  return error;
}

// 邊啲 category 冇 JavBus 後備、撞牆要報登入問題。
function dbLoginRequiredCategory(category) {
  var cat = str(category);
  return /^fc2(\||$)/.test(cat) ||
    /^rank:(playback|top|uncensored-|fc2-)/.test(cat) ||
    /(^|\|)(year=\d{4}|dur=)/.test(cat) ||
    /\+(year=\d{4}|dur=)/.test(cat);
}

function dbClearCaches() {
  pageCache = {};
  dbWallUntil = {};
  dbTagsCache = {};
}

// 合併 cookie 字串：後者同名覆蓋前者，次序穩定。
function dbMergeCookies(base, extra) {
  var order = [];
  var values = {};
  [base, extra].forEach(function (header) {
    str(header).split(";").forEach(function (pair) {
      var at = pair.indexOf("=");
      if (at <= 0) return;
      var name = pair.slice(0, at).trim();
      if (!name) return;
      if (!(name in values)) order.push(name);
      values[name] = pair.slice(at + 1).trim();
    });
  });
  return order.map(function (name) {
    return name + "=" + values[name];
  }).join("; ");
}

// 主域回 Set-Cookie（session 輪換）時更新保存嘅 cookie，
// 唔好用舊 session 用到過期先知。只認 javdb.com 回嘅，
// 鏡像域名嘅 session 唔同源、唔覆蓋主域登入狀態。
function dbAbsorbCookies(base, cookieHeader, requestAuthed) {
  // fix15：只有帶登入 cookie 嘅請求回嘅 Set-Cookie 先係
  // session 輪換；匿名請求回嘅新 session 唔可以覆蓋保存
  // 嘅登入 cookie，否則登入狀態俾匿名 session 洗走。
  if (!requestAuthed) return;
  var auth = dbLoadAuth();
  if (!auth || !auth.cookie || auth.expired) return;
  if (!cookieHeader) return;
  // App 直連只認主域回嘅；中間層主域俾地區封鎖，鏡像
  // 係實際上游，鏡像回嘅新 cookie 名照吸收（仍唔覆蓋
  // 已有 session 值，見下）。
  if (base !== "https://javdb.com" && !host.isMiddleware) return;
  // 只吸收保存 cookie 入面未有嘅新 cookie，唔覆蓋已有
  // session 值：站方回嘅 Set-Cookie 可能係降級／匿名
  // session，覆蓋咗登入 cookie 之後預告片 endpoint 就
  // 401/403（fix15 fixture 實證）。舊 session cookie 本身
  // 通常仍然有效，唔跟輪換唔會即刻失效。
  var existing = {};
  auth.cookie.split(";").forEach(function (pair) {
    var at = pair.indexOf("=");
    if (at > 0) existing[pair.slice(0, at).trim()] = true;
  });
  var fresh = str(cookieHeader).split(";").filter(function (pair) {
    var at = pair.indexOf("=");
    return at > 0 && !existing[pair.slice(0, at).trim()];
  }).join("; ");
  if (!fresh) return;
  var merged = dbMergeCookies(auth.cookie, fresh);
  if (merged !== auth.cookie) {
    auth.cookie = merged;
    dbSaveAuth();
  }
}

// fix17：頁面本身係登入版定匿名版。用戶真機 fix16 登入後
// 詳情冇預告片、劇照頭兩張重複封面——即攞到嘅係匿名版
// 詳情（cookie 擷取唔全／鏡像唔認主域 cookie／匿名快取）。
// 舊版只認登入牆頁（標題登入／openAuthModal），有碼詳情
// 匿名版係正常 200 頁面，照收照快取，永遠冇預告片。
// 判讀：有登出連結＝登入版；預告片格 href=/login（或
// signin 標記）＝匿名版；有登入連結冇登出連結＝匿名版；
// 兩樣都冇＝未知（唔誤殺版式變動）。
function dbPageAuthState(body, probePage) {
  var html = str(body);
  // fix18：標記形態唔可以只認雙引號相對路徑——單引號、
  // 絕對 URL、登出表單 action、預告片格登入形態
  // href="#preview-video-box"（Edge 登入實測）都係登入版
  // 證據。fix17 只認 href="/logout，首頁登出掣形態唔同
  // 嗰陣探測回 unknown 照放行保存，用戶見「已保存」但
  // 其實冇確認過登入狀態，詳情冇預告片都唔知邊步斷。
  if (/(?:href|action)\s*=\s*["'](?:https?:\/\/[^"']*)?\/logout(?:[?#"']|$)/i
      .test(html)) return "authed";
  if (/href\s*=\s*["']#preview-video-box["']/i.test(html)) return "authed";
  if (/data-auth-open\s*=\s*["'](?:signout|logout)["']/i.test(html)) {
    return "authed";
  }
  if (/data-auth-open\s*=\s*["']signin["']/i.test(html)) return "anon";
  if (/<a\b[^>]*href\s*=\s*["'][^"']*\/login(?:[?#][^"']*)?["']/i
      .test(html)) return "anon";
  // 密碼輸入框只喺探測頁（首頁／登入頁）先算匿名證據：
  // 詳情頁可能內嵌登入彈窗模板，登入版都有密碼框，
  // 唔可以憑呢樣將登入版誤判匿名。
  if (probePage &&
      /<input\b[^>]*type\s*=\s*["']?password\b/i.test(html)) {
    return "anon";
  }
  return "unknown";
}

// 保存 cookie 數目（只數名，唔記內容）：診斷顯示用，
// 用戶截圖可以對照保存嗰陣報嘅數目有冇唔同。
function dbCookieCount(cookie) {
  return str(cookie).split(";").filter(function (pair) {
    var at = pair.indexOf("=");
    return at > 0 && pair.slice(0, at).trim() !== "";
  }).length;
}

// fix17 保存驗證：setCookies 後即刻用保存嘅 cookie 探測
// 首頁，明確匿名就拒絕保存（擷取唔全，例如 HttpOnly
// session cookie 冇攞到），唔好假報「已登入」等用戶開
// 詳情先發現冇預告片。網絡／限流／未知一律放行，唔阻
// 保存；探測只睇登入／登出標記，唔記 cookie。
function dbProbePage(cookie, ua, path, base) {
  var probeBase = base || "https://javdb.com";
  try {
    var res = host.fetch({
      url: probeBase + path,
      headers: {
        "User-Agent": ua || USER_AGENT,
        "Accept-Language": "zh-TW,zh;q=0.9",
        Referer: probeBase + "/",
        Cookie: cookie
      },
      timeoutMs: 10000,
      limit: 2 * 1024 * 1024,
      anyStatus: true
    });
    if (Number(res && res.status) !== 200) return "unknown";
    var body = str(res.body);
    if (/正在處理的請求較多|正在处理的请求较多|too many requests|rate limit/i
        .test(body)) {
      return "unknown";
    }
    return dbPageAuthState(body, true);
  } catch (error) {
    return "unknown";
  }
}

function dbProbeSavedAuth(cookie, ua) {
  // fix18：首頁判唔到（unknown）唔好即刻放行當冇事——
  // 再探登入頁：已登入會跳返首頁／出登出標記，未登入
  // 出登入表單（密碼框）。兩頁都判唔到先回 unknown，
  // 保存照行但結果會標明未確認（見 account setCookies），
  // 唔再假報已確認登入。
  // fix20 搬機：中間層探測行鏡像（主域喺第二部機 451
  // 封鎖，探主域永遠 unknown，保存確認唔到）；任一鏡像
  // 確認登入版即 authed，鏡像明確匿名即 anon（伺服器
  // 用唔到呢份 cookie，唔好假報已保存登入）。App 直連
  // 維持只探主域。
  var bases = host.isMiddleware ? DB_BASES : ["https://javdb.com"];
  var sawAnon = false;
  for (var i = 0; i < bases.length; i++) {
    var state = dbProbePage(cookie, ua, "/", bases[i]);
    if (state === "unknown") {
      state = dbProbePage(cookie, ua, "/login", bases[i]);
    }
    if (state === "authed") return "authed";
    if (state === "anon") sawAnon = true;
  }
  return sawAnon ? "anon" : "unknown";
}

// 登入是否真係失效：撞登入牆唔等於過期（403 限流都係牆），
// 要探測首頁導航——登入咗有登出連結、冇「登入」連結；
// 匿名兩樣調轉。探測唔到（網絡／限流）唔標過期，寧願
// 下次再探，唔好誤報要重新登入。5 分鐘內只探一次。
function dbProbeExpired() {
  // 中間層鏡像唔認主域 cookie 唔等於登入過期（主域喺
  // 第二部機 451 探測唔到）：唔標過期，唔好叫用戶
  // 重新登入都係同一結果。App 直連探主域先標。
  if (host.isMiddleware) return;
  var auth = dbLoadAuth();
  if (!auth || !auth.cookie || auth.expired) return;
  var now = Date.now();
  if (now - dbAuthProbeAt < 5 * 60 * 1000) return;
  dbAuthProbeAt = now;
  if (dbProbeSavedAuth(auth.cookie, auth.ua) === "anon") {
    auth.expired = true;
    dbSaveAuth();
    dbClearCaches();
  }
}

function accountDirect(command, payload) {
  var cmd = str(command).trim();
  if (cmd === "setCookies") {
    var cookie = str(payload && payload.cookie).trim();
    if (!cookie) {
      throw new Error("未取得登录状态，请在页面登录后再保存");
    }
    // fix17：保存前驗證 cookie 真係登入狀態。擷取唔全
    // （HttpOnly session 冇攞到）嗰陣首頁會係匿名版，
    // 直接報錯叫用戶登入後再保存，唔好存低匿名 cookie
    // 假報已登入。探測唔到（網絡／限流）照保存。
    var probeUa = str(payload && payload.ua).trim();
    var probeState = dbProbeSavedAuth(cookie, probeUa);
    if (probeState === "anon") {
      throw new Error("未取得登录状态，请在页面登录后再保存");
    }
    dbAuthLoaded = true;
    dbAuth = {
      cookie: cookie,
      ua: probeUa,
      savedAt: Date.now(),
      expired: false,
      // fix20：保存探測結果跟登入狀態一齊存，詳情診斷
      // 講明保存嗰陣係已確認登入版定未能確認，唔使用戶
      // 重新登入先分到（只記分類，唔記 cookie 內容）。
      probe: probeState
    };
    dbAuthProbeAt = 0;
    dbSaveAuth();
    // 登入前後內容唔同（預告片／無碼／FC2）：清走匿名快取
    // 同登入牆冷卻，唔好繼續出舊結果。
    dbClearCaches();
    // probe 交返前端顯示：authed＝已確認登入版，
    // unknown＝探測判唔到（限流／標記形態唔同），保存
    // 成功唔等於確認咗，唔好再俾用戶以為保存即登入到。
    return {
      loggedIn: true,
      probe: probeState,
      cookieCount: dbCookieCount(cookie)
    };
  }
  if (cmd === "clearCookies" || cmd === "logout") {
    dbAuthLoaded = true;
    dbAuth = null;
    dbAuthProbeAt = 0;
    dbSaveAuth();
    dbClearCaches();
    return { loggedIn: false };
  }
  // status（command 空字串）：LibraryLogin／日本AV tab 用。
  var auth = dbLoadAuth();
  return {
    loggedIn: dbLoggedIn(),
    expired: dbAuthExpired(),
    savedAt: auth ? auth.savedAt : 0,
    cookieCount: auth ? dbCookieCount(auth.cookie) : 0
  };
}

function fetchDBOnce(base, path, forceAnon) {
  var res;
  var auth = forceAnon ? null : dbLoadAuth();
  var headers = {
    "User-Agent": auth && auth.cookie && auth.ua ? auth.ua : USER_AGENT,
    "Accept-Language": "zh-TW,zh;q=0.9",
    Referer: base + "/"
  };
  // 已保存登入（未過期）先帶 cookie；過期 cookie 帶咗都係
  // 匿名，唔好再帶去觸發站方異常判定。
  if (auth && auth.cookie && !auth.expired) headers.Cookie = auth.cookie;
  try {
    res = host.fetch({
      url: base + path,
      headers: headers,
      timeoutMs: 12000,
      limit: 6 * 1024 * 1024,
      acceptStatus: [404]
    });
  } catch (error) {
    var status = error && error.status ? Number(error.status) : 0;
    if (!status) {
      var matched = /HTTP (\d{3})/.exec(str((error && error.message) || error));
      status = matched ? Number(matched[1]) : 0;
    }
    if (status === 404) return { kind: "missing", base: base, status: status };
    // fix20：451 係地區封鎖（第二部機 javdb.com 實測），
    // 唔係網絡錯誤：唔退避重打同一域名，試鏡像；診斷
    // attempts 記 geoblock451 分明斷點。
    if (status === 451) {
      return { kind: "geoblock", base: base, status: status };
    }
    if (status === 429 || status === 503) {
      return { kind: "ratelimit", base: base, status: status };
    }
    // 403 係站方封鎖（實測搜尋連打後三域名一律 403 空 body），
    // 同登入牆一樣處理：唔退避重打、入冷卻、錯誤訊息講明
    // 站方限制，唔好當網絡錯誤重打九次再誤報找不到。
    if (status === 403 || (error && error.blocked)) {
      return { kind: "loginwall", base: base, status: status || 403 };
    }
    return { kind: "network", base: base, status: status,
      message: str((error && error.message) || error) };
  }
  if (res && Number(res.status) === 404) {
    return { kind: "missing", base: base, status: 404 };
  }
  if (res && (Number(res.status) === 429 || Number(res.status) === 503)) {
    return { kind: "ratelimit", base: base, status: Number(res.status) };
  }
  var body = str(res && res.body);
  if (body.indexOf("Due to copyright restrictions") >= 0) {
    return { kind: "geoblock", base: base,
      status: Number(res && res.status) || 451 };
  }
  // fix15 限流頁識別：JavDB 限流唔一定回 429/503，真機
  // 見到「正在處理的請求較多」載入失敗——200 回限流訊息
  // 頁嗰陣舊版當正常頁解析，列表空再跌後備／搜尋反查，
  // 請求越打越多越限流。認到訊息即當 ratelimit 處理。
  if (/正在處理的請求較多|正在处理的请求较多|請求較多|请求较多|too many requests|rate limit/i
      .test(body)) {
    return { kind: "ratelimit", base: base,
      status: Number(res && res.status) || 200 };
  }
  if (body.indexOf("openAuthModal") >= 0 || /<title>\s*登入/.test(body)) {
    return { kind: "loginwall", base: base,
      status: Number(res && res.status) || 200 };
  }
  // fix17：帶登入 cookie 但回匿名版頁面（cookie 擷取唔全
  // ／鏡像唔認主域 session）唔可以當成功收同快取——有碼
  // 詳情匿名版冇預告片、劇照頭張係封面，收咗就係用戶
  // fix16 症狀。回 anonpage，fetchDB 試埋其他域名，全部
  // 匿名先探測係咪真過期。
  var requestAuthed = !!(auth && auth.cookie && !auth.expired);
  if (requestAuthed && dbPageAuthState(body) === "anon") {
    return { kind: "anonpage", base: base,
      status: Number(res && res.status) || 200 };
  }
  // fix13：預告片 endpoint 要 same-origin session cookie
  // （網頁 JS fetch(dataset.url,{credentials:"same-origin",
  // headers:{"X-CSRF-Token":...}})，實測 app.js
  // startPreview）。記低 Set-Cookie 俾 resolveDbTrailer 用。
  var cookie = "";
  var responseHeaders = (res && res.headers) || {};
  for (var headerName in responseHeaders) {
    if (headerName.toLowerCase() === "set-cookie") {
      var values = responseHeaders[headerName];
      var list = Array.isArray(values) ? values : [values];
      cookie = list.map(function (value) {
        return str(value).split(";")[0].trim();
      }).filter(Boolean).join("; ");
    }
  }
  dbAbsorbCookies(base, cookie, requestAuthed);
  return {
    kind: "ok",
    base: base,
    cookie: cookie,
    authed: requestAuthed,
    authState: dbPageAuthState(body),
    body: body
      .replace(/<a\b[^>]*href="magnet:[^"]*"[^>]*>[\s\S]*?<\/a>/gi, "")
      .replace(/magnet:\?[^\s"'<>]+/gi, "")
  };
}

var dbBaseCursor = 0;
var dbTagsCache = {};
var dbWallUntil = {};
var dbRateLimitUntil = 0; // 全域限流冷卻（fix15，唔跟登入清快取）
var dbLastSession = { base: "https://javdb.com", cookie: "", authed: false };
// fix18 診斷：最近一次 fetchDB 嘅來源域名／係咪快取／
// 頁面登入狀態，詳情組診斷字串用（只記分類，唔記內容）。
var dbLastFetchMeta = {
  base: "", cached: false, requestAuthed: false, authState: "unknown"
};

// fix20 逐域名嘗試分類（只記域名＋分類＋狀態碼，唔記
// cookie／帳號／URL 路徑）：詳情診斷 attempts token 用，
// 分明邊個域名回登入版／匿名版／登入牆／限流／網絡錯誤，
// 唔再淨係知「跌咗後備」。
var dbAttemptLog = [];
function dbNoteAttempt(host, kind) {
  var entry = str(host).replace(/^https?:\/\//, "") + "-" + kind;
  if (dbAttemptLog[dbAttemptLog.length - 1] === entry) return;
  if (dbAttemptLog.length < 12) dbAttemptLog.push(entry);
}
function dbAttemptKind(result) {
  if (!result) return "network";
  if (result.kind === "ok") return result.authState || "unknown";
  if (result.kind === "geoblock") return "geoblock451";
  if (result.kind === "loginwall" && result.status === 403) {
    return "loginwall403";
  }
  if (result.kind === "ratelimit" && result.status &&
      result.status !== 200) {
    return "ratelimit" + result.status;
  }
  return result.kind || "network";
}

function fetchDB(path, tryOnce, forceAnon) {
  // 先同步登入狀態：其他 instance 剛登入／登出時，轉換偵測
  // 會清走匿名頁面快取，唔好喺清之前就回舊快取（fix15）。
  var authNow = forceAnon ? null : dbLoadAuth();
  // fix17：快取 key 分登入狀態（savedAt 唔同即唔同登入
  // session）。匿名版頁面唔可以俾登入後請求用，登入版
  // 亦唔可以俾登出後用；stale 後備同樣只認同一 key。
  var key = "db:" + (authNow && authNow.cookie && !authNow.expired
    ? "a" + authNow.savedAt
    : "anon") + ":" + path;
  var cached = pageCache[key];
  var now = Date.now();
  if (cached && now - cached.at < CACHE_FRESH_MS) {
    dbNoteAttempt(cached.base || "javdb.com",
      "cache-" + (cached.authState || dbPageAuthState(cached.body)));
    if (cached.base) {
      dbLastSession = {
        base: cached.base, cookie: cached.cookie || "",
        authed: !!cached.authed
      };
    }
    dbLastFetchMeta = {
      base: cached.base || "", cached: true,
      requestAuthed: !!cached.authed,
      authState: cached.authState || dbPageAuthState(cached.body)
    };
    return cached.body;
  }
  // 登入牆冷卻：搜尋／tag 類路徑全域名撞牆後 45 秒內唔再
  // 打站（連續開詳情時 ⇄ 搜尋逐次 9 個請求最易觸發限流，
  // 之後連詳情都 503／登入牆，劇照就消失）。冷卻期直接
  // throw，呼叫方跌返 JavBus 後備。
  var wallKey = path.split("?")[0];
  // fix15 全域限流冷卻：撞過限流之後 45 秒內唔再打 JavDB
  // （鏡像疑同一限流池，輪換域名唔係真分散，連打只會
  // 延長限流）；有 stale 快取照出舊內容，冇先出限流錯誤
  // 俾用戶重試，唔好成版請求風暴。
  if (now < dbRateLimitUntil) {
    if (cached && now - cached.at < CACHE_STALE_MS) {
      dbLastFetchMeta = {
        base: cached.base || "", cached: true,
        requestAuthed: !!cached.authed,
        authState: cached.authState || dbPageAuthState(cached.body)
      };
      return cached.body;
    }
    dbNoteAttempt("cooldown", "ratelimit");
    var limited = new Error(
      "JavDB 正在处理的请求较多（站方限流），请稍后再试");
    limited.ratelimit = true;
    throw limited;
  }
  if (dbWallUntil[wallKey] && now < dbWallUntil[wallKey]) {
    if (cached && now - cached.at < CACHE_STALE_MS) {
      dbLastFetchMeta = {
        base: cached.base || "", cached: true,
        requestAuthed: !!cached.authed,
        authState: cached.authState || dbPageAuthState(cached.body)
      };
      return cached.body;
    }
    dbNoteAttempt("cooldown", "loginwall");
    var cooled = new Error("JavDB loginwall");
    cooled.loginwall = true;
    throw cooled;
  }
  // 網絡錯誤只退避重試一輪（1.5 秒＋jitter）；限流／登入牆
  // 一輪三域名試完即停，唔再三輪九打（fix15 請求風暴根因）。
  var delays = [1500 + Math.floor(Math.random() * 700)];
  var lastError = null;
  var sawAuthWall = false;
  // tryOnce：登入牆機會高嘅路徑（無碼 tag 頁）只試一輪兩域名，
  // 撞牆即跌返後備，唔好退避重試拖慢成個列表。
  // 域名輪換起點：連續請求分散去三個域名，唔好全部壓主域
  // 觸發單域名限流（連續開十幾套詳情劇照消失嘅主因之一）。
  // 登入後固定主域先行（cookie 綁 javdb.com，見 dbLoadAuth
  // 上面說明）；匿名照舊輪換分散限流。
  // 中間層匿名喺兩個鏡像之間輪換分散限流，主域（451）
  // 只作最後後備，唔好三分一請求白打封鎖域名。
  var startBase = !forceAnon && dbLoggedIn()
    ? 0
    : dbBaseCursor++ % (host.isMiddleware ? 2 : DB_BASES.length);
  for (var attempt = 0; attempt <= (tryOnce ? 0 : delays.length); attempt++) {
    for (var bi = 0; bi < DB_BASES.length; bi++) {
      var b = (startBase + bi) % DB_BASES.length;
      var result = fetchDBOnce(DB_BASES[b], path, forceAnon);
      dbNoteAttempt(DB_BASES[b], dbAttemptKind(result));
      if (result.kind === "ok") {
        dbLastSession = {
          base: result.base, cookie: result.cookie || "",
          authed: !!result.authed
        };
        dbLastFetchMeta = {
          base: result.base, cached: false,
          requestAuthed: !!result.authed,
          authState: result.authState || "unknown"
        };
        pageCache[key] = {
          at: Date.now(), body: result.body,
          base: result.base, cookie: result.cookie || "",
          authed: !!result.authed,
          authState: result.authState || "unknown"
        };
        var keys = Object.keys(pageCache);
        if (keys.length > 160) {
          keys.sort(function (x, y) {
            return pageCache[x].at - pageCache[y].at;
          });
          for (var ki = 0; ki < keys.length - 160; ki++) {
            delete pageCache[keys[ki]];
          }
        }
        return result.body;
      }
      if (result.kind === "missing") {
        // 主域撞登入牆、鏡像回 404 唔等於內容唔存在：繼續試
        // 其他域名，最後照登入牆處理，唔好吞成空列表。
        if (lastError && lastError.kind === "loginwall") continue;
        return null;
      }
      if (result.kind === "anonpage") {
        sawAuthWall = true;
        // 呢個域名唔認保存嘅 cookie（多數鏡像）：試埋其他
        // 域名，主域認到就出登入版。唔覆蓋已記錄嘅限流，
        // 限流先係主因嗰陣錯誤訊息唔好變登入問題。
        if (!lastError || lastError.kind !== "ratelimit") {
          lastError = result;
        }
        continue;
      }
      if (result.kind === "loginwall") {
        sawAuthWall = true;
        // 主域名間歇登入牆（搜尋尤其常見）：先試鏡像，
        // 兩邊都係登入牆先 throw。舊版一撞牆就放棄，
        // TKSK-005 搜尋反查失敗跌去 JavBus 404 就係咁。
        lastError = result;
        continue;
      }
      lastError = result;
      // 網絡／限流都試埋鏡像域名（一輪最多三個請求），
      // 之後唔再退避重打同一路徑。
    }
    // 登入牆係 IP/頻率限制，退避重打同一路徑（舊版三輪×
    // 三域名共 9 個請求）只會加深限制、拖慢詳情；一輪三
    // 域名都牆就即刻交俾呼叫方行後備。
    if (lastError && (lastError.kind === "loginwall" ||
        lastError.kind === "ratelimit" ||
        lastError.kind === "geoblock" ||
        lastError.kind === "anonpage")) break;
    if (attempt < delays.length && host.sleep) host.sleep(delays[attempt]);
  }
  if (cached && now - cached.at < CACHE_STALE_MS) {
    dbLastFetchMeta = {
      base: cached.base || "", cached: true,
      requestAuthed: !!cached.authed,
      authState: cached.authState || dbPageAuthState(cached.body)
    };
    return cached.body;
  }
  // fix20 搬機實測：保存 cookie 帶去鏡像回登入牆
  // （主域 session 鏡像唔認／已失效），匿名反而出到
  // 公開列表／詳情。帶 cookie 全域名登入牆／匿名版
  // 嗰陣，公開路徑唔帶 cookie 再試一次，唔好俾壞
  // cookie 拖到跌 JavBus 後備；登入專屬路徑（FC2／
  // 無碼／熱播／TOP250）唔試匿名，照報登入問題。
  // attempts 兩段都留低，診斷分明 cookie 未生效。
  // 中間層主域最後回 451，lastError 係 geoblock 唔係
  // loginwall：用 sawAuthWall 判，唔好俾 451 遮住鏡像
  // 登入牆（實測第一版就係咁冇行到匿名再試）。
  if (!forceAnon && dbLoggedIn() && sawAuthWall &&
      !/^\/(fc2|uncensored)(\/|\?|$)/.test(path) &&
      !/^\/rankings\/(playback|top)(\?|$)/.test(path) &&
      !/[?&]t=(uncensored|fc2)(&|$)/.test(path) &&
      !/^\/tags\/(uncensored|fc2)(\?|$)/.test(path)) {
    try {
      return fetchDB(path, true, true);
    } catch (anonError) {
      // 匿名都攞唔到：落去原本登入牆處理。
    }
  }
  if (lastError && lastError.kind === "anonpage") {
    // 全部域名都回匿名版：探測保存嘅登入係咪真失效。
    // 真失效標過期（UI 會叫重新登入，唔再假報已登入）；
    // 探測唔到／仲登入到就當站方限制，唔清登入狀態。
    if (dbLoggedIn() && Date.now() >= dbRateLimitUntil) dbProbeExpired();
    // 已標過期就唔入冷卻：下一次請求唔帶 cookie 行匿名
    // 公開路即刻用得，唔好俾冷卻擋 20 秒。
    if (!dbAuthExpired()) dbWallUntil[wallKey] = Date.now() + 20 * 1000;
    var anonError = new Error(dbAuthExpired()
      ? "JavDB 登录已过期，请重新登录后再试"
      : "JavDB 暂时限制读取这部作品（网站登录限制或请求太频繁），请稍后再试");
    anonError.loginwall = true;
    throw anonError;
  }
  if (lastError && lastError.kind === "loginwall") {
    // 保存咗登入都撞牆：探測係咪真過期（限流唔標過期）。
    // 限流冷卻期間唔探測過期，唔好再加請求。
    if (dbLoggedIn() && Date.now() >= dbRateLimitUntil) dbProbeExpired();
    // 冷卻 20 秒：太長會令用戶撳多下都即刻失敗（舊版 45
    // 秒，期間詳情反查直接死）；太短又會連打加深限制。
    dbWallUntil[wallKey] = Date.now() + 20 * 1000;
    var wall = new Error("JavDB loginwall");
    wall.loginwall = true;
    throw wall;
  }
  if (lastError && lastError.kind === "geoblock") {
    // 全部域名地區封鎖：當登入牆類處理俾呼叫方跌後備，
    // 診斷 fail=geoblock 講明係出口地區問題，唔係作品
    // 唔存在、唔係登入過期（唔探測過期、唔清登入）。
    var geo = new Error("JavDB loginwall");
    geo.loginwall = true;
    geo.geoblock = true;
    throw geo;
  }
  if (lastError && lastError.kind === "ratelimit") {
    dbRateLimitUntil = Date.now() + 45 * 1000;
    dbWallUntil[wallKey] = dbRateLimitUntil;
    var rateError = new Error(
      "JavDB 正在处理的请求较多（站方限流），请稍后再试");
    rateError.ratelimit = true;
    throw rateError;
  }
  throw new Error(
    "JavDB 网络请求失败：" + (lastError ? lastError.message || "" : "")
  );
}

// 番號 -> JavDB video id 記憶快取：列表/搜尋見過嘅作品記住
// 對應 id，之後由任何入口（歷史、追劇、⇄、女優作品）入詳情
// 都可以直接攞 /v/<id>，唔使靠搜尋反查——搜尋係 JavDB 最易
// 撞登入牆嘅路徑（實測連打一兩次就牆），新番號 JavBus 又未
// 有，反查失敗就成部「找不到」（START-690、MVG-184）。
var codeVidCache = {};

function rememberCodeVid(code, vid) {
  var key = str(code).toUpperCase().replace(/[-_\s.]/g, "");
  if (key && /^[A-Za-z0-9_-]+$/.test(str(vid))) {
    codeVidCache[key] = str(vid);
    var keys = Object.keys(codeVidCache);
    if (keys.length > 2000) {
      for (var i = 0; i < keys.length - 2000; i++) {
        delete codeVidCache[keys[i]];
      }
    }
  }
}

function parseDBList(html) {
  var items = [];
  var re = /<a\b([^>]*href="\/v\/([A-Za-z0-9_-]+)"[^>]*)>([\s\S]*?)<\/a>/g;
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
    rememberCodeVid(code, match[2]);
    items.push({
      id: host.dramaId(code),
      source: host.source,
      // sourceId 帶埋 JavDB video id（番號|v:<id>）：詳情可直接
      // 攞 /v/<id>，唔使靠搜尋番號反查——搜尋限流/登入牆嗰陣
      // 反查失敗、JavBus 又未必有呢部（實測 IPOK-046 等回 404），
      // 就會「找不到这部作品」。drama id 仍以番號計，唔影響
      // 追劇/歷史/⇄ 配對。
      sourceId: code + "|v:" + match[2],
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
  // 只認分頁連結 href 入面嘅 page=N+1，唔好俾頁面其他位置
  // （搜尋建議/排行連結等）嘅 page= 字串誤判有下一頁，否則
  // 會不停攞重複/空頁。JavDB 分頁 href 形態 ?page=2、
  // ?vft=2&page=2，搜尋/tag 列表係 &amp; 分隔：
  // /search?f=all&amp;page=2&amp;q=...（實測 2026-12-14，
  // 之前唔認 &amp;，點 tag 後只顯示一頁碌唔到下一頁）。
  // fix21：有碼／無碼／女優列表一齊得一頁（之前正常），
  // 分頁判斷唔可以只認一種 href 形態——單引號 href、
  // page 參數後面跟 #fragment／其他分隔、尾頁連結
  // page=M（M>N+1）、下一頁文字連結全部認。認唔到都唔
  // 等於冇下一頁，catalogPageDirect 仲有滿頁兜底。
  var re = new RegExp(
    "href\\s*=\\s*[\"'][^\"']*(?:[?&]|&amp;)page=" +
      (page + 1) + "(?:&amp;|[&#\"']|$)", "i"
  );
  if (re.test(html)) return true;
  // 尾頁／跳頁連結：pagination 區入面有 page=M 且 M 大過
  // 目前頁，即係仲有下一頁。
  var pageLinkRe = /href\s*=\s*["'][^"']*(?:[?&]|&amp;)page=(\d+)(?:&amp;|[&#"']|$)/gi;
  var pageLink;
  var paginationAt = html.search(/pagination/i);
  while ((pageLink = pageLinkRe.exec(html)) !== null) {
    if (Number(pageLink[1]) > page &&
        (paginationAt < 0 || pageLink.index > paginationAt - 200)) {
      return true;
    }
  }
  // fix15：排行榜分頁可能只出 rel="next" 連結（href 參數
  // 次序／形態唔同），認埋佢，唔好 hasMore 誤判 false
  // 令排行榜碌唔到下一頁。fix21 認埋單引號。
  if (/<a\b[^>]*rel\s*=\s*["']next["'][^>]*href\s*=\s*["'][^"']+["']/i.test(html) ||
      /<a\b[^>]*href\s*=\s*["'][^"']+["'][^>]*rel\s*=\s*["']next["']/i.test(html)) {
    return true;
  }
  // 下一頁文字連結（href 唔係 #／javascript: 死連結）。
  var nextTextRe = /<a\b([^>]*)>([\s\S]*?)<\/a>/gi;
  var nextHit;
  while ((nextHit = nextTextRe.exec(html)) !== null) {
    if (!/(?:下一頁|下一页|Next)/.test(nextHit[2])) continue;
    var nextHref = attrOf(nextHit[1], "href");
    if (nextHref && nextHref !== "#" &&
        !/^javascript:/i.test(nextHref)) return true;
  }
  return false;
}

// fix21 滿頁兜底：JavDB 列表一頁幾十項（有碼／無碼／
// 女優／排行榜／搜尋都係），攞到滿頁（>=20 項）但分頁
// 連結認唔到嗰陣，hasMore 唔可以判 false 令列表得一頁；
// 照出下一頁請求，真係尾頁嗰陣下一頁回空／重複，Dart
// 空頁即停＋重複 streak 兜底，唔會無限碌。
function dbFullPage(items) {
  return Array.isArray(items) && items.length >= 20;
}

// category -> JavDB path；null = JavDB 唔支援（無碼/類別要登入），
// 直接行 JavBus。

// 年份／時長篩選（fix14，登入後先有）：JavDB /tags 頁嘅
// 篩選參數名（cX=Y）匿名攞唔到（登入牆）、亦唔估——登入後
// 攞一次 /tags 頁，按連結文字（年份數字／時長範圍）解析
// 返參數再砌列表 URL，結果快取 6 小時。解析唔到就出明確
// 錯誤，唔好出錯列表扮篩選成功。
function dbTagsScopePath(scope) {
  if (scope === "uncensored") return "/tags/uncensored?c10=1";
  if (scope === "fc2") return "/tags/fc2?c10=1";
  return "/tags?c10=1";
}

function dbTagsLinks(scope) {
  var cached = dbTagsCache[scope];
  if (cached && Date.now() - cached.at < 6 * 60 * 60 * 1000) {
    return cached.links;
  }
  var html = fetchDB(dbTagsScopePath(scope));
  if (html === null) throw dbLoginError();
  var links = [];
  var re = /<a\b[^>]*href="(\/tags[^"]*)"[^>]*>([\s\S]*?)<\/a>/g;
  var match;
  while ((match = re.exec(html)) !== null) {
    var text = textOf(match[2]).replace(/\s+/g, "");
    if (!text) continue;
    links.push({
      href: match[1].replace(/&amp;/g, "&"),
      text: text
    });
  }
  dbTagsCache[scope] = { at: Date.now(), links: links };
  return links;
}

// 時長 code -> 連結文字要含嘅數字組合（站方寫法可能係
// 「60分鐘以下」「60-90分鐘」「180分鐘以上」等，認數字唔認
// 全文，繁簡／單位寫法差異都包到）。
function dbDurationNumbers(code) {
  return {
    "lt60": [60],
    "60-90": [60, 90],
    "90-120": [90, 120],
    "120-180": [120, 180],
    "gt180": [180]
  }[code] || [];
}

function dbTagsFilterPath(page, scope, flags) {
  var year = "";
  var dur = "";
  flags.forEach(function (flag) {
    if (flag.indexOf("year=") === 0) year = flag.slice(5);
    if (flag.indexOf("dur=") === 0) dur = flag.slice(4);
  });
  if (!year && !dur) return null;
  if (!dbLoggedIn()) throw dbLoginError();
  var links = dbTagsLinks(scope);
  var params = {};
  var order = [];
  var absorb = function (href) {
    var query = href.split("?")[1] || "";
    query.split("&").forEach(function (pair) {
      var at = pair.indexOf("=");
      if (at <= 0) return;
      var key = pair.slice(0, at);
      if (key === "page" || key === "vst" || key === "vft") return;
      if (!(key in params)) order.push(key);
      params[key] = pair.slice(at + 1);
    });
  };
  if (year) {
    var yearLink = links.filter(function (link) {
      return link.text === year || link.text === year + "年";
    })[0];
    if (!yearLink) {
      throw new Error("JavDB 年份筛选暂时无法取得，请稍后再试");
    }
    absorb(yearLink.href);
  }
  if (dur) {
    var numbers = dbDurationNumbers(dur);
    var durLink = links.filter(function (link) {
      var found = (link.text.match(/\d+/g) || []).map(Number);
      return found.length === numbers.length &&
        numbers.every(function (n, i) { return found[i] === n; }) &&
        /分|時|时|hour|min/i.test(link.text);
    })[0];
    if (!durLink) {
      throw new Error("JavDB 时长筛选暂时无法取得，请稍后再试");
    }
    absorb(durLink.href);
  }
  if (!order.length) {
    throw new Error("JavDB 筛选暂时无法取得，请稍后再试");
  }
  var base = scope === "uncensored"
    ? "/tags/uncensored"
    : scope === "fc2" ? "/tags/fc2" : "/tags";
  var query = order.map(function (key) {
    return key + "=" + params[key];
  });
  if (flags.indexOf("date") >= 0) query.push("vst=1");
  if (page > 1) query.push("page=" + page);
  return { path: base + "?" + query.join("&"), actresses: false };
}

function dbCatalogPath(page, category) {
  var raw = str(category).trim() || "censored";
  var parts = raw.split("|");
  var cat = parts[0];
  var filter = parts[1] || "";
  var q = page > 1 ? "?page=" + page : "";
  // 番號 filter（實測 2026-12-14）：全部=/、有碼=/censored 公開；
  // 含字幕 vft=2、發布日期排序 vft=1&vst=1，兩者可加 page 分頁；
  // 熱播 /rankings/playback 要登入，改用公開排行榜
  // /rankings/movies?p=daily&t=censored（60 項單頁，hasMore=false）；
  // 無碼/FC2 列表要登入（/uncensored 302、/fc2 回登入牆），
  // 無碼跌返 JavBus，FC2 無公開後備（catalogPage 出明確錯誤，
  // UI chip 停用唔俾揀入死路）。含字幕+熱播唔可組合（排行榜
  // 無 vft），hot 優先，UI 嗰邊互斥。
  // 排行榜（實測 2026-12-14 全部公開）：有碼日／週／月榜
  // /rankings/movies?p=daily|weekly|monthly&t=censored（60 項
  // 單頁）、FANZA 成人獎 /rankings/fanza_award。熱播／TOP250／
  // 無碼榜／FC2 榜要登入，UI 已刪走唔出 chip。
  // 排行榜：公開有碼日／週／月＋FANZA；登入後加熱播
  // /rankings/playback、TOP250 /rankings/top、無碼榜／
  // FC2榜 /rankings/movies?t=uncensored|fc2（路徑實測自
  // 首頁導航 2026-12-15，匿名全部跳登入頁，UI 未登入
  // 唔出 chip）。TOP250 可能有分頁，唔標 single。
  var rank = /^rank:(daily|weekly|monthly|fanza|playback|top|uncensored-(daily|weekly|monthly)|fc2-(daily|weekly|monthly))$/.test(cat)
    ? /^rank:(daily|weekly|monthly|fanza|playback|top|uncensored-(daily|weekly|monthly)|fc2-(daily|weekly|monthly))$/.exec(cat)
    : null;
  if (rank) {
    // fix15：排行榜唔會轉頁根因——除 TOP250 外全部標 single
    // （hasMore 永遠 false），TOP250 又冇帶 page 參數（第 2
    // 頁攞返第 1 頁，去重 0 新增卡死）。全部排行榜改真分頁：
    // page>1 帶 &page=N／?page=N，hasMore 由頁面分頁連結
    // （dbHasNext）決定；站方真係單頁冇分頁連結就自然停，
    // 唔出死碌。重複頁由 Dart 去重 streak 兜底停載。
    var rankId = rank[1];
    var scoped = /^(uncensored|fc2)-(daily|weekly|monthly)$/.exec(rankId);
    var rankPath = rankId === "playback"
      ? "/rankings/playback"
      : rankId === "top"
        ? "/rankings/top"
        : rankId === "fanza"
          ? "/rankings/fanza_award"
          : scoped
            ? "/rankings/movies?p=" + scoped[2] + "&t=" + scoped[1]
            : "/rankings/movies?p=" + rankId + "&t=censored";
    if (page > 1) {
      rankPath += (rankPath.indexOf("?") >= 0 ? "&" : "?") + "page=" + page;
    }
    // fix21 真請求實測（鏡像匿名）：日榜 60 項單頁、冇
    // 分頁連結，page=2 回同一頁——排行榜唔行滿頁兜底，
    // 只認分頁連結；TOP250／熱播可能真分頁，照兜底。
    return {
      path: rankPath, actresses: false,
      rankSingle: rankId !== "top" && rankId !== "playback"
    };
  }
  // 有碼 filter（實測）：含字幕 vft=2、含短評 vft=3、發布日期
  // 排序 vst=1，可組合（vft=2&vst=1）；可播放／磁鏈相關唔做。
  // 無碼／FC2 列表要登入：無碼跌返 JavBus，FC2 已刪走。
  if (cat === "censored") {
    var flags = filter ? filter.split("+") : [];
    var censoredTags = dbTagsFilterPath(page, "censored", flags);
    if (censoredTags) return censoredTags;
    var params = [];
    if (flags.indexOf("sub") >= 0) params.push("vft=2");
    else if (flags.indexOf("review") >= 0) params.push("vft=3");
    else if (flags.indexOf("date") >= 0) params.push("vft=1");
    if (flags.indexOf("date") >= 0) params.push("vst=1");
    if (page > 1) params.push("page=" + page);
    return {
      path: "/censored" + (params.length ? "?" + params.join("&") : ""),
      actresses: false
    };
  }
  // 無碼列表：用戶提供 JavDB 無碼 tag 頁
  // /tags/uncensored?c10=1（封面 covers/<xx>/<vid>.jpg、
  // 番號同封面對得上、分頁 &page=N，同其他 JavDB 列表同款
  // parseDBList）。實測 2026-12-15 匿名（主域名＋鏡像、
  // 帶 cookie／XHR header 都一樣）回登入 JS
  // （openAuthModal signin，86 bytes），所以 tryOnce 試一次，
  // 撞登入牆 catalogPage 跌返 JavBus 後備（無碼封面用
  // /imgs/cover 大圖，帶 Referer 載入，見 largeCover）；
  // 用戶網絡／站方日後公開即自動用 JavDB 封面，唔使再改。
  // |date 帶 vst=1 盡量真排序，
  // UI 本地日期排序再保證。
  if (cat === "uncensored" || cat === "fc2") {
    var scopeFlags = filter ? filter.split("+") : [];
    var scopedTags = dbTagsFilterPath(page, cat, scopeFlags);
    if (scopedTags) return scopedTags;
    if (cat === "fc2") {
      // FC2 列表 /fc2 要登入（匿名跳登入頁實測），冇後備。
      var fc2Params = [];
      if (scopeFlags.indexOf("date") >= 0) fc2Params.push("vst=1");
      if (page > 1) fc2Params.push("page=" + page);
      return {
        path: "/fc2" + (fc2Params.length ? "?" + fc2Params.join("&") : ""),
        actresses: false
      };
    }
    if (dbLoggedIn()) {
      // 登入後行正規無碼列表 /uncensored（同 /censored 同款
      // vft/vst 參數），封面係 JavDB covers。
      var uncParams2 = [];
      if (scopeFlags.indexOf("date") >= 0) uncParams2.push("vst=1");
      if (page > 1) uncParams2.push("page=" + page);
      return {
        path: "/uncensored" +
          (uncParams2.length ? "?" + uncParams2.join("&") : ""),
        actresses: false
      };
    }
    var uncParams = ["c10=1"];
    if (filter === "date") uncParams.push("vst=1");
    if (page > 1) uncParams.push("page=" + page);
    return {
      path: "/tags/uncensored?" + uncParams.join("&"),
      actresses: false,
      tryOnce: true
    };
  }
  // 女優列表：有碼 /actors/censored 真分頁公開；無碼 JavDB
  // 演員詳情要登入，行 JavBus（呢度回 null 跌返後備）。
  if (cat === "actresses") {
    return { path: "/actors/censored" + q, actresses: true };
  }
  // 無碼女優：/actors/uncensored 列表匿名都公開（2026-12-15
  // 實測），但女優詳情要登入——匿名行 JavBus 後備先入到
  // 詳情，登入後先行 JavDB 無碼女優庫。
  if (cat === "actresses-uncensored" && dbLoggedIn()) {
    return { path: "/actors/uncensored" + q, actresses: true };
  }
  // 系列／片商索引（公開，有分頁）：/series、/makers。
  // 無碼系列／片商要登入，唔出入口。
  if (cat === "series-index" || cat === "makers-index") {
    return {
      path: (cat === "series-index" ? "/series" : "/makers") + q,
      index: cat === "series-index" ? "series" : "studio"
    };
  }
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
  // 類別列表：登入後直接行 /tags?cX=Y（詳情類別連結原樣，
  // 結果準過搜尋類別名）；匿名 /tags 要登入，改用搜尋該
  // 類別名（公開）出列表。id 形態 db-c4-17_<名>（有碼）／
  // db-u-c4-17_<名>（無碼）／db-f-c4-17_<名>（FC2）。
  var genre = /^genre:db-(?:([uf])-)??([a-z0-9]+)-([0-9]+)_([A-Za-z0-9_-]+)$/.exec(cat);
  if (genre) {
    if (dbLoggedIn()) {
      var genreBase = genre[1] === "u"
        ? "/tags/uncensored"
        : genre[1] === "f" ? "/tags/fc2" : "/tags";
      return {
        path: genreBase + "?" + genre[2] + "=" + genre[3] +
          (filter === "date" ? "&vst=1" : "") +
          (page > 1 ? "&page=" + page : ""),
        actresses: false
      };
    }
    return {
      path: "/search?q=" + encodeURIComponent(b64urlDecode(genre[4])) +
        "&f=all" + (filter === "date" ? "&vst=1" : "") +
        (page > 1 ? "&page=" + page : ""),
      actresses: false
    };
  }
  var kinds = { studio: "makers", series: "series", director: "directors", label: "labels" };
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
  // 欄位標籤繁簡都認（鏡像／語言切換時唔好成版欄位唔見）；
  // 「發行」係發行商（實測 JNT-127 詳情有呢行，之前漏咗）。
  var labels = {
    "番號": "code", "番号": "code", "日期": "releaseDate",
    "時長": "duration", "时长": "duration",
    "導演": "director", "导演": "director",
    "片商": "studio", "發行": "label", "发行": "label",
    "發行商": "label", "发行商": "label",
    "系列": "series", "評分": "score", "评分": "score"
  };
  while ((block = blockRe.exec(html)) !== null) {
    var label = textOf(block[1]);
    var inner = block[2];
    if (label === "類別" || label === "类别") {
      var genreRe = /<a\b[^>]*href="\/tags(?:\/(uncensored|fc2))?\?([a-z0-9]+)=([0-9]+)"[^>]*>([^<]+)<\/a>/g;
      var genre;
      while ((genre = genreRe.exec(inner)) !== null) {
        var scopePrefix = genre[1] === "uncensored"
          ? "u-"
          : genre[1] === "fc2" ? "f-" : "";
        genres.push({
          kind: "genre",
          id: "db-" + scopePrefix + genre[2] + "-" + genre[3] +
            "_" + b64url(textOf(genre[4])),
          name: textOf(genre[4])
        });
      }
      continue;
    }
    if (label === "演員" || label === "演员") {
      var castRe = /<a\b[^>]*href="\/actors\/([A-Za-z0-9]+)"[^>]*>([^<]+)<\/a>/g;
      var member;
      while ((member = castRe.exec(inner)) !== null) {
        // JavDB 演員頭像 URL 規律（實測 200）：avatars/<id 前兩字
        // 小寫>/<id>.jpg。之前 avatar 一律空，詳情演員全部 placeholder。
        cast.push({
          name: textOf(member[2]),
          avatar: "https://c0.jdbstatic.com/avatars/" +
            member[1].slice(0, 2).toLowerCase() + "/" + member[1] + ".jpg",
          actor: "db-" + member[1]
        });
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
      var ref = /^\/(makers|series|directors|labels)\/([A-Za-z0-9]+)/.exec(href);
      if (ref) {
        kind = { makers: "studio", series: "series", directors: "director", labels: "label" }[ref[1]];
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
  // 預告片（fix16，2026-12-15 用戶 Edge 登入實測更正
  // fix13/fix15 方向）：登入後直鏈內嵌喺詳情頁 HTML 嘅
  // #preview-video-box 容器入面 <video src="...mp4">，
  // gallery 第一格 href="#preview-video-box" 撳落彈出
  // 播放；未登入嗰格 href="/login"、頁面冇 video src。
  // 唔係 endpoint 請求，唔使打 preview endpoint。fix15
  // 認唔到係因為容器 regex 只捉到 #preview-video-box
  // 開頭 tag 本身（src 喺入面嘅 video 元素，唔喺容器
  // tag），全頁後備又只認雙引號絕對 mp4/m3u8。fix16
  // 直接抽容器入面 video/source 嘅 src：屬性順序、單雙
  // 引號、protocol-relative、相對路徑都認，&amp; 還原。
  // endpoint 只留做後備：容器冇直鏈但元素明確帶
  // data-url 先由 resolveDbTrailer 打一次；真實登入頁
  // 有直鏈就零額外請求、唔食限流額度。成頁猜 endpoint
  // 路徑嗰段刪走（會誤打請求）。未登入冇直鏈唔出死掣。
  var previewThumb = "";
  var trailer = "";
  var trailerEndpoint = "";
  var csrfMatch =
    /<meta[^>]*name="csrf-token"[^>]*content="([^"]+)"/.exec(html) ||
    /<meta[^>]*content="([^"]+)"[^>]*name="csrf-token"/.exec(html);
  var normalizeTrailerSrc = function (src) {
    var value = str(src).trim().replace(/&amp;/g, "&");
    if (!value || /^(?:blob|data|javascript):/i.test(value)) return "";
    if (value.indexOf("//") === 0) value = "https:" + value;
    else if (value.charAt(0) === "/") {
      value = (dbLastSession.base || "https://javdb.com") + value;
    }
    return /^https?:\/\/[^\s"']+$/i.test(value) ? value : "";
  };
  // fix21：用戶 Edge Network 實證登入版預告片係 JavDB 自存
  // HLS（host h1.hnhr01.com、路徑 /preview_videos/.../
  // *.mp4/seg-...ts?sign=...&t=...、HLS player chunk），
  // 唔係 <video src="...mp4">。playlist URL 可能喺容器
  // data-* 屬性、容器內 script/JSON、或者頁尾 player 初始化
  // script，舊 parser 只抽 video/source src/data-src 就漏。
  // streamUrlIn 喺任意 fragment（屬性/script/JSON 原文）抽
  // 可播直鏈：.m3u8 playlist 優先，其次 preview_videos
  // 路徑（非 .ts 分段／非圖片）、.mp4（唔可以係
  // *.mp4/seg-...ts 嘅前半截）。JSON 逃逸（\/、\u0026）、
  // &amp;、protocol-relative、相對路徑都還原。只抽頁面
  // 真有嘅 URL，唔由 .ts 分段估 playlist 形態。
  var unescapeStreamText = function (text) {
    return str(text)
      .replace(/\\u([0-9a-fA-F]{4})/g, function (_, hex) {
        return String.fromCharCode(parseInt(hex, 16));
      })
      .replace(/\\\//g, "/")
      .replace(/&#x([0-9a-fA-F]+);/g, function (_, hex) {
        return String.fromCharCode(parseInt(hex, 16));
      })
      .replace(/&#(\d+);/g, function (_, dec) {
        return String.fromCharCode(Number(dec));
      })
      .replace(/&amp;/g, "&")
      .replace(/&quot;/g, '"');
  };
  var streamUrlIn = function (fragment) {
    var text = unescapeStreamText(fragment);
    var re = /(?:https?:)?\/\/[^\s"'<>\\]+|\/[A-Za-z0-9._~%\/-]*preview_videos\/[^\s"'<>\\]*/gi;
    var best = "";
    var bestRank = 99;
    var hit;
    while ((hit = re.exec(text)) !== null) {
      var url = hit[0].replace(/[),.;\]}]+$/, "");
      var path = url.split("?")[0];
      var isPlaylist = /\.m3u8$/i.test(path);
      var isMp4 = /\.mp4$/i.test(path);
      var isPreviewPath = /\/preview_videos\//i.test(path) &&
        !/\.(?:ts|jpe?g|png|webp|gif)$/i.test(path);
      if (!isPlaylist && !isMp4 && !isPreviewPath) continue;
      var normalized = normalizeTrailerSrc(url);
      if (!normalized) continue;
      var rank = isPlaylist && isPreviewPath ? 0
        : isPlaylist ? 1
        : isPreviewPath ? 2 : 3;
      if (rank === 0) return normalized;
      if (rank < bestRank) {
        bestRank = rank;
        best = normalized;
      }
    }
    return best;
  };
  var trailerSrcIn = function (fragment) {
    var tagRe = /<(?:video|source)\b[^>]*>/gi;
    var tag;
    while ((tag = tagRe.exec(fragment)) !== null) {
      var src = normalizeTrailerSrc(
        attrOf(tag[0], "src") || attrOf(tag[0], "data-src"));
      if (src) return src;
      // HLS player 形態：video/source 帶 data-url／data-hls
      // 等屬性放 playlist，src 本身可能空或者 blob:。
      var dataAttrs = ["data-url", "data-hls", "data-stream",
        "data-stream-url", "data-video-url", "data-preview-url",
        "data-source"];
      for (var ai = 0; ai < dataAttrs.length; ai++) {
        var dataSrc = streamUrlIn(attrOf(tag[0], dataAttrs[ai]));
        if (dataSrc) return dataSrc;
      }
    }
    return "";
  };
  // #preview-video-box 容器（任意 tag、id 單雙引號、屬性
  // 順序不限）：同名 tag 深度計數抽成個容器，唔伸去
  // 容器外嘅 video。
  var previewBoxAt = -1;
  var boxOpen =
    /<([a-z][a-z0-9-]*)\b[^>]*\bid\s*=\s*(?:"preview-video-box"|'preview-video-box')[^>]*>/i
      .exec(html);
  if (boxOpen) {
    previewBoxAt = boxOpen.index;
    var previewBoxHtml = boxOpen[0];
    if (!/^(?:video|source)$/i.test(boxOpen[1])) {
      var depth = 1;
      var scanRe = new RegExp(
        "<(/?)" + boxOpen[1] + "\\b[^>]*?(/?)>", "gi");
      scanRe.lastIndex = boxOpen.index + boxOpen[0].length;
      var scan;
      var boxEnd = html.length;
      while ((scan = scanRe.exec(html)) !== null) {
        if (scan[1]) {
          depth--;
          if (depth === 0) {
            boxEnd = scanRe.lastIndex;
            break;
          }
        } else if (!scan[2]) {
          depth++;
        }
      }
      previewBoxHtml = html.slice(boxOpen.index, boxEnd);
    }
    trailer = trailerSrcIn(previewBoxHtml);
    // fix18：容器本身帶 data-src 直鏈／data-url endpoint
    // 嘅形態都認（video 元素未渲染 src 嗰陣唔好漏）。
    if (!trailer) {
      var boxSrc = normalizeTrailerSrc(
        attrOf(boxOpen[0], "data-src") || attrOf(boxOpen[0], "src"));
      if (/^https?:\/\/[^"]+\.(?:mp4|m3u8)/i.test(boxSrc)) {
        trailer = boxSrc;
      }
    }
    // fix21：容器內任意元素 data-* 屬性／script／JSON 入面
    // 嘅 HLS playlist 都抽（HLS player 形態 video 可能冇
    // src，playlist 喺 data 屬性或者初始化 script）。
    if (!trailer) trailer = streamUrlIn(previewBoxHtml);
    var boxVideoTag = /<video\b[^>]*>/i.exec(previewBoxHtml);
    if (boxVideoTag) {
      previewThumb = attrOf(boxVideoTag[0], "poster") || previewThumb;
    }
  }
  // gallery 預告片格：登入 href="#preview-video-box"、
  // 未登入 href="/login"（內含預告片字樣）。格入面縮圖
  // 記低俾下面劇照剔除，位置俾窗口邏輯用；呢格本身
  // 唔可以當劇照（tile-item 收集嗰陣再剔一次，雙保險）。
  var previewTileIndex = -1;
  // fix18 診斷：預告片格形態（authed＝href 指向預告片
  // 容器、anon＝指向登入、preview＝只有 class／字樣、
  // none＝冇格），截圖一眼分到頁面係登入版定匿名版。
  var previewTileKind = "none";
  var anchorRe = /<a\b[^>]*>([\s\S]*?)<\/a>/gi;
  var anchorHit;
  while ((anchorHit = anchorRe.exec(html)) !== null) {
    var anchorTag = anchorHit[0].slice(0, anchorHit[0].indexOf(">") + 1);
    var anchorHref = attrOf(anchorTag, "href");
    // fix17：預告片格形態唔止兩種 href——signin 標記、
    // preview class、格內預告片字樣都認，唔好漏剔令
    // 封面縮圖入劇照頭張。
    var isPreviewTile = anchorHref === "#preview-video-box" ||
      /data-auth-open="signin"/.test(anchorTag) ||
      /preview/.test(attrOf(anchorTag, "class")) ||
      ((/\/login(?:[?#]|$)/.test(anchorHref) ||
        /signin/.test(anchorHref)) &&
        /(?:預告片|预告片)/.test(anchorHit[1]));
    if (!isPreviewTile) continue;
    previewTileIndex = anchorHit.index;
    previewTileKind = anchorHref === "#preview-video-box"
      ? "authed"
      : (/\/login(?:[?#]|$)/.test(anchorHref) ||
          /signin/.test(anchorHref) ||
          /data-auth-open\s*=\s*["']signin["']/.test(anchorTag))
        ? "anon"
        : "preview";
    // 格本身帶 data-url endpoint／data-src 直鏈都收，
    // 唔好淨係等容器入面嘅 video 元素。
    if (!trailerEndpoint) {
      trailerEndpoint = attrOf(anchorTag, "data-url") ||
        attrOf(anchorTag, "data-preview-url") || "";
    }
    if (!trailer) {
      var tileSrc = normalizeTrailerSrc(attrOf(anchorTag, "data-src"));
      if (/^https?:\/\/[^"]+\.(?:mp4|m3u8)/i.test(tileSrc)) {
        trailer = tileSrc;
      }
    }
    if (!trailer) trailer = streamUrlIn(anchorTag);
    var tileImg = /<img\b[^>]*>/i.exec(anchorHit[1]);
    if (tileImg) {
      previewThumb = attrOf(tileImg[0], "src") ||
        attrOf(tileImg[0], "data-src") || previewThumb;
    }
    break;
  }
  // 後備形態（舊版式）：previewVideo target 元素帶
  // data-url endpoint、#preview-video video 直鏈、舊
  // preview-video-container。只喺 #preview-video-box
  // 抽唔到直鏈時先用，唔覆蓋上面嘅直鏈。
  var previewVideoMatch =
    /<video\b([^>]*(?:id="preview-video"|previewVideo)[^>]*)>([\s\S]*?)<\/video>/i
      .exec(html) ||
    /<[^>]*(?:data-(?:[a-z-]+-)?target="previewVideo"|data-controller="[^"]*preview[^"]*"|(?:id|class)="[^"]*preview-video[^"]*")[^>]*>/i
      .exec(html);
  if (previewVideoMatch) {
    var pvAttrs = previewVideoMatch[1] || previewVideoMatch[0];
    trailerEndpoint = attrOf(pvAttrs, "data-url") ||
      attrOf(pvAttrs, "data-preview-url") ||
      attrOf(pvAttrs, "data-stream-url") ||
      attrOf(pvAttrs, "data-video-url") || "";
    if (!trailer) {
      var pvSrc = normalizeTrailerSrc(
        attrOf(pvAttrs, "src") || attrOf(pvAttrs, "data-src"));
      if (!pvSrc && previewVideoMatch[2]) {
        pvSrc = trailerSrcIn(previewVideoMatch[2]);
      }
      if (/^https?:\/\/[^\"]+\.(?:mp4|m3u8)/i.test(pvSrc)) {
        trailer = pvSrc;
      }
      if (!trailer) {
        trailer = streamUrlIn(pvAttrs) ||
          (previewVideoMatch[2] ? streamUrlIn(previewVideoMatch[2]) : "");
      }
    }
    previewThumb = attrOf(pvAttrs, "poster") || previewThumb;
  }
  var previewMatch =
    /<a\b[^>]*class="preview-video-container"[^>]*>([\s\S]*?)<\/a>/.exec(html);
  if (previewMatch) {
    var thumbMatch = /<img\b[^>]*src="([^"]+)"/.exec(previewMatch[1]);
    if (thumbMatch) previewThumb = thumbMatch[1];
    if (!trailer) {
      var legacySrc = trailerSrcIn(previewMatch[1]);
      if (/^https?:\/\/[^\"]+\.(?:mp4|m3u8)/i.test(legacySrc)) {
        trailer = legacySrc;
      }
    }
  }
  if (!trailer) {
    // 容器外嘅 video/source 直鏈都認（舊格式後備，
    // 單雙引號／protocol-relative 都得，只認 mp4/m3u8
    // 唔亂捉其他 video）。
    var anyTagRe = /<(?:video|source)\b[^>]*>/gi;
    var anyTag;
    while ((anyTag = anyTagRe.exec(html)) !== null) {
      var anySrc = normalizeTrailerSrc(
        attrOf(anyTag[0], "src") || attrOf(anyTag[0], "data-src"));
      if (/^https?:\/\/[^\"]+\.(?:mp4|m3u8)/i.test(anySrc)) {
        trailer = anySrc;
        break;
      }
    }
  }
  if (!trailer) {
    // fix21：player 初始化 script 可能喺容器外（頁尾），
    // playlist URL 喺 script/JSON 原文。全頁掃 .m3u8／
    // preview_videos 直鏈（詳情頁只有預告片 player 會出
    // 呢類 URL）；.ts 分段唔抽、唔估 playlist。
    trailer = streamUrlIn(html);
  }
  // 劇照：samples/<xx>/<vid>_<l|s>_<n>.jpg。版式要寬容：
  // 用戶實測 10 套有 8 套冇劇照，解析唔可以只認一種形態——
  // href 大圖 _l_、img 縮圖 _s_（懶載入 data-src/srcset 都
  // 係同一 URL 字串）、相對路徑、其他 jdbstatic 子域、
  // jpeg/png/webp、帶 query 全部認，統一正規化做
  // https://c0.jdbstatic.com/samples/..._l_<n>.jpg 大圖，
  // 按 n 去重排序。預告片正確識別靠 preview-video-container
  // 標記，唔好假設第一張係預告片：實測 SDHS-061 _l_0 係
  // 800x564 真劇照、ZN3EA _l_0 800x450，V4AE33 _l_0 先係
  // 147x200 直版海報；網頁 gallery 第一格係預告片（封面
  // 縮圖＋「預告片」標籤），之後 tile-item 先係劇照 1..N。
  // 所以劇照照出 _l_0，只剔同 previewThumb 相同嗰張。
  // fix15 用戶截圖：第一張劇照仍係預告片封面（同詳情封面
  // 重複）。根因係 previewThumb 只認 poster／舊 container
  // img，容器形態唔同嗰陣攞唔到縮圖，samples _s_0（預告片
  // 格縮圖）就俾劇照 regex 收咗、正規化做 _l_0 出第一張；
  // 而且 previewThumb 係 _s_ 形態時同 _l_ 形態逐字比較
  // 永遠唔相等。修法三重（唔盲刪第一張）：
  // 1) 預告片容器附近窗口入面嘅 img/poster 全部當預告片
  //    縮圖，正規化（_s_->_l_）後剔走對應劇照；
  // 2) 真劇照只收 a.tile-item（見下），預告片格縮圖唔入；
  //    冇 tile-item 時靠縮圖集合剔走預告片封面；
  // 3) 同詳情封面逐字相同嘅圖唔入劇照。
  var previewTileAt = -1;
  if (previewTileIndex >= 0) previewTileAt = previewTileIndex;
  else if (previewBoxAt >= 0) previewTileAt = previewBoxAt;
  else if (previewVideoMatch) previewTileAt = previewVideoMatch.index;
  else if (previewMatch) previewTileAt = previewMatch.index;
  else {
    var signinPreview =
      /<[^>]*data-auth-open="signin"[^>]*>[\s\S]{0,200}?(?:預告片|预告片)/i
        .exec(html) ||
      /(?:預告片|预告片)[\s\S]{0,200}?data-auth-open="signin"/i.exec(html);
    if (signinPreview) previewTileAt = signinPreview.index;
  }
  var hasPreviewTile = previewTileAt >= 0 || !!trailerEndpoint || !!trailer;
  var canonicalSample = function (url) {
    var m = /(samples\/[A-Za-z0-9_-]+\/[A-Za-z0-9_-]+)_[ls]_(\d+)\./
      .exec(str(url));
    return m ? m[1] + "_l_" + Number(m[2]) + ".jpg" : str(url);
  };
  var previewThumbSet = {};
  if (previewThumb) previewThumbSet[canonicalSample(previewThumb)] = true;
  if (previewTileAt >= 0) {
    // 窗口唔可以伸入之後嘅 tile-item 真劇照區，否則
    // _l_0 真劇照會俾當預告片縮圖剔走。
    var tileAt = html.indexOf("tile-item", previewTileAt);
    var windowEnd = previewTileAt + 1600;
    if (tileAt > previewTileAt && tileAt < windowEnd) windowEnd = tileAt;
    var windowHtml = html.slice(
      Math.max(0, previewTileAt - 600), windowEnd);
    var thumbRe = /(?:src|data-src|poster)="([^"]+)"/gi;
    var thumbHit;
    while ((thumbHit = thumbRe.exec(windowHtml)) !== null) {
      // 窗口可能包含之後嘅真劇照 tile，只認 _0／covers
      // 形態嘅預告片縮圖，唔好將 _1、_2 真劇照一齊剔走。
      if (/samples\//.test(thumbHit[1]) &&
          !/_[ls]_0\./.test(thumbHit[1])) continue;
      previewThumbSet[canonicalSample(thumbHit[1])] = true;
      if (!previewThumb && /jdbstatic\.com\/(?:samples|covers)\//.test(thumbHit[1])) {
        previewThumb = thumbHit[1];
      }
    }
  }
  var coverUrl = cover ? cover[1] : "";
  // fix15 精確分流：gallery 真劇照係 a.tile-item 連結，
  // 預告片格唔係 tile-item。頁面有 tile-item 劇照時只收
  // tile-item 入面嘅 samples，預告片縮圖（samples _s_0／
  // covers）自然唔入劇照；冇 tile-item 先跌返全頁 regex
  // ＋預告片縮圖剔除。咁有預告片又 _l_0 係真劇照嘅作品
  // （tile-item _l_0）唔會俾盲刪。
  var tileStillHtml = "";
  var tileRe = /<a\b[^>]*class="[^"]*tile-item[^"]*"[^>]*>[\s\S]*?<\/a>/gi;
  var tileHit;
  while ((tileHit = tileRe.exec(html)) !== null) {
    // fix16：預告片格就算帶 tile-item class 都唔入劇照
    // （登入 href="#preview-video-box"、未登入
    // href="/login"），第一格封面唔可以當劇照出。
    var tileTag = tileHit[0].slice(0, tileHit[0].indexOf(">") + 1);
    var tileHref = attrOf(tileTag, "href");
    if (tileHref === "#preview-video-box" ||
        /\/login(?:[?#]|$)/.test(tileHref) ||
        /data-auth-open="signin"/.test(tileTag) ||
        /preview/.test(attrOf(tileTag, "class")) ||
        /(?:預告片|预告片)/.test(tileHit[0])) {
      continue;
    }
    if (/jdbstatic\.com\/samples\//.test(tileHit[0])) {
      tileStillHtml += tileHit[0];
    }
  }
  var stillSourceHtml = tileStillHtml || html;
  var stillByN = {};
  var stillRe =
    /(?:https?:)?\/\/[A-Za-z0-9.-]*jdbstatic\.com\/(samples\/[A-Za-z0-9_-]+\/[A-Za-z0-9_-]+)_[ls]_(\d+)\.(?:jpg|jpeg|png|webp)(?:\?[^"\s]*)?|(samples\/[A-Za-z0-9_-]+\/[A-Za-z0-9_-]+)_[ls]_(\d+)\.(?:jpg|jpeg|png|webp)(?:\?[^"\s]*)?/g;
  var still;
  while ((still = stillRe.exec(stillSourceHtml)) !== null) {
    var base = still[1] || still[3];
    var n = Number(still[2] || still[4]);
    var url = "https://c0.jdbstatic.com/" + base + "_l_" + n + ".jpg";
    if (previewThumbSet[canonicalSample(url)]) continue;
    if (coverUrl && url === coverUrl) continue;
    if (!stillByN[n]) stillByN[n] = url;
  }
  var stills = Object.keys(stillByN)
    .map(function (key) { return { n: Number(key), url: stillByN[key] }; })
    .sort(function (a, b) { return a.n - b.n; });
  return {
    title: titleMatch ? textOf(titleMatch[2]) : "",
    cover: cover ? cover[1] : "",
    fields: fields,
    genres: genres,
    cast: cast,
    trailer: trailer,
    trailerEndpoint: trailerEndpoint,
    // fix18 診斷欄位（只記分類，唔記 URL／cookie）：
    // 頁面登入狀態、預告片格形態、有冇預告片容器、
    // 直鏈來源（page＝頁面內嵌、endpoint＝後備請求）。
    authState: dbPageAuthState(html),
    previewTile: previewTileKind,
    previewBox: previewBoxAt >= 0,
    trailerSource: trailer ? "page" : trailerEndpoint ? "endpoint" : "none",
    previewThumb: previewThumb,
    csrf: csrfMatch ? csrfMatch[1] : "",
    images: stills.map(function (row) { return row.url; })
  };
}

// fix16：endpoint 只係後備——真實登入頁直鏈已喺
// #preview-video-box 抽到，parsed.trailer 有值就直接回、
// 零額外請求。只有容器冇直鏈但元素明確帶 data-url
// （舊版式）先 GET 嗰個 endpoint，帶頁面 CSRF token
// 同 same-origin session cookie，回 JSON {url} 簽名 HLS。
// 匿名登入牆頁面冇 endpoint，呢度直接回空；endpoint 回
// 401/403/非 JSON 一律回空唔出死掣，跌返 DMM 後備探測。
function resolveDbTrailer(parsed, videoId) {
  if (!parsed) return "";
  if (parsed.trailer) return parsed.trailer;
  var endpoint = str(parsed.trailerEndpoint).trim();
  if (!endpoint) return "";
  try {
    var base = dbLastSession.base || "https://javdb.com";
    var url = /^https?:\/\//i.test(endpoint)
      ? endpoint
      : base + (endpoint.charAt(0) === "/" ? endpoint : "/" + endpoint);
    // endpoint 必須係 JavDB 自家域名，唔跟去外站。
    if (!/^https:\/\/(?:javdb\.com|javdb581\.com|javdb582\.com)\//i
        .test(url)) {
      return "";
    }
    var headers = {
      "User-Agent": USER_AGENT,
      "Accept-Language": "zh-TW,zh;q=0.9",
      Accept: "application/json",
      // 網頁 JS fetch 係 XHR：帶返 X-Requested-With，站方
      // 按 XHR 判斷回 JSON 嗰陣唔好回 HTML 登入頁。
      "X-Requested-With": "XMLHttpRequest",
      Referer: base + "/v/" + videoId
    };
    if (parsed.csrf) headers["X-CSRF-Token"] = parsed.csrf;
    // 登入 cookie＋詳情頁 session cookie 合併（session 較新
    // 覆蓋同名）：預告片 endpoint 要登入狀態先回直鏈。
    var auth = dbLoadAuth();
    // 詳情請求帶咗登入 cookie 時，頁面 session 係輪換後
    // 新值、優先；詳情係匿名攞嘅話，頁面 session 係匿名
    // session，唔可以覆蓋登入 cookie（fix15）。
    var loginCookie =
      auth && auth.cookie && !auth.expired ? auth.cookie : "";
    // 登入 cookie 同名優先，頁面 session 只補新 cookie：
    // 頁面 Set-Cookie 可能係降級 session，唔可以蓋走登入。
    var cookieHeader = dbMergeCookies(dbLastSession.cookie, loginCookie);
    if (cookieHeader) headers.Cookie = cookieHeader;
    if (auth && auth.cookie && auth.ua) headers["User-Agent"] = auth.ua;
    var res = host.fetch({
      url: url,
      headers: headers,
      timeoutMs: 8000,
      limit: 256 * 1024,
      anyStatus: true
    });
    if (Number(res && res.status) !== 200) {
      // 可診斷但唔出死掣：只記狀態碼分類，唔記 cookie／
      // 簽名 URL。登入後仍 401/403 多數係登入狀態未生效
      // 或者站方限制，唔誤報找不到作品。
      if (host.log) {
        host.log("javdb preview endpoint status " +
          Number(res && res.status) + " loggedIn=" + dbLoggedIn());
      }
      return "";
    }
    var stream = "";
    try {
      var data = JSON.parse(str(res.body));
      var nested = data && data.data;
      stream = str(
        data && (data.url || data.preview_url || data.previewUrl ||
          data.stream_url || data.streamUrl || data.video_url ||
          data.videoUrl || data.src || data.hls || data.hls_url ||
          data.hlsUrl || data.playlist || data.m3u8 ||
          (nested && (nested.url || nested.preview_url ||
            nested.stream_url || nested.src || nested.hls ||
            nested.hls_url || nested.playlist)))
      );
    } catch (parseError) {
      // 非 JSON 回應（純文字 URL／HTML source）後備抽直鏈。
      var plain = /https:\/\/[^\s"'<>]+\.(?:mp4|m3u8)(?:\?[^\s"'<>]*)?/i
        .exec(str(res.body).replace(/\\\//g, "/"));
      stream = plain ? plain[0] : "";
    }
    stream = stream.replace(/\\\//g, "/").replace(/&amp;/g, "&");
    if (/^https:\/\/[^\s"]+\.(?:mp4|m3u8)(?:\?[^\s"]*)?$/i.test(stream)) {
      return stream;
    }
    // fix21：JavDB 自存 HLS host 唔係 jdbstatic（實證
    // h1.hnhr01.com/preview_videos/...），playlist 冇副檔
    // 名嗰陣認 preview_videos 路徑（唔認 .ts 分段）。
    if (/^https:\/\/[^\s"]+\/preview_videos\/[^\s"]*$/i.test(stream) &&
        !/\.ts(?:\?|$)/i.test(stream)) {
      return stream;
    }
    // 簽名直鏈可能冇副檔名：只認 JavDB 自家 CDN 嘅
    // preview 路徑，唔跟去外站。
    if (/^https:\/\/[A-Za-z0-9.-]*jdbstatic\.com\/[^\s"]*preview/i
        .test(stream)) {
      return stream;
    }
    if (host.log) host.log("javdb preview endpoint no stream url");
    return "";
  } catch (error) {
    if (host.log) host.log("javdb preview endpoint failed");
    return "";
  }
}

// 系列／片商索引解析：/series/<id>、/makers/<id> 連結（名帶
// 作品數括號原樣保留）；uncensored／western 入口要登入/唔要，剔走。
function parseDBIndex(html, kind) {
  var items = [];
  var seen = {};
  var base = kind === "series" ? "series" : "makers";
  var re = new RegExp('href="/' + base + '/([A-Za-z0-9]+)(?:\\?[^"]*)?"[^>]*>([\\s\\S]*?)</a>', "g");
  var match;
  while ((match = re.exec(html)) !== null) {
    var id = match[1];
    if (id === "uncensored" || id === "western" || seen[id]) continue;
    var name = textOf(match[2]);
    if (!name) continue;
    seen[id] = true;
    var sourceId = kind + ":db-" + id;
    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: name,
      name: name,
      cover: "",
      onlineDate: "",
      tags: [],
      remark: sourceId,
      description: "",
      desc: "",
      intro: "",
      folder: true
    });
  }
  return items;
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

// ---------- 官網直鏈（fix11）：封面/劇照/預告片 ----------
// JavDB 劇照 host 係 c0.jdbstatic.com（JavDB 自家 CDN，帶水印、
// 連打觸發限流），唔係官網 CDN。fix11 改官網優先：
// 有碼 DMM/FANZA：劇照 pics.dmm.co.jp/digital/video/<cid>/
// <cid>jp-<n>.jpg（海外可載、無水印、唔經 JavDB）；cid 由番號
// 構造候選逐個 HEAD 驗證——pics.dmm 對不存在嘅圖都回 200＋
// 2732 bytes placeholder，必須驗 Content-Length >10000 先算真
// 圖（實測 2026-12-15：START-690 cid=1start00690 劇照 20 張、
// SDHS-061 cid=1sdhs00061 5 張、SSIS-497 10 張）。預告片經
// DMM 官網公開 GraphQL（api.video.dmm.co.jp，網頁版用，唔係
// App 簽名）以 cid 查 sampleMovie.mp4Url（tencc3001 簽名鏈）
// 同 sampleImages 清單；但 DMM 預告片係日本地區限制，海外
// 403——所以出掣前 range GET 探測，用戶網絡播到先出「預告片」
// 掣，403 就唔出死掣並記低 10 分鐘唔重探（避免連續 403 觸發
// 核心 limiter backoff）。GraphQL 查唔到（非 PPV 上架，如
// Prestige/MGS 系）就構造 cc3001 litevideo 直鏈同樣探測。
// 無碼日期型番號：同番號唔同製作商係唔同作品（實測
// 121026_001 係一本道，Caribbeancom 同番號係另一部），必須
// 按詳情製作商分流，唔知製作商唔估、跌返現有來源，錯圖寧願
// placeholder。Caribbeancom：封面 moviepages/<date>-<seq>/
// images/l_l.jpg、劇照 images/l/<nnn>.jpg、樣片
// smovie.caribbeancom.com/sample/movies/<code>/1080p.mp4
// （海外 range 206 實測）。一本道：封面 moviepages/<code>/
// images/str.jpg、樣片 smovie.1pondo.tv/sample/movies/<code>/
// 1080p.mp4（206 實測）；劇照構造未核實，唔估，跌返現有。
// 官網全部失敗先保留 JavDB/JavBus 圖（後備，唔係主源）。
// fix12 排序按命中率（同 Go 封面層一致）：1 前綴同
// 無前綴最常見，118 三位係部分舊番。
var DMM_CID_TEMPLATES = [
  ["1", 5], ["", 5], ["118", 3], ["55", 5], ["300", 5],
  ["13", 5], ["84", 5], ["107", 5], ["433", 5],
  ["", 3], ["1", 3], ["118", 5]
];
// 已知片商 prefix template（同 Go 封面層一致）：
// S1 系無前綴、Prestige 系 118 五位，少探測幾次。
var DMM_STATIC_PREFIX = {
  ssis: 1, sone: 1, ofje: 1, ssni: 1,
  abw: 11, abf: 11, abs: 11, abp: 11, mvg: 1
};
var dmmCidCache = {};       // 番號 -> cid（"" = 查過冇）
var dmmPrefixTemplate = {}; // 前綴 -> 命中 template index
var trailerGeoUntil = 0;    // DMM 預告片地區限制冷卻
var dmmDownUntil = 0;       // fix12：DMM 網絡唔通冷卻，期間唔探測直接後備
var dmmCidNegativeAt = {};  // 番號 -> 查唔到嘅時間（負快取 10 分鐘過期）

function probeOfficial(url, method, extraHeaders) {
  try {
    var headers = { "User-Agent": USER_AGENT };
    if (extraHeaders) {
      for (var key in extraHeaders) headers[key] = extraHeaders[key];
    }
    var res = host.fetch({
      method: method || "HEAD",
      url: url,
      headers: headers,
      timeoutMs: 2500,
      limit: 8192,
      anyStatus: true
    });
    var length = 0;
    var responseHeaders = (res && res.headers) || {};
    for (var name in responseHeaders) {
      if (name.toLowerCase() === "content-length") {
        var values = responseHeaders[name];
        length = Number(Array.isArray(values) ? values[0] : values) || 0;
      }
      if (name.toLowerCase() === "content-range") {
        var rangeValues = responseHeaders[name];
        var range = str(Array.isArray(rangeValues) ? rangeValues[0] : rangeValues);
        var total = /\/(\d+)\s*$/.exec(range);
        if (total) length = Number(total[1]) || length;
      }
    }
    return { status: Number(res && res.status) || 0, length: length, body: str(res && res.body) };
  } catch (error) {
    return { status: 0, length: 0, body: "" };
  }
}

function dmmCidCandidates(code) {
  var match = /^([A-Za-z]+)-?(\d+)([A-Za-z]*)$/.exec(str(code).trim());
  if (!match) return null;
  var prefix = match[1].toLowerCase();
  var num = Number(match[2]);
  var suffix = match[3].toLowerCase();
  var order = DMM_CID_TEMPLATES.map(function (_, index) { return index; });
  var learned = dmmPrefixTemplate[prefix];
  if (learned === undefined) learned = DMM_STATIC_PREFIX[prefix];
  if (learned !== undefined) {
    order = [learned].concat(order.filter(function (i) { return i !== learned; }));
  }
  var seen = {};
  var candidates = [];
  order.forEach(function (index) {
    var template = DMM_CID_TEMPLATES[index];
    var digits = String(num);
    while (digits.length < template[1]) digits = "0" + digits;
    var cid = template[0] + prefix + digits + suffix;
    if (!seen[cid]) {
      seen[cid] = true;
      candidates.push({ cid: cid, template: index, prefix: prefix });
    }
  });
  return candidates;
}

function dmmStillUrl(cid, n) {
  return "https://pics.dmm.co.jp/digital/video/" + cid + "/" + cid + "jp-" + n + ".jpg";
}

// 探測劇照張數：jp-<n> 連續編號，placeholder/404 即尾。
// 指數＋二分，約 5 次 HEAD，唔逐張查拖慢詳情。
function dmmStillCount(cid) {
  var exists = function (n) {
    var probe = probeOfficial(dmmStillUrl(cid, n));
    if (probe.status === 0) dmmDownUntil = Date.now() + 5 * 60 * 1000;
    return probe.status === 200 && probe.length > 10000;
  };
  if (!exists(1)) return 0;
  var lo = 1;
  var hi = 2;
  while (hi <= 24 && exists(hi)) {
    lo = hi;
    hi *= 2;
  }
  if (hi > 24) hi = 25;
  while (lo + 1 < hi) {
    var mid = Math.floor((lo + hi) / 2);
    if (exists(mid)) lo = mid;
    else hi = mid;
  }
  return lo;
}

function dmmGraphQLMedia(cid) {
  try {
    var query = '{ legacySearchPPV(limit: 5, queryWord: "' + cid +
      '", sort: RELEASE_DATE) { result { contents { id ' +
      'sampleMovie { mp4Url } sampleImages { largeUrl } } } } }';
    var res = host.fetch({
      method: "POST",
      url: "https://api.video.dmm.co.jp/graphql",
      headers: {
        "User-Agent": USER_AGENT,
        "Content-Type": "application/json",
        Origin: "https://video.dmm.co.jp",
        Referer: "https://video.dmm.co.jp/"
      },
      body: JSON.stringify({ query: query }),
      timeoutMs: 4000,
      limit: 256 * 1024,
      anyStatus: true
    });
    if (Number(res && res.status) !== 200) return null;
    var data = JSON.parse(str(res.body));
    var contents = data && data.data && data.data.legacySearchPPV &&
      data.data.legacySearchPPV.result &&
      data.data.legacySearchPPV.result.contents;
    if (!Array.isArray(contents)) return null;
    for (var i = 0; i < contents.length; i++) {
      if (contents[i] && contents[i].id === cid) return contents[i];
    }
    return null;
  } catch (error) {
    return null;
  }
}

// 預告片探測：range GET 頭 1KB，200/206 先出掣。403 多數係
// DMM 地區限制，記低冷卻唔好每部詳情都重探撞 limiter。
function probeTrailer(url) {
  if (!url) return "";
  if (Date.now() < trailerGeoUntil &&
      /dmm\.co\.jp/.test(url)) return "";
  var probe = probeOfficial(url, "GET", { Range: "bytes=0-1023" });
  if (probe.status === 200 || probe.status === 206) return url;
  if (probe.status === 403 && /dmm\.co\.jp/.test(url)) {
    trailerGeoUntil = Date.now() + 10 * 60 * 1000;
  }
  return "";
}

function officialCensoredMedia(code, skipTrailer) {
  // fix12：DMM 唔通冷卻期間唔探測，詳情即刻跌返後備
  // 圖，唔好逐部燒 10 個 6 秒探測（fix11 真機水印＋
  // 慢嘅主因之一）。封面層仲有第二重改寫機會。
  if (Date.now() < dmmDownUntil) return null;
  var candidates = dmmCidCandidates(code);
  if (!candidates) return null;
  var cacheKey = str(code).toUpperCase();
  var cid = dmmCidCache[cacheKey];
  if (cid === "" &&
      Date.now() - (dmmCidNegativeAt[cacheKey] || 0) > 10 * 60 * 1000) {
    cid = undefined; // 負快取過期，俾多次機會
  }
  if (cid === undefined) {
    cid = "";
    for (var i = 0; i < candidates.length; i++) {
      var probe = probeOfficial(dmmStillUrl(candidates[i].cid, 1));
      if (probe.status === 200 && probe.length > 10000) {
        cid = candidates[i].cid;
        dmmPrefixTemplate[candidates[i].prefix] = candidates[i].template;
        break;
      }
      if (probe.status === 0 || probe.status === 403 ||
          probe.status === 429) {
        // 網絡失敗／逾時／限流：其餘候選唔使試，記低
        // 冷卻，亦唔好將呢部記死做冇官網。封面層劇照
        // 改寫係第二重機會。
        dmmDownUntil = Date.now() +
          (probe.status === 0 ? 5 : 15) * 60 * 1000;
        return null;
      }
    }
    dmmCidCache[cacheKey] = cid;
    if (!cid) dmmCidNegativeAt[cacheKey] = Date.now();
  }
  if (!cid) return null;
  var images = [];
  var trailer = "";
  var media = dmmGraphQLMedia(cid);
  if (media) {
    var sampleImages = Array.isArray(media.sampleImages) ? media.sampleImages : [];
    sampleImages.forEach(function (row) {
      var url = row && str(row.largeUrl);
      // GraphQL 回 awsimgsrc.dmm.co.jp/pics_dig/...，同
      // pics.dmm.co.jp 同一張圖；統一用 pics 直鏈。
      var match = /\/digital\/video\/([^/]+)\/([^/]+jp-\d+\.jpg)/.exec(url);
      if (match && match[1] === cid) {
        images.push("https://pics.dmm.co.jp/digital/video/" + cid + "/" + match[2]);
      }
    });
    if (!skipTrailer && media.sampleMovie && media.sampleMovie.mp4Url) {
      trailer = probeTrailer(str(media.sampleMovie.mp4Url));
    }
  }
  if (images.length === 0) {
    var count = dmmStillCount(cid);
    for (var n = 1; n <= count; n++) images.push(dmmStillUrl(cid, n));
  }
  if (!trailer && !media && !skipTrailer) {
    var lite = "https://cc3001.dmm.co.jp/litevideo/freepv/" +
      cid.charAt(0) + "/" + cid.slice(0, 3) + "/" + cid + "/" +
      cid + "_mhb_w.mp4";
    trailer = probeTrailer(lite);
  }
  if (images.length === 0 && !trailer) return null;
  return { images: images, trailer: trailer, cover: "" };
}

function officialUncensoredMedia(code, studio) {
  // fix13：Caribbeancom 番號係 hyphen（121026-001）、
  // 一本道／pacopacomama 底線三位、10musume 底線兩位
  // （121026_01）；舊版只認底線三位，Caribbeancom 同
  // 10musume 官網封面／劇照／樣片永遠唔會生效。
  var match = /^(\d{6})[_-](\d{2,3})$/.exec(str(code).trim());
  if (!match) return null;
  var name = str(studio);
  if (/カリビアンコム|加勒比|Caribbean/i.test(name)) {
    var cc = match[1] + "-" + match[2];
    var base = "https://www.caribbeancom.com/moviepages/" + cc;
    var coverProbe = probeOfficial(base + "/images/l_l.jpg");
    var images = [];
    for (var n = 1; n <= 12; n++) {
      var digits = String(n);
      while (digits.length < 3) digits = "0" + digits;
      var still = base + "/images/l/" + digits + ".jpg";
      var probe = probeOfficial(still);
      if (probe.status === 200 && probe.length > 10000) images.push(still);
      else break; // 404/placeholder 即尾；網絡失敗亦唔逐張燒
    }
    var trailer = probeTrailer(
      "https://smovie.caribbeancom.com/sample/movies/" + cc + "/1080p.mp4");
    if (coverProbe.status !== 200 && images.length === 0 && !trailer) return null;
    return {
      cover: coverProbe.status === 200 && coverProbe.length > 10000
        ? base + "/images/l_l.jpg" : "",
      images: images,
      trailer: trailer
    };
  }
  if (/天然むすめ|10musume|10娘/i.test(name)) {
    var musume = match[1] + "_" + match[2];
    var musumeCover =
      "https://www.10musume.com/moviepages/" + musume + "/images/str.jpg";
    var musumeProbe = probeOfficial(musumeCover);
    var musumeTrailer = probeTrailer(
      "https://smovie.10musume.com/sample/movies/" + musume + "/1080p.mp4");
    if (musumeProbe.status !== 200 && !musumeTrailer) return null;
    return {
      // 10musume 劇照構造未核實，唔估；images 空交返現有後備。
      cover: musumeProbe.status === 200 ? musumeCover : "",
      images: [],
      trailer: musumeTrailer
    };
  }
  if (/パコパコママ|pacopacomama/i.test(name)) {
    var paco = match[1] + "_" + match[2];
    var pacoCover =
      "https://www.pacopacomama.com/moviepages/" + paco + "/images/str.jpg";
    var pacoProbe = probeOfficial(pacoCover);
    var pacoTrailer = probeTrailer(
      "https://smovie.pacopacomama.com/sample/movies/" + paco + "/1080p.mp4");
    if (pacoProbe.status !== 200 && !pacoTrailer) return null;
    return {
      cover: pacoProbe.status === 200 ? pacoCover : "",
      images: [],
      trailer: pacoTrailer
    };
  }
  if (/一本道|1pondo/i.test(name)) {
    var pondo = match[1] + "_" + match[2];
    var cover = "https://www.1pondo.tv/moviepages/" + pondo + "/images/str.jpg";
    var pondoProbe = probeOfficial(cover);
    var pondoTrailer = probeTrailer(
      "https://smovie.1pondo.tv/sample/movies/" + pondo + "/1080p.mp4");
    if (pondoProbe.status !== 200 && !pondoTrailer) return null;
    return {
      // 一本道劇照構造未核實，唔估；images 空交返現有後備。
      cover: pondoProbe.status === 200 ? cover : "",
      images: [],
      trailer: pondoTrailer
    };
  }
  return null;
}

function applyOfficialMedia(sid, parsed) {
  try {
    var code = parsed.fields && parsed.fields.code
      ? parsed.fields.code.value : sid;
    var studio = parsed.fields && parsed.fields.studio
      ? parsed.fields.studio.value : "";
    var isDateCode = /^\d{6}[_-]\d{2,3}$/.test(str(code).trim());
    var official = isDateCode
      ? officialUncensoredMedia(code, studio)
      : officialCensoredMedia(code, !!parsed.trailer);
    if (!official) return;
    if (official.cover) parsed.cover = official.cover;
    if (official.images && official.images.length > 0) {
      parsed.images = official.images;
    }
    // fix13 預告片優先序：有碼 JavDB 自存預告片優先（海外
    // 播到），DMM 官網只做後備；無碼樣片維持現狀官網優先。
    if (official.trailer && (isDateCode || !parsed.trailer)) {
      parsed.trailer = official.trailer;
      parsed.trailerSource = "official";
    }
  } catch (error) {
    // 官網探測失敗靜默跌返現有來源，唔阻詳情。
  }
}

// ---------- 自家中間層 API（fix18，用戶批准） ----------
// App 先行自家 API（sync.happyav.eu.org/javdb/*，經現有
// Cloudflare Tunnel 去第一部機 sync server，再經 SSH
// 隧道去第二部機中間層，鏡像 581/582 上游）：伺服器代攞
// JavDB/JavBus 網頁版、解析、快取（匿名共用、登入按帳號
// 分開），登入 cookie 加密存伺服器綁 Hopeapp 同步帳號。
// API 唔通／回錯／未贊助一律跌返上面直連邏輯，唔成版死。
// 中間層自己跑同一份 main.js 時 host.isMiddleware=true，
// apiCall 直接停用，唔會遞迴打返自己。token 由 Dart 經
// account("setApiToken") 交入本機 state（只存本機、唔同步），
// 係第一方內建源先有呢條路，用戶模組攞唔到。
function apiLoad() {
  if (host.isMiddleware) return null;
  try {
    var raw = host.loadState ? host.loadState("api") : "";
    var data = raw ? JSON.parse(raw) : null;
    if (data && str(data.token).trim() && str(data.serverUrl).trim()) {
      return {
        token: str(data.token).trim(),
        serverUrl: str(data.serverUrl).trim().replace(/\/+$/, "")
      };
    }
  } catch (error) {}
  return null;
}

function apiCall(path, body) {
  var api = apiLoad();
  if (!api) return null;
  var res = host.fetch({
    method: "POST",
    url: api.serverUrl + path,
    headers: {
      "Content-Type": "application/json",
      Authorization: "Bearer " + api.token,
      "User-Agent": USER_AGENT
    },
    body: JSON.stringify(body || {}),
    timeoutMs: 30000,
    limit: 4 * 1024 * 1024,
    anyStatus: true
  });
  var data = null;
  try { data = JSON.parse(str(res && res.body)); } catch (error) {}
  if (!res || Number(res.status) !== 200 || !data || data.error) {
    var failure = new Error(
      "javdb api " + Number(res && res.status) +
      (data && data.error ? ": " + str(data.error) : ""));
    failure.apiStatus = Number(res && res.status) || 0;
    failure.apiError = data && data.error ? str(data.error) : "";
    throw failure;
  }
  return data;
}

function catalogPage(page, category) {
  if (avIsAvbaseMode()) {
    var avPage = avCatalogPage(page, category);
    if (avPage) return avPage;
    // avbase 唔支援嘅分類跌返 JavDB 版（保留 fallback）。
  }
  try {
    var data = apiCall("/javdb/catalog", {
      page: page > 0 ? Math.floor(page) : 1,
      category: str(category)
    });
    if (data && Array.isArray(data.items)) {
      // 登入專屬分類 API 回空（伺服器出口限制／未登入）唔好
      // 當真空列表：跌返直連用本機 cookie 再試。
      if (data.items.length === 0 && dbLoginRequiredCategory(category)) {
        throw new Error("javdb api empty login category");
      }
      // fix21：API 回滿頁但 hasMore false（中間層舊版／
      // 分頁連結認唔到）唔可以令列表得一頁，滿頁照出
      // 下一頁；searchstar 單頁分類除外。
      return {
        items: data.items,
        hasMore: data.hasMore === true ||
          (!/^searchstar:/.test(str(category)) &&
            !/^rank:(daily|weekly|monthly|fanza|(uncensored|fc2)-(daily|weekly|monthly))$/
              .test(str(category).split("|")[0]) &&
            dbFullPage(data.items))
      };
    }
  } catch (error) {
    // 跌返直連（API 唔通唔成版死）。
  }
  return catalogPageDirect(page, category);
}

function search(page, query) {
  if (avIsAvbaseMode()) return avSearch(page, query);
  try {
    var data = apiCall("/javdb/search", {
      page: page > 0 ? Math.floor(page) : 1,
      query: str(query)
    });
    if (data && Array.isArray(data.items) &&
        (data.items.length > 0 || page > 1)) {
      return {
        items: data.items,
        hasMore: data.hasMore === true || dbFullPage(data.items)
      };
    }
    if (data && Array.isArray(data.items) && !str(query).trim()) {
      return { items: [], hasMore: false };
    }
  } catch (error) {}
  return searchDirect(page, query);
}

// fix20 診斷 token 讀寫小工具（分類字串，唔含內容）。
function diagField(diagnostic, key) {
  var parts = str(diagnostic).split(";");
  for (var i = 0; i < parts.length; i++) {
    var at = parts[i].indexOf("=");
    if (at > 0 && parts[i].slice(0, at) === key) {
      return parts[i].slice(at + 1);
    }
  }
  return "";
}
function diagWith(diagnostic, key, value) {
  var parts = str(diagnostic).split(";").filter(function (part) {
    return part && part.indexOf(key + "=") !== 0;
  });
  parts.push(key + "=" + value);
  return parts.join(";");
}

function detail(sourceId) {
  var sidText = str(sourceId).trim();
  if (/^actress:av-/.test(sidText) || sidText.indexOf("|av:") >= 0) {
    return avDetail(sidText);
  }
  if (avIsAvbaseMode() && sidText &&
      sidText.indexOf("actress:") !== 0 &&
      sidText.indexOf("|v:") < 0) {
    try {
      return avDetail(sidText);
    } catch (error) {
      // avbase 搵唔到先跌返 JavDB 版詳情（保留 fallback）；
      // 限流／網絡錯誤照拋，唔靜默換源扮 avbase 成功。
      if (!error || error.avbaseKind !== "missing") throw error;
    }
  }
  // fix20 搬機（取代上一輪 fix20 直連優先）：中間層搬去
  // Oracle 第二部機經鏡像 581/582 代攞（主域喺嗰邊 451
  // 地區封鎖、鏡像 200），伺服器出口唔再受限，詳情改返
  // 自家 API 優先——登入 cookie 加密存伺服器、鏡像認到
  // 就出登入版預告片，唔使靠 App 直連帶 cookie（真機
  // 直連回匿名版係 fix19 診斷實證）。API 唔通／回錯先
  // 跌返直連；API 詳情冇（播到嘅）預告片先直連補，
  // API 官網後備直鏈要本機網絡探測播到先出掣，播唔到
  // 清走唔出死掣（DMM 日本地區限制真機實證）。
  var apiDetail = null;
  var apiMeta = null;
  try {
    var data = apiCall("/javdb/detail", { sourceId: str(sourceId) });
    if (data && data.drama && typeof data.drama === "object") {
      apiDetail = data;
      apiMeta = data.apiMeta || null;
    }
  } catch (error) {}
  if (!apiDetail) {
    // API 唔通／回錯：跌返直連，診斷標明數據通道係直連
    // （唔好俾用戶以為係 API 版）。直連錯誤原樣 throw，
    // 登入過期／限流分明，唔吞成未知錯誤。
    var fallback = detailDirect(sourceId);
    if (fallback && fallback.drama) {
      fallback.drama.diagnostic = diagWith(
        fallback.drama.diagnostic, "api", "direct");
    }
    return fallback;
  }
  var drama = apiDetail.drama;
  var apiTag = apiMeta && apiMeta.geoBlocked ? "geo" : "ok";
  var apiTrailerKind = diagField(drama.diagnostic, "trailer");
  // API 官網後備直鏈：伺服器網絡探測過先出，唔等於用戶
  // 本機網絡播到（DMM 日本地區限制真機實證播唔到）。
  // 本機再探測一次，播唔到就清走唔出死掣，落去直連補。
  if (drama.trailerUrl && apiTrailerKind === "official" &&
      !probeTrailer(drama.trailerUrl)) {
    drama.trailerUrl = "";
    drama.diagnostic = diagWith(drama.diagnostic, "trailer", "none");
    apiTrailerKind = "none";
  }
  if (drama.trailerUrl) {
    // API 有 JavDB 預告片（伺服器登入版行得通）或者官網
    // 直鏈本機探測播到：用 API 版，唔再打直連（快啲、
    // 唔觸發限流）；診斷 attempts 係伺服器逐域名結果。
    drama.diagnostic = diagWith(drama.diagnostic, "api", apiTag);
    return {
      drama: drama,
      cast: Array.isArray(apiDetail.cast) ? apiDetail.cast : [],
      chapters: []
    };
  }
  // API 詳情冇（播到嘅）預告片：直連補預告片／劇照，
  // 欄位保留 API 版。
  var direct = null;
  try {
    direct = detailDirect(sourceId);
  } catch (error) {}
  if (direct && direct.drama) {
    if (direct.drama.trailerUrl) {
      // 直連版預告片已經喺本機探測／頁面內嵌確認，優先
      // 過 API 冇預告片嘅版本；成份用直連診斷，數據通道
      // 標明 API 受限、詳情由直連提供。
      direct.drama.diagnostic = diagWith(
        direct.drama.diagnostic, "api", apiTag + "-direct");
      return direct;
    }
    if (Array.isArray(direct.drama.images) &&
        direct.drama.images.length >
          (Array.isArray(drama.images) ? drama.images.length : 0)) {
      drama.images = direct.drama.images;
      drama.diagnostic = diagWith(drama.diagnostic, "stills",
        String(direct.drama.images.length));
    }
    if ((!drama.cast || drama.cast.length === 0) &&
        direct.drama.cast && direct.drama.cast.length > 0) {
      drama.cast = direct.drama.cast;
    }
    // 兩邊都冇預告片：欄位／來源／頁面狀態係 API 版，
    // 診斷保留 API 嗰份；本機保存探測／cookie 數併入，
    // attempts 兩邊逐域名結果都留低（伺服器先、直連後），
    // 用戶截圖分到係鏡像唔認 cookie 定直連匿名版。
    var directDiag = direct.drama.diagnostic;
    ["cookies", "expired", "ua", "probe"].forEach(
      function (key) {
        var value = diagField(directDiag, key);
        if (value) drama.diagnostic = diagWith(drama.diagnostic, key, value);
      });
    var apiAttempts = diagField(drama.diagnostic, "attempts");
    var directAttempts = diagField(directDiag, "attempts");
    if (directAttempts && directAttempts !== "none" &&
        directAttempts !== apiAttempts) {
      drama.diagnostic = diagWith(drama.diagnostic, "attempts",
        apiAttempts && apiAttempts !== "none"
          ? apiAttempts + "/" + directAttempts
          : directAttempts);
    }
  }
  drama.diagnostic = diagWith(drama.diagnostic, "api", apiTag);
  return {
    drama: drama,
    cast: Array.isArray(apiDetail.cast) && apiDetail.cast.length > 0
      ? apiDetail.cast : (drama.cast || []),
    chapters: []
  };
}

function account(command, payload) {
  var cmd = str(command).trim();
  if (cmd === "setSourceMode") {
    return { ok: true, sourceMode: avSetSourceMode(
      str(payload && payload.mode).trim()) };
  }
  if (cmd === "setApiToken") {
    if (host.isMiddleware) return { ok: false };
    var token = str(payload && payload.token).trim();
    var serverUrl = str(payload && payload.serverUrl).trim();
    try {
      if (host.saveState) {
        host.saveState("api", token && serverUrl
          ? JSON.stringify({ token: token, serverUrl: serverUrl }) : "");
      }
    } catch (error) {}
    return { ok: true, apiConfigured: !!(token && serverUrl) };
  }
  if (cmd === "setCookies") {
    // 本機先保存＋探測（用戶網絡探測先有意義）；探測拒絕
    // 唔全 cookie 時直接 throw，唔上傳壞 cookie 去伺服器。
    var saved = accountDirect(command, payload);
    var apiSaved = false;
    try {
      var uploaded = apiCall("/javdb/account", {
        command: "setCookies",
        payload: {
          cookie: str(payload && payload.cookie),
          ua: str(payload && payload.ua)
        }
      });
      apiSaved = !!(uploaded && uploaded.loggedIn);
    } catch (error) {}
    saved.apiSaved = apiSaved;
    return saved;
  }
  if (cmd === "clearCookies" || cmd === "logout") {
    var cleared = accountDirect(command, payload);
    var apiCleared = false;
    try {
      var remote = apiCall("/javdb/account", {
        command: "clearCookies", payload: {}
      });
      apiCleared = !!(remote && remote.loggedIn === false);
    } catch (error) {}
    cleared.apiCleared = apiCleared;
    return cleared;
  }
  // status：本機＋伺服器合併（另一部裝置保存嘅登入都認）。
  var status = accountDirect(command, payload);
  status.sourceMode = avSourceMode();
  try {
    var remoteStatus = apiCall("/javdb/account", {
      command: "", payload: {}
    });
    status.sourceMode = avSourceMode();
    if (remoteStatus) {
      status.apiLoggedIn = remoteStatus.loggedIn === true;
      status.apiExpired = remoteStatus.expired === true;
      if (remoteStatus.loggedIn === true && !status.loggedIn) {
        status.loggedIn = true;
        status.expired = false;
      }
    }
  } catch (error) {}
  return status;
}

// Peach genre_taxonomy 日中對照（加工版，見 avbase 段頭註釋）。
var AV_GENRE_ZH = {"1v1性交": "双人性爱", "2回射精": "射精", "2穴挿入": "双洞齐插", "3P・4P": "多P", "COSPLAY服飾": "角色扮演", "Fカップ": "巨乳", "Hカップ": "巨乳", "M女": "调教", "M字開腿": "M字开腿", "M男": "女性主导", "VR専用": "VR", "Wフェラ": "口交", "W姦": "多P", "Y字バランス": "身体柔软", "おしっこ": "放尿", "おもちゃ": "性玩具", "お姉さん": "御姐", "お嬢様": "千金小姐", "お嬢様・令嬢": "千金小姐", "お尻": "美臀", "お掃除": "掃除口交", "お掃除フェラ": "掃除口交", "お漏らし": "放尿", "お風呂": "浴室", "かわいい": "可爱", "かわいい系": "可爱", "くぱぁ": "局部特写", "くびれ": "细腰", "ごっくん": "吞精", "ご奉仕フェラ": "口交", "そっくりさん": "明星脸", "ちっぱい": "贫乳", "のぞき": "偷拍偷窥", "ぱいぱん": "白虎", "ふたなり": "扶她", "ぶっかけ": "顏射", "ぽちゃ": "微胖", "ぽっちゃり": "丰满", "むっちり": "丰满", "めがね": "眼镜", "ややぽちゃ": "微胖", "ややポチャ": "微胖", "わき": "腋", "アイドル": "偶像艺人", "アイドル・芸能人": "偶像艺人", "アクメ・オーガズム": "高潮", "アジア女優": "外国人", "アスリート": "运动", "アップ": "局部特写", "アナル": "屁眼", "アナルしっぽ": "性玩具", "アナルシリーズ": "屁眼", "アナルセックス": "肛交", "アナルファック": "肛交", "アナルプラグ": "性玩具", "アナル中出し": "肛交", "アナル舐め": "毒龙", "アナル責め": "屁眼", "アニコス": "角色扮演", "アニメ声": "动漫音", "アヘ顔": "阿黑颜", "イタズラ": "痴汉", "イメージビデオ": "写真映像", "イラマチオ": "深喉", "インストラクター": "教练", "ウェディングドレス": "婚纱", "ウエディングドレス": "婚纱", "エステ": "按摩", "エナメル": "皮衣皮裙", "エロボディ": "色气身材", "エロ乳房": "色气乳房", "エロ乳首": "色气乳头", "オイル": "油压", "オナサポ": "淫语", "オナニー": "自慰", "オナホ": "性玩具", "オナホコキ": "性玩具", "オナホール": "性玩具", "オフィス": "办公室", "オモチャ": "性玩具", "カーセックス": "车震", "ガリボイン": "瘦巨乳", "ガン突き": "打桩", "キス": "接吻", "キス・接吻": "接吻", "キャバ嬢・風俗嬢": "陪酒女郎", "キャビンアテンダント": "空姐", "キャリアウーマン": "秘书OL", "ギャプ萌え": "反差", "ギャル": "辣妹", "ギャル系": "辣妹", "ギリモザ": "薄码", "クビレ": "细腰", "クンニ": "舔陰", "クンニリングス": "舔陰", "グラドル": "偶像艺人", "グラビア": "写真映像", "グラマラス": "丰满", "グラマー": "丰满", "グロマン": "深色阴部", "コス": "角色扮演", "コスチューム": "角色扮演", "コスプレ": "角色扮演", "コスプレ一般": "角色扮演", "コックリング": "性玩具", "コルセット": "情趣内衣", "コンパニオン": "陪酒女郎", "ゴムフェラ": "口交", "サキュバス": "角色扮演", "ザーメン搾り取": "搾精", "ザーメン注入": "中出", "ザーメン発射": "射精", "シックスナイン": "69", "シャワー": "浴室", "ショタ": "正太", "ショートカット": "短发", "ショートヘア": "短发", "スカトロ": "排便", "スクール水着": "泳装", "スケベな淫乱淑女": "痴女", "スジマン": "美穴", "スチュワーデス": "空姐", "ストッキング": "丝袜", "スポーツ": "运动", "スレンダー": "苗条", "スーツ": "OL制服", "セーラー": "制服", "セーラー服": "制服", "ソフトSM": "调教", "ソープ": "风俗店", "タイツ": "丝袜", "タトゥー": "纹身", "ダイナマイトボディ": "火辣身材", "ダイナマイトボディー": "火辣身材", "チカン": "痴汉", "チャイナドレス": "旗袍汉服", "チンポ舐め": "口交", "ツインテー": "双马尾", "ツインテール": "双马尾", "ツンデレ": "傲娇", "デ●尻": "巨臀", "ディルド": "性玩具", "ディープスロート": "深喉", "デカチン": "巨根", "デカチン・巨根": "巨根", "デカビラ": "大阴唇", "デカ乳輪": "大乳晕", "デカ乳首": "大乳头", "デジモ": "有码", "デビュー作品": "初拍", "デリヘル": "风俗店", "ドキュメンタリー": "纪录片", "ドラッグ": "药物", "ドラマ": "剧情", "ナンパ": "搭讪", "ナース": "护士", "ナース・看護婦": "护士", "ニューハーフ": "跨性别", "ニーソックス": "丝袜", "ノーハンド": "口交", "ノーハンドフェラ": "口交", "ハイヒール": "高跟", "ハメ撮り": "主观视角", "ハード系": "痴女", "ハーフ": "混血", "ハーレム": "多人", "バイブ": "性玩具", "バキュームフェラ": "口交", "バック": "后入", "バニー": "兔女郎", "バニーガール": "兔女郎", "パイズリ": "乳交", "パイパン": "白虎", "パフィーニップル": "凸乳晕", "パンスト": "丝袜", "パンスト・タイツ": "丝袜", "パンチラ": "走光", "ビキニ": "泳装", "ビジネススーツ": "OL制服", "ビラマン": "大阴唇", "ピストン": "打桩", "ピンクローター": "性玩具", "フィスト": "拳交", "フィストファック": "拳交", "フェラ": "口交", "フェラチオ": "口交", "フェラポーズ": "口交", "フェラ抜き": "口交", "フェラ撮影会": "口交", "フェラ顔": "口交", "ブルマ": "体操服", "ブロンド": "金发", "ヘルス・ソープ": "风俗店", "ベスト・総集編": "合集", "ペニスポンプ": "性玩具", "ホテル": "酒店", "ボンテージ": "皮衣皮裙", "ポルチオ": "敏感体质", "マッサージ": "按摩", "ミニスカ": "迷你裙", "ミニマム": "娇小", "ミニ系": "娇小", "メイド": "女仆", "メガネ": "眼镜", "メンエス": "按摩", "メンズエステ": "按摩", "モ無し": "无码", "ランジェリー": "情趣内衣", "レイプ": "强制剧情", "レオタード": "体操服", "レズ": "百合", "レズキス": "百合", "レズビアン": "百合", "レースクィーン": "赛车女郎", "レースクイーン": "赛车女郎", "ロケット乳": "火箭乳", "ロリ": "萝莉", "ローション": "油压", "ローション・オイル": "油压", "ローター": "性玩具", "ローター責め": "性玩具", "三十路": "熟女", "下着": "情趣内衣", "不倫": "出轨", "不穿內褲": "无内裤", "不穿胸罩": "无胸罩", "中出": "中出", "中出し": "中出", "主婦": "人妻", "主観": "主观视角", "主觀視角": "主观视角", "乱交": "多人", "乳交": "乳交", "乳液": "油压", "亀頭責め": "龟头责", "亂倫": "近亲", "二穴同入": "双洞齐插", "二穴同插": "双洞齐插", "五十路": "熟女", "交互フェラ": "口交", "人妻": "人妻", "人妻・主婦": "人妻", "仁王立ち": "口交", "仁王立ちフェラ": "口交", "他人棒": "绿帽NTR", "伴侶": "伴侣", "低身長": "娇小", "体操服": "体操服", "体操着": "体操服", "体操着・ブルマ": "体操服", "体験告白": "剧情", "修女": "修女", "假陽具": "性玩具", "偶像": "偶像艺人", "偷窺": "偷拍偷窥", "偽乳": "隆胸", "偽乳(豊胸乳)": "隆胸", "催眠": "催眠剧情", "兔女郎": "兔女郎", "入浴": "浴室", "內衣": "情趣内衣", "兩女一男": "多P", "兩男一女": "多P", "兩男兩女": "多P", "公主": "公主角色", "公共場所": "公共场所", "其他學生": "学生", "冒險": "冒险剧情", "凌辱": "调教", "処女": "处女设定", "出軌": "出轨", "初撮り": "初拍", "初撮り娘": "初拍", "初裏": "初次无码", "制服": "制服", "制服外套": "制服外套", "刺青": "纹身", "刺青紋身": "纹身", "剃毛": "白虎", "剛毛": "多毛", "勃起乳首": "勃起乳头", "包茎フェラ": "口交", "半外半中出し": "中出", "南國度假地": "热带度假", "即ハメ": "直接进入", "原作改編": "原作改编", "友誼": "友情", "口交": "口交", "口内射精": "口爆", "口内発射": "口爆", "口淫": "口交", "口爆": "口爆", "口球": "口球", "可愛い": "可爱", "可愛いサンタ": "角色扮演", "可愛い声": "娃娃音", "可愛い系": "可爱", "名器": "名器", "吞精": "吞精", "和服": "和服浴衣", "和服・浴衣": "和服浴衣", "四十路": "熟女", "垂れ乳": "下垂乳", "垂れ長乳": "长垂乳", "変態": "变态", "多P": "多人", "多毛": "多毛", "大人のおもちゃ": "性玩具", "大噴射": "射精", "大学生": "学生", "大小姐": "千金小姐", "大屁股": "巨臀", "大量射精": "射精", "大量発射": "射精", "大量精子": "射精", "大量顔射": "顏射", "天然美巨乳": "巨乳", "天然陰毛": "多毛", "太太": "人妻", "夫妻交換": "换妻换夫", "奥様": "人妻", "女上位": "騎乘位", "女上司": "同事上司", "女傭": "女仆", "女優ベスト・総集編": "合集", "女優按摩棒": "性玩具", "女兒": "女儿角色", "女同性戀": "百合", "女同接吻": "百合", "女大學生": "学生", "女子大生": "学生", "女子校生": "学生", "女子高生製服": "制服", "女学生": "学生", "女學生": "学生", "女忍者": "女忍者", "女戰士": "女战士", "女捜査官": "女搜查官", "女教師": "教师", "女王": "女性主导", "女王様": "女性主导", "女装・男の娘": "伪娘", "女醫生": "女医生", "奴隸": "调教", "妄想剧情": "妄想剧情", "妊娠": "孕妇", "妊婦": "孕妇", "妊婦・出産": "孕妇", "妓女": "风俗女郎", "妹妹": "妹妹角色", "姉・妹": "姐妹", "姐姐": "御姐", "姐弟": "姐弟", "婚紗禮服": "婚纱", "媚薬": "药物", "媽媽的朋友": "母亲的朋友", "子宮頸": "宫颈", "孕婦": "孕妇", "学園もの": "教室学校", "学校": "教室学校", "学生": "学生", "学生服": "制服", "學校作品": "教室学校", "學校泳裝": "泳装", "家庭教師": "家庭教师", "家教": "家庭教师", "寝取られ": "绿帽NTR", "寝取り": "绿帽NTR", "寝取り・寝取られ": "绿帽NTR", "寝取り・寝取られ・NTR": "绿帽NTR", "寡婦": "寡妇角色", "寫真": "写真映像", "導尿": "导尿", "小便": "放尿", "小柄": "娇小", "尖がりオッパイ": "尖乳", "尻": "美臀", "尻フェチ": "美臀", "尻毛": "多毛", "尿失禁": "放尿", "局部アップ": "局部特写", "局部特寫": "局部特写", "屋外": "户外", "展場女孩": "展会女郎", "左右口交": "口交", "巨ちん": "巨根", "巨乳": "巨乳", "巨乳爆乳": "巨乳", "巨乳輪": "大乳晕", "巨大乳輪": "大乳晕", "巨大阴茎": "巨根", "巨大陰莖": "巨根", "巨尻": "巨臀", "巨根": "巨根", "已婚婦女": "人妻", "平胸": "贫乳", "幼なじみ": "青梅竹马", "幼妻": "人妻", "強姦": "强制剧情", "後入": "后入", "後背位": "后入", "御宅族": "宅女宅男", "復古": "复古风格", "微乳": "贫乳", "微熟女": "微熟女", "心理驚悚": "心理惊悚", "性奴": "调教", "性教育": "性教育", "性轉換·女體化": "性转·女体化", "性風俗": "风俗店", "性騷擾": "性骚扰剧情", "恋愛": "女友", "恋腿癖": "恋腿", "恐怖": "恐怖剧情", "情侶": "情侣", "惡作劇": "恶作剧", "惡搞": "恶搞", "懷舊": "怀旧风格", "懸疑": "悬疑剧情", "戀乳癖": "恋乳", "戀愛": "女友", "戀腿癖": "恋腿", "戏剧": "剧情", "戲劇": "剧情", "戶外": "户外", "手コキ": "手交", "手マン": "手交", "手指插入": "手交", "手枷": "捆绑", "手淫": "自慰", "打屁股": "调教", "打手槍": "自慰", "拉拉隊": "啦啦队员", "拘束": "捆绑", "拳交": "拳交", "指マン": "手交", "按摩": "按摩", "按摩棒": "性玩具", "挟射": "乳交", "捆綁": "捆绑", "捲髮": "卷发", "掃除": "掃除口交", "排便": "排便", "探花": "探花", "接吻": "接吻", "插入異物": "性玩具", "搔癢": "挠痒", "搭訕": "搭讪", "搾り取": "搾精", "播音員": "播音员", "放尿": "放尿", "放尿・お漏らし": "放尿", "敏感": "敏感体质", "敏感乳首": "敏感乳头", "教室": "教室学校", "教師": "教师", "數位馬賽克": "有码", "旅行": "旅行", "旗袍": "旗袍汉服", "早漏": "射精", "明星臉": "明星脸", "曬黑": "晒黑肤色", "服務生": "服务员", "未処理マ○毛": "多毛", "束縛": "捆绑", "校服": "制服", "格鬥家": "格斗选手", "業餘": "素人", "模特兒": "模特", "正太控": "正太控", "正常位": "传教士", "歷史劇": "历史剧", "殘忍畫面": "残虐表现", "母乳": "母乳", "母親": "母亲角色", "比基尼": "泳装", "水手服": "制服", "水着": "泳装", "汗": "汗湿", "汗だく": "汗湿", "汽車性愛": "车震", "泡泡襪": "泡泡袜", "泥酔": "醉酒", "泳裝": "泳装", "洗澡": "浴室", "流出": "泄密流出", "流汗": "汗湿", "浣腸": "排便", "浪叫": "呻吟", "浮気": "出轨", "浴衣": "和服浴衣", "海": "户外", "淋浴沐浴": "浴室", "淫乱": "痴女", "淫乱・ハード系": "痴女", "淫蕩手淫": "自慰", "淫語": "淫语", "深喉": "深喉", "混血美女": "混血", "清楚": "清纯", "清楚系": "清纯", "清純": "清纯", "清純系": "清纯", "温泉": "温泉", "温泉・旅行": "温泉", "溫泉": "温泉", "滑稽模仿": "恶搞", "漁網褲襪": "丝袜", "漂亮屁股": "美臀", "潮吹": "潮吹", "潮吹き": "潮吹", "潮吹き娘": "潮吹", "激しいフェラ": "口交", "激カワ": "可爱", "濃厚中出し": "中出", "濕身": "湿身", "濕透": "湿身", "濫交": "多人", "灌腸": "排便", "無": "无码", "無修正": "无码", "無套內射": "中出", "無毛": "白虎", "無理矢理": "强制剧情", "熟女": "熟女", "熟女/人妻": "熟女", "爆乳": "巨乳", "爛醉如泥的": "醉酒", "牛メイド": "女仆", "特濃ザーメン": "射精", "猫ランジェリー": "情趣内衣", "猫耳": "猫耳", "獵豔": "搭讪", "玉舐め": "口交", "玩具": "性玩具", "瑜伽·健身": "瑜伽·健身", "生": "中出", "生SEX": "中出", "生セックス": "中出", "生ハメ": "中出", "生ハメ撮り": "主观视角", "生中出し": "中出", "生姦": "中出", "生挿入": "中出", "男同性戀": "男同", "異物挿入": "性玩具", "病院・クリニック": "医院", "痴女": "痴女", "痴漢": "痴汉", "瘦小身型": "娇小", "白い肌": "白皙", "白人": "白人出演", "白人女優": "外国人", "白天出軌": "出轨", "白天出轨": "出轨", "白眼失神": "翻白眼·失神", "白虎": "白虎", "盗撮": "偷拍偷窥", "盗撮・のぞき": "偷拍偷窥", "監禁": "强制剧情", "看護婦": "护士", "看護婦・ナース": "护士", "看護師": "护士", "眼鏡": "眼镜", "眼鏡娘": "眼镜", "着エロ": "写真映像", "着物": "和服浴衣", "着物・浴衣": "和服浴衣", "着衣パイズリ": "乳交", "短裙": "短裙", "短髪": "短发", "短髮": "短发", "科幻": "科幻剧情", "秘書": "秘书OL", "空中小姐": "空姐", "空姐": "空姐", "立即口交": "口交", "立即騎乘": "騎乘位", "站立後入": "后入", "站立性交": "站立性爱", "童年朋友": "青梅竹马", "童貞": "处男", "競泳水着": "泳装", "第一人稱攝影": "主观视角", "第一人稱視角(POV)": "主观视角", "筋肉": "腹肌", "精子を大噴射": "射精", "精子を搾り": "搾精", "精子を搾り取": "搾精", "精子を搾り取って": "搾精", "精液搾り": "搾精", "精選綜合": "合集", "精飲": "吞精", "糞便": "排便", "紀錄片": "纪录片", "約會": "约会", "純欲": "纯欲", "素人": "素人", "素人作品": "素人", "細身": "苗条", "絕頂高潮": "高潮", "給女性觀眾": "女性向", "絲襪": "丝袜", "絲襪、過膝襪": "丝袜", "經歷告白": "经历讲述", "綜藝": "综艺", "網タイツ": "丝袜", "緊縛": "捆绑", "緊身衣": "紧身衣", "総集編": "合集", "縛り": "捆绑", "縛り・緊縛": "捆绑", "美マン": "美穴", "美乳": "美乳", "美乳輪": "美乳晕", "美乳首": "美乳头", "美人": "高颜值", "美人名女優": "高颜值", "美人輪": "美乳晕", "美女": "高颜值", "美容院": "按摩", "美少女": "高颜值", "美少女系": "高颜值", "美尻": "美臀", "美巨乳": "巨乳", "美巨尻": "美巨臀", "美熟女": "美熟女", "美爆乳": "巨乳", "美白": "白皙", "美穴": "美穴", "美肌": "美肌", "美肌・美白": "美肌", "美脚": "美腿", "美腳": "美腿", "美臀": "美臀", "美貧乳": "贫乳", "美顔": "高颜值", "美魔女": "美魔女", "羞恥": "羞耻", "義母": "母子设定", "老太婆": "老年女性角色", "老年男性": "老年男性角色", "肉肉女": "丰满", "肌肉": "肌肉体型", "肛交": "肛交", "肛門・肛交": "屁眼", "背後插入": "后入", "背部騎乘位": "騎乘位", "胖女人": "肥胖体型", "脚フェチ": "恋足", "脫衣": "脱衣", "腋コキ": "腋", "腋見せフェチ": "腋", "腰が柔らかい": "身体柔软", "腹筋": "腹肌", "膣内射精": "中出", "自慰": "自慰", "舌上射精": "口爆", "舌上発射": "口爆", "舔陰": "舔陰", "色白": "白皙", "花嫁": "新娘", "芸能人": "偶像艺人", "苗條": "苗条", "若妻": "人妻", "若妻・幼妻": "人妻", "荡妇": "痴女", "蒙面・面罩": "蒙面", "蕩婦": "痴女", "薄馬賽克": "薄码", "藝人": "偶像艺人", "藥物": "药物", "蘿莉": "萝莉", "蘿莉塔": "洛丽塔", "蘿莉角色扮演": "萝莉角色扮演", "處女": "处女设定", "處男": "处男", "蠻橫嬌羞": "傲娇", "裏筋": "口交", "裏筋舐め": "口交", "裸體圍裙": "裸体围裙", "製服": "制服", "角色扮演": "角色扮演", "角色扮演者": "角色扮演", "觸手": "触手", "調教": "调教", "講師": "讲师", "護士": "护士", "變性人": "跨性别", "變性者": "跨性别", "豊胸": "隆胸", "豊胸乳": "隆胸", "貓耳女": "猫耳", "貧乳": "贫乳", "貧乳・微乳": "贫乳", "賽車女郎": "赛车女郎", "超乳": "巨乳", "足": "恋足", "足の裏": "恋足", "足コキ": "足交", "足フェチ": "恋足", "足交": "足交", "足指": "恋足", "足裏": "恋足", "跳舞": "舞蹈", "跳蛋": "性玩具", "車内": "车内", "車掌小姐": "女乘务员", "軟体": "身体柔软", "輔助自慰": "自慰辅助", "輪姦": "多人", "辣妹": "辣妹", "辱め": "调教", "近親": "近亲", "近親相姦": "近亲", "迷你裙": "迷你裙", "迷你裙警察": "短裙女警", "逆ナン": "逆搭讪", "逆ナンパ": "逆搭讪", "連褲襪": "丝袜", "運動": "运动", "運動短褲": "运动短裤", "運動裝": "运动服", "過膝襪": "丝袜", "部下・同僚": "同事上司", "部活・マネージャー": "学生", "配信専用素人": "素人", "酔っ払い": "醉酒", "野外": "户外", "野外・露出": "户外露出", "野外露出": "户外露出", "金玉舐め": "口交", "金發": "金发", "金髪": "金发", "金髪・ブロンド": "金发", "長乳首": "长乳头", "長身": "高个", "陥没チクビ": "凹陷乳头", "陥没乳首": "凹陷乳头", "陰毛あり": "多毛", "隠し撮り": "偷拍偷窥", "雙性人": "扶她", "雪白皮膚": "白皙", "電マ": "性玩具", "電車痴漢": "痴汉", "露出": "户外露出", "靴子": "靴子", "音声": "ASMR", "音声作品": "ASMR", "顏射": "顏射", "顏面騎乘": "颜面骑乘", "顔出し": "露脸", "顔射": "顏射", "顔面騎乗": "颜面骑乘", "風俗": "风俗店", "風俗嬢": "风俗女郎", "風呂": "浴室", "食糞": "排便", "飲み会・合コン": "酒会联谊", "飲尿": "饮尿", "飲精": "吞精", "養女": "养女角色", "首次亮相": "初拍", "首絞め": "调教", "馬乗り": "騎乘位", "馬乗りパイズリ": "乳交", "馬乗りフェラ": "口交", "駅弁": "火车便当", "駅弁ファック": "火车便当", "騎乗位": "騎乘位", "騎乘位": "騎乘位", "體育Cosplay": "角色扮演", "高中女生": "学生", "高挑": "高个", "高挑身材": "高个", "高跟鞋": "高跟", "高身長": "高个", "高身長グラマラス": "高个", "高速騎乗位": "騎乘位", "鬼畜": "调教", "黑人演員": "黑人", "黒ギャル": "辣妹", "黒パンスト": "丝袜", "黒乳首": "深色乳头", "黒人": "黑人", "黒人男優": "黑人", "黒髪": "黑发", "鼻鉤": "鼻钩", "龜甲捆綁": "捆绑"};
var AV_GENRE_EXCLUDE = {};
["16小時以上作品", "16時間以上作品", "2018暢銷Top100", "2回戦", "4K撮影", "4小時以上作品", "4時間以上作品", "AV女優", "Blu-ray（ブルーレイ）", "DVD已售罄", "MGSだけのおまけ映像付き", "MGS限定特典映像", "Wピース", "あいちゃん", "えろい", "おしゃれ", "おっぱい", "ご奉仕", "ご奉仕プレイ", "しょうなちゃん", "その他", "その他フェチ", "むすめガチャ", "イキまくり", "エッチ", "エロ過ぎ", "オリジナル", "オリジナル動画", "カラコン", "クリスマス", "グリグリ", "コンビネーション", "ゴム", "サランラップ", "サンプル動画", "ジーンズ", "スマホ対応", "セクシー", "セックス", "セール", "チンポ検査", "テ〇ファ", "テカテカ", "トイレ", "ドスケベ", "ヌード", "ハイビジョン", "ハメ", "ピース", "フェチ", "フルハイビジョン(FHD)", "ブリーフ", "プリクラ", "ベッド", "ボディコン", "モデル", "ロングヘアー", "不〇火舞", "亞洲", "亞洲女演員", "人氣標題", "介紹影片", "企画", "企畫", "個人撮影", "個撮", "全裸", "共演", "其他", "其他戀物癖", "写真集", "凄い", "勝負", "单体作品", "単体作品", "各種職業", "同人ソフト オリジナル", "單體作品", "國外進口", "奧斯曼株式會社", "女主角", "女優", "妄想族", "子宮イキ", "完全着衣", "店員", "店長推薦", "店長推薦作品", "引っ越し", "征服感満載", "従順", "性交", "恥ずかしい", "愛好，文化", "感謝祭", "成人電影", "我慢できない", "投稿", "指一本", "擬似", "新居", "早漏改善", "最新影片", "有名人", "期間限定セール", "未公開", "本編なし", "極上", "極楽天国", "正常", "気持ちいい", "無碼流出", "無碼破解", "無編集", "特典映像あり", "独占", "独占配信", "猫ちゃん", "獨占影片", "獨立製作", "着替え", "着衣", "着衣のSEX", "知名女優", "短パン", "精品收藏", "經典", "縞しま", "聖夜に一発", "職業色々", "股間に穴", "腹イキ", "西洋片", "試着室", "買い物", "超VIP", "超有名S級女優", "超気持ちいい", "週排名第一的作品", "配信専用", "重印版", "長編", "限定", "韓國", "高画質"].forEach(function (name) { AV_GENRE_EXCLUDE[name] = true; });

// ---------- avbase 版（fix22 試用，JavDB 版保留可切回） ----------
// 背景實證：avbase 詳情／女優／tag／片商匿名可讀，封面劇照
// 係官網圖（pics.dmm.co.jp／image.mgstage.com）冇 JavDB
// 水印；標題全日文保留；無碼／FC2／排行榜用戶講明唔要，
// avbase 模式唔出。分頁 ?page=N（1 起計、每頁 30），
// __NEXT_DATA__ props.pageProps 有 works／total／page，
// 解析 JSON 唔刮 HTML。搜尋番號準確（唔分大小楷）、女優
// 正名準、別名靠女優頁 actors[] 對照、唔存在番號 total=0。
// 未快取約 0.4-0.6 秒／頁，有限流／防刮（datacenter 出口
// 會 403 Cloudflare challenge）：順序請求＋間隔節流＋
// 快取＋timeout 重試退避，唔平行爆打。列表混入分割版／
// VR／合集／BEST／MGS 前綴／素人怪形態，清洗過濾後先出，
// 番號清洗後先俾模組搜尋 ⇄「搜尋模組現有」。
// tag 中文：Peach genre_taxonomy.py 日中對照加工（中文
// 用詞改返 App 現有詞彙），按 genre 日文名查表出中文，
// 前端經 zh() 繁簡跟轉；對唔到唔估，保留日文原文照出
// 可撳 tag；非內容 genre（畫質／發行／促銷類，Peach
// NON_CONTENT_GENRES）明確排除唔出。標題日文保留。
// 女優頁 /talents/<名字>：別名／生日／身高／三圍／作品
// 總數＋列表；頭像前端保留 gfriends／AVDB 映射優先；
// 追蹤靠作品列表 slug diff（總數＋最新作日期輔助）。
// 預告片：JavTrailers 鏡像砌鏈探測 206 先出掣；MGS
// sample.mgstage.com 海外直連播到但查鏈要日本機，經
// sync 接口 /avbase/trailer（已贊助鑑權、細流量）查，
// App 直連播唔經細機串流；官網 sample_movie_url 探測
// 後備。探測唔到唔出死掣。直連唔行自家 API 做列表詳情。
var AVBASE_BASE = "https://www.avbase.net";
var avModeCache = null;
var avPropsCache = {};
var avPropsCacheOrder = [];
var avLastRequestAt = 0;
var avCooldownUntil = 0;

function avSourceMode() {
  if (avModeCache !== null) return avModeCache;
  var mode = "";
  try {
    mode = str(host.loadState ? host.loadState("sourceMode") : "").trim();
  } catch (error) {}
  // 未設定回空：前端首次入 tab 會寫入 avbase（試用預設），
  // 用戶切回 JavDB 後持久化；舊測試／未入 tab 嘅路徑維持
  // JavDB 行為，唔刪唔改 JavDB 版 code。
  avModeCache = mode === "avbase" || mode === "javdb" ? mode : "";
  return avModeCache;
}

function avSetSourceMode(mode) {
  var next = mode === "javdb" ? "javdb" : "avbase";
  avModeCache = next;
  try {
    if (host.saveState) host.saveState("sourceMode", next);
  } catch (error) {}
  return next;
}

function avIsAvbaseMode() {
  return avSourceMode() === "avbase";
}

// avbase 請求：順序＋間隔節流（>=700ms）＋快取 15 分鐘＋
// 403／429／5xx／網絡退避重試（1.5s、4s），challenge 頁
// 入冷卻 60 秒唔連打。404 回 null（女優／作品唔存在係
// 正常空結果）。錯誤訊息書面語分明限流／網絡／內容。
function avFetchProps(path) {
  var now = Date.now();
  var cached = avPropsCache[path];
  if (cached && now - cached.at < 15 * 60 * 1000) {
    cached.hit = true;
    return cached.props;
  }
  if (now < avCooldownUntil) {
    var cooling = new Error(
      "avbase 暂时限制读取（请求太频繁），请稍后再试，或切换回 JavDB");
    cooling.avbaseKind = "ratelimit";
    throw cooling;
  }
  var delays = [0, 1500, 4000];
  var lastKind = "network";
  for (var attempt = 0; attempt < delays.length; attempt++) {
    if (delays[attempt] && host.sleep) host.sleep(delays[attempt]);
    var wait = 700 - (Date.now() - avLastRequestAt);
    if (wait > 0 && host.sleep) host.sleep(wait);
    avLastRequestAt = Date.now();
    var res = null;
    try {
      res = host.fetch({
        url: AVBASE_BASE + path,
        headers: {
          "User-Agent": USER_AGENT,
          "Accept-Language": "ja,en;q=0.8",
          Referer: AVBASE_BASE + "/"
        },
        timeoutMs: 15000,
        limit: 8 * 1024 * 1024,
        anyStatus: true
      });
    } catch (error) {
      var status = error && error.status ? Number(error.status) : 0;
      if (!status) {
        var matched = /HTTP (\d{3})/.exec(
          str((error && error.message) || error));
        status = matched ? Number(matched[1]) : 0;
      }
      if (status === 404) return null;
      lastKind = status === 403 || status === 429 ? "ratelimit" : "network";
      continue;
    }
    var code = Number(res && res.status) || 0;
    var body = str(res && res.body);
    if (code === 404) return null;
    if (code === 403 || code === 429 || code >= 500 ||
        /Just a moment|cf-challenge|challenge-platform/i.test(body)) {
      lastKind = code >= 500 ? "network" : "ratelimit";
      continue;
    }
    if (code !== 200) {
      lastKind = "network";
      continue;
    }
    var match = /<script id="__NEXT_DATA__"[^>]*>([\s\S]*?)<\/script>/
      .exec(body);
    if (!match) {
      lastKind = "content";
      continue;
    }
    var props = null;
    try {
      var data = JSON.parse(match[1]);
      props = data && data.props && data.props.pageProps;
    } catch (error) {}
    if (!props || typeof props !== "object") {
      lastKind = "content";
      continue;
    }
    avPropsCache[path] = { at: Date.now(), props: props, hit: false };
    avPropsCacheOrder.push(path);
    while (avPropsCacheOrder.length > 60) {
      delete avPropsCache[avPropsCacheOrder.shift()];
    }
    return props;
  }
  if (lastKind === "ratelimit") {
    avCooldownUntil = Date.now() + 60 * 1000;
    var limited = new Error(
      "avbase 暂时限制读取（网站防刮或请求太频繁），请稍后再试，或切换回 JavDB");
    limited.avbaseKind = "ratelimit";
    throw limited;
  }
  var failure = new Error(lastKind === "content"
    ? "avbase 页面内容无法识别，请稍后再试，或切换回 JavDB"
    : "avbase 网络请求失败，请稍后再试，或切换回 JavDB");
  failure.avbaseKind = lastKind;
  throw failure;
}

function avCacheHit(path) {
  var cached = avPropsCache[path];
  return !!(cached && cached.hit);
}

// 番號清洗：去 MGS／素人數字前綴（259LUXU-1514 ->
// LUXU-1514、118ABW-001 -> ABW-001）、統一大楷 dash 形態。
// 清洗後先俾 ⇄ 模組搜尋，唔好帶怪前綴搜唔到。
function avCleanCode(workId) {
  var raw = str(workId).trim().toUpperCase();
  var match = /([A-Z]{2,})-?(\d{2,})([A-Z]*)$/.exec(raw);
  if (!match) return raw;
  return match[1] + "-" + match[2] + match[3];
}

function avCodeKey(code) {
  return str(code).toUpperCase().replace(/[^A-Z0-9]/g, "");
}

// 列表清洗過濾：剔 VR／合集／BEST／分割版／總集編。
// 預設単体作品：genre 有資料時非単体嘅合集類剔走；
// 列表 works 多數冇 genres，靠標題／番號形態判斷。
function avIsFilteredWork(work) {
  var title = str(work && work.title);
  var workId = str(work && work.work_id).toUpperCase();
  if (/(^|[^A-Z])VR([^A-Z]|$)|VR専用|ベスト|総集編|BEST|合集|分割|10枚組|16時間以上|4時間以上/i
      .test(title)) {
    return true;
  }
  if (/-VR$|VR-\d|PART\d|分割/.test(workId)) return true;
  var genres = Array.isArray(work && work.genres) ? work.genres : [];
  for (var i = 0; i < genres.length; i++) {
    var name = str(genres[i] && genres[i].name);
    if (/VR|ベスト|総集編|合集|分割/.test(name)) return true;
  }
  return false;
}

function avOwnProducts(work) {
  var products = (Array.isArray(work && work.products)
    ? work.products : []).filter(function (product) {
      return product && typeof product === "object";
    });
  var code = avCleanCode(work && work.work_id);
  var key = avCodeKey(code);
  var named = products.filter(function (product) {
    var pid = avCodeKey(product.product_id);
    return pid && key && (pid.indexOf(key) >= 0 ||
      pid.replace(/^\d+/, "").indexOf(key) >= 0 ||
      // DMM cid 形態：prefix + 零填充數字（midv00001）。
      pid.replace(/0+(\d+)$/, "$1") === key.replace(/0+(\d+)$/, "$1"));
  });
  var pool = named.length ? named : products.filter(function (product) {
    return str(product.title).trim() === str(work.title).trim();
  });
  if (!pool.length) pool = products;
  var order = { fanza: 0, mgstage: 1, duga: 2 };
  return pool.slice().sort(function (a, b) {
    var ra = order[str(a.source)] === undefined ? 9 : order[str(a.source)];
    var rb = order[str(b.source)] === undefined ? 9 : order[str(b.source)];
    return ra - rb;
  });
}

function avDate(value) {
  var text = str(value).trim();
  var iso = /^(\d{4})-(\d{2})-(\d{2})/.exec(text);
  if (iso) return iso[1] + "-" + iso[2] + "-" + iso[3];
  var months = { Jan: "01", Feb: "02", Mar: "03", Apr: "04",
    May: "05", Jun: "06", Jul: "07", Aug: "08", Sep: "09",
    Oct: "10", Nov: "11", Dec: "12" };
  var match = /^[A-Za-z]{3} ([A-Za-z]{3}) (\d{1,2}) (\d{4})/.exec(text);
  if (match && months[match[1]]) {
    var day = match[2].length < 2 ? "0" + match[2] : match[2];
    return match[3] + "-" + months[match[1]] + "-" + day;
  }
  return "";
}

function avWorkItem(work) {
  var code = avCleanCode(work.work_id);
  var products = avOwnProducts(work);
  var cover = "";
  for (var i = 0; i < products.length; i++) {
    if (str(products[i].image_url).indexOf("https://") === 0) {
      cover = str(products[i].image_url);
      break;
    }
  }
  var actors = (Array.isArray(work.actors) ? work.actors : [])
    .map(function (actor) { return str(actor && actor.name).trim(); })
    .filter(Boolean);
  var key = (str(work.prefix).trim()
    ? str(work.prefix).trim() + ":" : "") + str(work.work_id).trim();
  return {
    id: host.dramaId(code),
    source: host.source,
    sourceId: code + "|av:" + key,
    title: str(work.title).trim() || code,
    name: str(work.title).trim() || code,
    cover: cover,
    onlineDate: avDate(work.min_date) ||
      (products.length ? avDate(products[0].date) : ""),
    tags: [],
    remark: code,
    badge: code,
    description: actors.join("、"),
    desc: actors.join("、"),
    intro: actors.join("、"),
    folder: false
  };
}

function avWorksPage(props, page) {
  var works = Array.isArray(props && props.works) ? props.works : [];
  var items = [];
  var seen = {};
  works.forEach(function (work) {
    if (!work || !str(work.work_id).trim()) return;
    if (avIsFilteredWork(work)) return;
    var item = avWorkItem(work);
    if (seen[item.sourceId]) return;
    seen[item.sourceId] = true;
    items.push(item);
  });
  var total = Number(props && props.total);
  var hasMore = isFinite(total) && total > 0
    ? page * 30 < total
    : works.length >= 30;
  return { items: items, hasMore: hasMore && works.length > 0 };
}

function avActressItem(name, aliases, total) {
  var id = "av-" + b64url(name);
  return {
    id: host.dramaId("actress:" + id),
    source: host.source,
    sourceId: "actress:" + id,
    title: name,
    name: name,
    // 頭像留空俾前端 gfriends／AVDB 映射優先填，唔用
    // avbase 嘅 DMM actjpgs 細圖頂替。
    cover: "",
    onlineDate: "",
    remark: aliases && aliases.length > 1
      ? aliases.filter(function (alias) { return alias !== name; })
          .join("、")
      : "",
    description: total ? "作品 " + total + " 部" : "",
    desc: total ? "作品 " + total + " 部" : "",
    intro: total ? "作品 " + total + " 部" : "",
    folder: false
  };
}

function avTalentProps(name) {
  return avFetchProps("/talents/" + encodeURIComponent(name));
}

function avTalentNames(props) {
  var talent = props && props.talent;
  if (!talent || typeof talent !== "object") return [];
  var names = [];
  var push = function (value) {
    var name = str(value).trim();
    if (name && names.indexOf(name) < 0) names.push(name);
  };
  (Array.isArray(talent.actors) ? talent.actors : []).forEach(
    function (actor) { push(actor && actor.name); });
  if (talent.primary) push(talent.primary.name);
  return names;
}

function avCatalogPage(page, category) {
  var current = page > 0 ? Math.floor(page) : 1;
  var cat = str(category).trim();
  var base = cat.split("|")[0];
  if (base === "censored" || base === "all" || !base) {
    var recent = avFetchProps(
      "/works/recent" + (current > 1 ? "?page=" + current : ""));
    if (!recent) return { items: [], hasMore: false };
    return avWorksPage(recent, current);
  }
  if (base === "actresses" || base === "actresses-uncensored") {
    // avbase 冇女優索引頁：前端 avbase 模式女優區顯示
    // 追蹤清單＋搜尋入口，呢度回空唔打假路由。
    return { items: [], hasMore: false };
  }
  if (base.indexOf("searchstar:") === 0) {
    var query = base.slice("searchstar:".length).trim();
    if (!query || current > 1) return { items: [], hasMore: false };
    var props = avTalentProps(query);
    if (!props || !props.talent) return { items: [], hasMore: false };
    var names = avTalentNames(props);
    // 別名對照：搜尋名必須係女優頁 actors[]／primary
    // 之一（正名或別名），唔係就當搵唔到，唔誤跳同名人。
    if (names.indexOf(query) < 0) return { items: [], hasMore: false };
    var primary = props.talent.primary &&
        str(props.talent.primary.name).trim()
      ? str(props.talent.primary.name).trim() : names[0];
    return {
      items: [avActressItem(primary, names, Number(props.total) || 0)],
      hasMore: false
    };
  }
  var star = /^star:av-([A-Za-z0-9_-]+)$/.exec(base);
  if (star) {
    var talentName = b64urlDecode(star[1]);
    var talentProps = avFetchProps(
      "/talents/" + encodeURIComponent(talentName) +
      (current > 1 ? "?page=" + current : ""));
    if (!talentProps) return { items: [], hasMore: false };
    return avWorksPage(talentProps, current);
  }
  var ref = /^(genre|studio|label|series):av-(.+)$/.exec(base);
  if (ref) {
    var kind = ref[1];
    var rest = ref[2];
    var paths = [];
    if (kind === "genre") {
      var genreMatch = /^(\d+)_([A-Za-z0-9_-]+)$/.exec(rest);
      if (genreMatch) {
        paths.push("/genres/" + genreMatch[1]);
        paths.push("/genres/" +
          encodeURIComponent(b64urlDecode(genreMatch[2])));
      } else {
        paths.push("/genres/" + encodeURIComponent(b64urlDecode(rest)));
      }
    } else {
      var route = { studio: "makers", label: "labels",
        series: "series" }[kind];
      paths.push("/" + route + "/" +
        encodeURIComponent(b64urlDecode(rest)));
    }
    for (var i = 0; i < paths.length; i++) {
      var refProps = avFetchProps(paths[i] +
        (current > 1 ? "?page=" + current : ""));
      if (refProps && Array.isArray(refProps.works)) {
        return avWorksPage(refProps, current);
      }
    }
    return { items: [], hasMore: false };
  }
  // 其他分類（無碼／FC2／排行榜／JavDB id）avbase 模式
  // 唔支援：跌返 JavDB 版 catalog（保留 fallback）。
  return null;
}

function avSearch(page, query) {
  var current = page > 0 ? Math.floor(page) : 1;
  var q = str(query).trim();
  if (!q) return { items: [], hasMore: false };
  var props = avFetchProps("/works?q=" + encodeURIComponent(q) +
    (current > 1 ? "&page=" + current : ""));
  if (!props) return { items: [], hasMore: false };
  return avWorksPage(props, current);
}

// 預告片三路：JavTrailers 砌鏈 -> MGS sync 查鏈 -> 官網
// sample_movie_url；逐路 range 探測 200／206 先出掣。
function avTrailer(work, code) {
  var products = avOwnProducts(work);
  var cids = [];
  products.forEach(function (product) {
    var pid = str(product.product_id).trim().toLowerCase();
    if (/^[a-z0-9]+$/.test(pid) && cids.indexOf(pid) < 0) cids.push(pid);
  });
  var candidates = dmmCidCandidates(code) || [];
  candidates.slice(0, 3).forEach(function (candidate) {
    if (cids.indexOf(candidate.cid) < 0) cids.push(candidate.cid);
  });
  for (var i = 0; i < cids.length && i < 5; i++) {
    var cid = cids[i];
    var url = "https://media.javtrailers.com/hlsvideo/freepv/" +
      cid.charAt(0) + "/" + cid.slice(0, 3) + "/" + cid +
      "/playlist.m3u8";
    if (probeTrailer(url)) {
      return { url: url, kind: "javtrailers" };
    }
  }
  var isMgs = products.some(function (product) {
    return str(product.source) === "mgstage";
  });
  if (isMgs) {
    try {
      var data = apiCall("/avbase/trailer", { code: code });
      var mgsUrl = data && str(data.trailerUrl).trim();
      if (mgsUrl && probeTrailer(mgsUrl)) {
        return { url: mgsUrl, kind: "mgs" };
      }
    } catch (error) {}
  }
  for (var j = 0; j < products.length; j++) {
    var sample = str(products[j].sample_movie_url).trim();
    if (sample && probeTrailer(sample)) {
      return { url: sample, kind: "official" };
    }
  }
  return { url: "", kind: "none" };
}

function avGenreTag(genre) {
  var name = str(genre && genre.name).trim();
  if (!name) return "";
  if (AV_GENRE_EXCLUDE[name]) return "";
  if (/VR|ベスト|総集編|合集|分割|単体作品/.test(name)) return "";
  var chinese = AV_GENRE_ZH[name] || name;
  var id = genre && genre.id !== undefined && genre.id !== null
    ? str(genre.id) : "";
  var refId = id ? "av-" + id + "_" + b64url(name) : "";
  return "genre|" + refId + "|" + chinese;
}

function avDetailWork(sourceId) {
  var sid = str(sourceId).trim();
  var codePart = sid.split("|")[0];
  var code = avCleanCode(codePart);
  var key = "";
  var avAt = sid.indexOf("|av:");
  if (avAt >= 0) key = sid.slice(avAt + 4);
  var props = null;
  var path = "";
  if (key) {
    path = "/works/" + encodeURIComponent(key).replace(/%3A/gi, ":");
    props = avFetchProps(path);
  }
  var work = props && props.work;
  if (!work || typeof work !== "object") {
    // 冇 prefix key／詳情頁 404：搜尋番號精確配對後備。
    var searchProps = avFetchProps(
      "/works?q=" + encodeURIComponent(code));
    var works = searchProps && Array.isArray(searchProps.works)
      ? searchProps.works : [];
    var exact = works.filter(function (row) {
      return avCodeKey(avCleanCode(row && row.work_id)) ===
        avCodeKey(code);
    });
    work = exact[0] || null;
    path = "/works?q=" + encodeURIComponent(code);
    if (work && (str(work.prefix).trim() || str(work.work_id).trim())) {
      // 搜尋結果 works 冇 genres：再入詳情頁攞齊欄位，
      // 失敗就用搜尋嗰份，唔阻詳情顯示。
      try {
        var detailKey = (str(work.prefix).trim()
          ? str(work.prefix).trim() + ":" : "") +
          str(work.work_id).trim();
        var detailPath = "/works/" +
          encodeURIComponent(detailKey).replace(/%3A/gi, ":");
        var detailProps = avFetchProps(detailPath);
        if (detailProps && detailProps.work) {
          work = detailProps.work;
          path = detailPath;
        }
      } catch (error) {}
    }
  }
  return { work: work, code: code, path: path };
}

function avDetail(sourceId) {
  var sid = str(sourceId).trim();
  var actress = /^actress:av-([A-Za-z0-9_-]+)$/.exec(sid);
  if (actress) return avActressDetail(b64urlDecode(actress[1]));
  var found = avDetailWork(sid);
  var work = found.work;
  if (!work) {
    var missing = new Error("找不到这部作品，请稍后再试");
    missing.avbaseKind = "missing";
    throw missing;
  }
  var code = avCleanCode(work.work_id) || found.code;
  var products = avOwnProducts(work);
  var first = products[0] || {};
  var iteminfo = first.iteminfo || {};
  var cover = "";
  var images = [];
  products.forEach(function (product) {
    if (!cover && str(product.image_url).indexOf("https://") === 0) {
      cover = str(product.image_url);
    }
    (Array.isArray(product.sample_image_urls)
      ? product.sample_image_urls : []).forEach(function (sample) {
        var url = str(sample && (sample.l || sample.s)).trim();
        if (url && url !== cover && images.indexOf(url) < 0) {
          images.push(url);
        }
      });
  });
  var maker = str(first.maker && first.maker.name).trim();
  var label = str(first.label && first.label.name).trim();
  var series = str(first.series && first.series.name).trim();
  var director = str(iteminfo.director).trim();
  var releaseDate = avDate(work.min_date) || avDate(first.date);
  var volume = str(iteminfo.volume).trim();
  var lines = [];
  var pushLine = function (labelText, value) {
    if (value) lines.push(labelText + ": " + value);
  };
  pushLine("識別碼", code);
  pushLine("發行日期", releaseDate);
  pushLine("長度", volume ? volume + " 分鐘" : "");
  pushLine("製作商", maker);
  pushLine("發行商", label);
  pushLine("系列", series);
  pushLine("導演", director);
  var tags = [];
  (Array.isArray(work.genres) ? work.genres : []).forEach(
    function (genre) {
      var tag = avGenreTag(genre);
      if (tag && tags.indexOf(tag) < 0) tags.push(tag);
    });
  if (maker) tags.push("studio|av-" + b64url(maker) + "|" + maker);
  if (label) tags.push("label|av-" + b64url(label) + "|" + label);
  if (series) tags.push("series|av-" + b64url(series) + "|" + series);
  if (director) tags.push("director||" + director);
  var castRows = [];
  var castSeen = {};
  var pushCast = function (actor) {
    var name = str(actor && actor.name).trim();
    if (!name || castSeen[name]) return;
    castSeen[name] = true;
    castRows.push({
      name: name,
      avatar: str(actor && actor.image_url).trim(),
      actor: "av-" + b64url(name)
    });
  };
  (Array.isArray(work.casts) ? work.casts : []).forEach(
    function (row) { pushCast(row && row.actor); });
  (Array.isArray(work.actors) ? work.actors : []).forEach(pushCast);
  var trailer = avTrailer(work, code);
  var key = (str(work.prefix).trim()
    ? str(work.prefix).trim() + ":" : "") + str(work.work_id).trim();
  var diagnostic = [
    "source=www.avbase.net",
    "page=public",
    "trailer=" + trailer.kind,
    "tile=none",
    "box=0",
    "cookies=0",
    "expired=0",
    "ua=0",
    "cache=" + (avCacheHit(found.path) ? "1" : "0"),
    "fail=none",
    "probe=none",
    "attempts=none",
    "mode=avbase",
    "stills=" + images.length
  ].join(";");
  var description = lines.join("\n");
  return {
    drama: {
      id: host.dramaId(code),
      source: host.source,
      diagnostic: diagnostic,
      sourceId: code + "|av:" + key,
      title: str(work.title).trim() || code,
      name: str(work.title).trim() || code,
      cover: cover,
      trailerUrl: trailer.url,
      images: images,
      onlineDate: releaseDate,
      tags: tags,
      remark: code,
      badge: code,
      description: description,
      desc: description,
      intro: description,
      cast: castRows,
      totalEpisode: 0
    },
    cast: castRows,
    chapters: []
  };
}

function avActressDetail(name) {
  var props = avTalentProps(name);
  if (!props || !props.talent) {
    throw new Error("找不到这位女优");
  }
  var talent = props.talent;
  var names = avTalentNames(props);
  var primary = talent.primary && str(talent.primary.name).trim()
    ? str(talent.primary.name).trim() : (names[0] || name);
  var meta = talent.meta && typeof talent.meta === "object"
    ? talent.meta : {};
  var basic = meta.basic_info && typeof meta.basic_info === "object"
    ? meta.basic_info : {};
  var lines = [];
  var pushLine = function (labelText, value) {
    var text = str(value).trim();
    if (text && text !== "0") lines.push(labelText + ": " + text);
  };
  var aliases = names.filter(function (alias) {
    return alias !== primary;
  });
  pushLine("別名", aliases.join("、"));
  pushLine("生日", basic.birthday);
  pushLine("身高", basic.height ? str(basic.height).trim() + "cm" : "");
  var bust = str(basic.bust).trim();
  var waist = str(basic.waist).trim();
  var hip = str(basic.hip).trim();
  if (bust || waist || hip) {
    pushLine("三圍", "B" + bust + " W" + waist + " H" + hip +
      (str(basic.cup).trim() ? "（" + str(basic.cup).trim() + "）" : ""));
  }
  pushLine("罩杯", basic.cup);
  pushLine("血型", basic.blood_type);
  pushLine("出生地", basic.prefectures);
  pushLine("愛好", basic.hobby);
  var total = Number(props.total) || 0;
  if (total) pushLine("作品總數", total + " 部");
  var works = Array.isArray(props.works) ? props.works : [];
  var latest = works.length ? avDate(works[0].min_date) : "";
  if (latest) pushLine("最新作日期", latest);
  var description = lines.join("\n");
  var id = "av-" + b64url(primary);
  return {
    drama: {
      id: host.dramaId("actress:" + id),
      source: host.source,
      diagnostic: "source=www.avbase.net;page=public;trailer=none;" +
        "tile=none;box=0;cookies=0;expired=0;ua=0;cache=0;" +
        "fail=none;probe=none;attempts=none;mode=avbase;stills=0",
      sourceId: "actress:" + id,
      title: names.join(", ") || primary,
      name: names.join(", ") || primary,
      // 頭像留空俾前端 gfriends／AVDB 映射優先。
      cover: "",
      trailerUrl: "",
      images: [],
      onlineDate: latest,
      tags: [],
      remark: "",
      badge: "",
      description: description,
      desc: description,
      intro: description,
      cast: [],
      totalEpisode: total
    },
    cast: [],
    chapters: []
  };
}
