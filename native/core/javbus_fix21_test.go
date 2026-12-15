package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
)

// fix21：用戶真機診斷詳情來源 javdb.com、登入版、預告片
// 容器有、保存探測已確認，但預告片直鏈未取得；Edge
// Network 實證預告片係 JavDB 自存 HLS（h1.hnhr01.com、
// /preview_videos/.../*.mp4/seg-...ts?sign=...&t=...、
// HLS player chunk），舊 parser 只抽 #preview-video-box
// 內 video/source src/data-src，抽唔到 HLS playlist。
// 同期有碼／無碼／女優列表得一頁（之前正常）：hasMore
// 只認一種分頁 href 形態，認唔到就判 false，Go 目錄
// 快取再用舊 state.HasMore 覆蓋新值毒住。
// 本 test 驗：容器 data-* HLS、頁尾 script JSON 逃逸
// HLS、.ts 分段唔誤抽、劇照頭張唔重複封面、有碼／
// 無碼／女優／排行榜／搜尋第二頁（滿頁無分頁連結都
// hasMore）、API 回滿頁 hasMore=false 兜底。假 URL。
type javbusFix21Host struct {
	moduleTestHost
}

func javbusFix21List(prefix string, page int, count int) string {
	var body strings.Builder
	body.WriteString(`<html><body><a href="/logout">登出</a>`)
	for i := 0; i < count; i++ {
		n := (page-1)*count + i + 1
		fmt.Fprintf(&body,
			`<a href="/v/%s%03d" class="box"><div class="cover">`+
				`<img src="https://c0.jdbstatic.com/covers/xx/%s%03d.jpg"></div>`+
				`<div class="video-title"><strong>%s-%03d</strong> 标题</div>`+
				`<div class="meta">2026-01-01</div></a>`,
			prefix, n, prefix, n, strings.ToUpper(prefix), n)
	}
	return body.String() + `</body></html>`
}

func javbusFix21Actresses(page int, count int) string {
	var body strings.Builder
	body.WriteString(`<html><body><a href="/logout">登出</a>`)
	for i := 0; i < count; i++ {
		n := (page-1)*count + i + 1
		fmt.Fprintf(&body,
			`<a href="/actors/A%03d" title="女优%03d">`+
				`<img class="avatar" src="https://c0.jdbstatic.com/avatars/a/a%03d.jpg">`+
				`<strong>女优%03d</strong></a>`, n, n, n, n)
	}
	return body.String() + `</body></html>`
}

func javbusFix21Detail(code, vid, container string) string {
	return `<html><head><title>` + code + ` 标题 | JavDB</title>` +
		`<meta property="og:image" content="https://c0.jdbstatic.com/covers/vi/` +
		vid + `.jpg"></head><body>` +
		`<a href="/logout">登出</a>` +
		`<img src="https://c0.jdbstatic.com/covers/vi/` + vid + `.jpg">` +
		`<div class="panel-block"><strong>番號:</strong> ` + code + `</div>` +
		`<a class="tile-item" href="#preview-video-box">` +
		`<img src="https://c0.jdbstatic.com/samples/vi/` + vid + `_s_0.jpg">` +
		`<span>預告片</span></a>` +
		container +
		`<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/` +
		vid + `_l_0.jpg"><img src="https://c0.jdbstatic.com/samples/vi/` +
		vid + `_s_0.jpg"></a>` +
		`<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/` +
		vid + `_l_1.jpg"><img src="https://c0.jdbstatic.com/samples/vi/` +
		vid + `_s_1.jpg"></a>` +
		`<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/` +
		vid + `_l_2.jpg"><img src="https://c0.jdbstatic.com/samples/vi/` +
		vid + `_s_2.jpg"></a>` +
		`</body></html>`
}

func (host *javbusFix21Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	page2 := strings.Contains(url, "page=2")
	switch {
	case strings.Contains(url, "sync.happyav.eu.org/javdb/catalog"):
		// API 通道：滿頁 24 項但 hasMore=false（中間層舊版
		// 分頁認唔到形態），App 兜底唔可以得一頁。
		var body map[string]any
		_ = json.Unmarshal(request.Body, &body)
		page := int(body["page"].(float64))
		items := make([]map[string]any, 0, 24)
		for i := 0; i < 24; i++ {
			n := (page-1)*24 + i + 1
			items = append(items, map[string]any{
				"id": fmt.Sprintf("javbus:API-%03d", n), "source": "javbus",
				"sourceId": fmt.Sprintf("API-%03d|v:api%03d", n, n),
				"title":    "标题", "name": "标题",
				"cover": "https://c0.jdbstatic.com/covers/ap/api.jpg",
				"tags":  []string{}, "remark": fmt.Sprintf("API-%03d", n),
			})
		}
		raw, _ := json.Marshal(map[string]any{
			"items": items, "hasMore": false,
			"apiMeta": map[string]any{"geoBlocked": false, "scope": "acct:1"},
		})
		return HTTPResponse{Status: 200, Body: raw}, nil
	case strings.Contains(url, "/v/vid211"):
		// 容器 data-* 屬性放 HLS playlist（video 冇 src）。
		return HTTPResponse{Status: 200, Body: []byte(javbusFix21Detail(
			"ABC-211", "vid211",
			`<div id="preview-video-box" `+
				`data-preview-video-hls-value="https://h1.example.test/preview_videos/ab/vid211.mp4/index.m3u8?sign=abc&amp;t=123">`+
				`<video controls poster="https://c0.jdbstatic.com/covers/vi/vid211.jpg"></video></div>`))}, nil
	case strings.Contains(url, "/v/vid212"):
		// 容器空 video，playlist 喺頁尾 script JSON（逃逸
		// 斜線＋\u0026），.ts 分段 URL 排喺 playlist 前面
		// 都唔可以誤抽分段／截斷 mp4 前半截。
		return HTTPResponse{Status: 200, Body: []byte(javbusFix21Detail(
			"ABC-212", "vid212",
			`<div id="preview-video-box"><video controls></video></div>`+
				`<script>var seg="https://h1.example.test/preview_videos/ab/vid212.mp4/seg-1-v1-a1.ts?sign=x&t=1";`+
				`var cfg={"hls":"https:\/\/h1.example.test\/preview_videos\/ab\/vid212.mp4\/index.m3u8?sign=s\u0026t=9"};</script>`))}, nil
	case strings.Contains(url, "/actors/censored"):
		if page2 {
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix21Actresses(2, 24))}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix21Actresses(1, 24))}, nil
	case strings.Contains(url, "/rankings/movies"):
		// 排行榜真站單頁冇分頁連結、唔行滿頁兜底；有分頁
		// 連結嗰陣（TOP250 形態）第二頁要攞到。
		if page2 {
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix21List("rnk", 2, 24))}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			strings.Replace(javbusFix21List("rnk", 1, 24),
				`</body>`, `<nav class="pagination"><a href="/rankings/movies?p=daily&amp;t=censored&amp;page=2">2</a></nav></body>`, 1))}, nil
	case strings.Contains(url, "/search?q="):
		if page2 {
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix21List("src", 2, 24))}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix21List("src", 1, 24))}, nil
	case strings.Contains(url, "/uncensored"):
		if page2 {
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix21List("unc", 2, 24))}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix21List("unc", 1, 24))}, nil
	case strings.Contains(url, "/censored"):
		// 第一頁滿頁但冇分頁連結（真機退步形態）；第二頁
		// 分頁連結單引號 page=3。
		if page2 {
			return HTTPResponse{Status: 200, Body: []byte(
				strings.Replace(javbusFix21List("cen", 2, 24),
					`</body>`, `<nav class="pagination"><a href='/censored?page=3'>3</a></nav></body>`, 1))}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix21List("cen", 1, 24))}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix21Provider(t *testing.T, host *javbusFix21Host, api bool) Provider {
	t.Helper()
	if host.state == nil {
		host.state = map[string][]byte{}
	}
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in; locale=zh-TW",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
		"probe":   "authed",
	})
	host.state["module-javbus-auth"] = saved
	if api {
		token, _ := json.Marshal(map[string]string{
			"token": "test-token", "serverUrl": "https://sync.happyav.eu.org",
		})
		host.state["module-javbus-api"] = token
	}
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	return module.provider(host)
}

func TestJavBusFix21TrailerHLSContainerDataAttr(t *testing.T) {
	host := &javbusFix21Host{}
	provider := javbusFix21Provider(t, host, false)
	detail, _, err := provider.Detail(context.Background(), "ABC-211|v:vid211")
	if err != nil {
		t.Fatalf("detail err = %v", err)
	}
	want := "https://h1.example.test/preview_videos/ab/vid211.mp4/index.m3u8?sign=abc&t=123"
	if detail.TrailerURL != want {
		t.Fatalf("trailer = %q, want %q", detail.TrailerURL, want)
	}
	for _, token := range []string{
		"page=authed", "trailer=page", "tile=authed", "box=1",
	} {
		if !strings.Contains(detail.Diagnostic, token) {
			t.Fatalf("diagnostic %q missing %q", detail.Diagnostic, token)
		}
	}
	// 劇照頭張唔可以係封面／預告片縮圖 _l_0。
	if len(detail.Images) == 0 || detail.Images[0] == detail.Cover ||
		strings.Contains(detail.Images[0], "_l_0") {
		t.Fatalf("stills = %v cover = %q", detail.Images, detail.Cover)
	}
}

func TestJavBusFix21TrailerHLSScriptJSON(t *testing.T) {
	host := &javbusFix21Host{}
	provider := javbusFix21Provider(t, host, false)
	detail, _, err := provider.Detail(context.Background(), "ABC-212|v:vid212")
	if err != nil {
		t.Fatalf("detail err = %v", err)
	}
	want := "https://h1.example.test/preview_videos/ab/vid212.mp4/index.m3u8?sign=s&t=9"
	if detail.TrailerURL != want {
		t.Fatalf("trailer = %q, want %q", detail.TrailerURL, want)
	}
	if len(detail.Images) == 0 || detail.Images[0] == detail.Cover {
		t.Fatalf("stills = %v cover = %q", detail.Images, detail.Cover)
	}
}

func TestJavBusFix21CatalogSecondPages(t *testing.T) {
	for _, category := range []string{
		"censored", "uncensored", "actresses", "rank:daily",
	} {
		host := &javbusFix21Host{}
		provider := javbusFix21Provider(t, host, false)
		ctx := context.Background()
		first, hasMore, err := provider.CatalogPage(ctx, 1, category)
		if err != nil || len(first) != 24 || !hasMore {
			t.Fatalf("%s page1 items=%d hasMore=%v err=%v",
				category, len(first), hasMore, err)
		}
		second, hasMore, err := provider.CatalogPage(ctx, 2, category)
		// 排行榜真站單頁：第二頁攞到但冇分頁連結就停，
		// 唔行滿頁兜底碌重複頁；其餘列表滿頁照有下一頁。
		wantMore := category != "rank:daily"
		if err != nil || len(second) != 24 || hasMore != wantMore {
			t.Fatalf("%s page2 items=%d hasMore=%v err=%v",
				category, len(second), hasMore, err)
		}
		if first[0].ID == second[0].ID {
			t.Fatalf("%s page2 repeats page1: %q", category, second[0].ID)
		}
		var sawPage2 bool
		for _, request := range host.requests {
			if strings.Contains(request.URL, "page=2") {
				sawPage2 = true
			}
		}
		if !sawPage2 {
			t.Fatalf("%s page2 request missing page=2", category)
		}
	}
}

func TestJavBusFix21SearchSecondPage(t *testing.T) {
	host := &javbusFix21Host{}
	provider := javbusFix21Provider(t, host, false)
	searcher, ok := providerAs[Searcher](provider)
	if !ok {
		t.Fatal("provider has no search")
	}
	ctx := context.Background()
	first, hasMore, err := searcher.Search(ctx, 1, "ABC")
	if err != nil || len(first) != 24 || !hasMore {
		t.Fatalf("search page1 items=%d hasMore=%v err=%v",
			len(first), hasMore, err)
	}
	second, hasMore, err := searcher.Search(ctx, 2, "ABC")
	if err != nil || len(second) != 24 || !hasMore {
		t.Fatalf("search page2 items=%d hasMore=%v err=%v",
			len(second), hasMore, err)
	}
	if first[0].ID == second[0].ID {
		t.Fatalf("search page2 repeats page1: %q", second[0].ID)
	}
}

func TestJavBusFix21ApiCatalogFullPageHasMore(t *testing.T) {
	host := &javbusFix21Host{}
	provider := javbusFix21Provider(t, host, true)
	ctx := context.Background()
	first, hasMore, err := provider.CatalogPage(ctx, 1, "censored")
	if err != nil || len(first) != 24 || !hasMore {
		t.Fatalf("api page1 items=%d hasMore=%v err=%v",
			len(first), hasMore, err)
	}
	second, hasMore, err := provider.CatalogPage(ctx, 2, "censored")
	if err != nil || len(second) != 24 || !hasMore {
		t.Fatalf("api page2 items=%d hasMore=%v err=%v",
			len(second), hasMore, err)
	}
	if first[0].ID == second[0].ID {
		t.Fatalf("api page2 repeats page1: %q", second[0].ID)
	}
}

// Go 目錄快取：舊 state.HasMore=false 唔可以毒住新攞到
// 嘅 hasMore=true（列表永遠得一頁）。
func TestCatalogCacheStaleHasMoreDoesNotPoison(t *testing.T) {
	engine := &nativeEngine{
		downloader:     &Downloader{},
		cacheDirectory: t.TempDir(),
		catalogs: map[string][]LibraryDrama{
			"javbus|censored": {{ID: "javbus:ABC-001"}},
		},
		catalogStates: map[string]nativeCatalogState{
			"javbus|censored": {Page: 3, HasMore: false},
		},
	}
	result := nativeCatalogResult{
		Items:   []LibraryDrama{{ID: "javbus:ABC-001"}},
		Page:    1,
		HasMore: true,
	}
	if err := engine.saveCatalogCache("javbus|censored", &result); err != nil {
		t.Fatal(err)
	}
	if !result.HasMore {
		t.Fatal("stale state.HasMore=false poisoned fresh hasMore=true")
	}
	if result.Page != 3 {
		t.Fatalf("page = %d, want accumulated 3", result.Page)
	}
}
