package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"testing"
)

// fix15：
// 1) 登入後冇預告片——JS provider 多 VM instance 輪用，
//    fix14 登入狀態 cache 喺 instance 記憶體，setCookies 只
//    更新一個 instance，其餘 instance 繼續匿名＋匿名頁面
//    快取，詳情冇 previewVideo endpoint。修法每次重讀
//    state、轉換清快取；本 test 模擬「另一 instance 已保存
//    登入」（直接寫 state），本 instance 之前已匿名載入過
//    同一詳情（有快取），之後詳情必須帶 cookie 重新攞頁
//    並出到預告片直鏈。
// 2) 排行榜唔會轉頁——除 TOP250 外全部 single、TOP250
//    冇 page 參數。全部改真分頁，hasMore 跟分頁連結。
type javbusFix15Host struct {
	moduleTestHost
	requests  []HTTPRequest
	rateLimit bool
}

func javbusFix15List(code, vid string, nextPage int) string {
	body := `<a href="/v/` + vid + `" class="box"><div class="cover">` +
		`<img src="https://c0.jdbstatic.com/covers/xx/` + vid + `.jpg"></div>` +
		`<div class="video-title"><strong>` + code + `</strong> title</div>` +
		`<div class="meta">2026-12-01</div></a>`
	if nextPage > 0 {
		body += `<nav class="pagination"><a href="?page=` +
			string(rune('0'+nextPage)) + `">下一頁</a></nav>`
	}
	return body
}

func (host *javbusFix15Host) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	authed := strings.Contains(request.Header["Cookie"], "_jdb_session=logged-in")
	switch {
	case strings.Contains(url, "/v/vid15/preview_stream"):
		// 登入 cookie＋CSRF＋XHR header 齊先回直鏈，同網頁
		// JS startPreview 同一方法。
		if !authed || request.Header["X-CSRF-Token"] != "csrf-15" ||
			request.Header["X-Requested-With"] != "XMLHttpRequest" {
			return HTTPResponse{Status: 403}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			`{"url":"https://c0.jdbstatic.com/previews/vi/vid15.m3u8?sig=ok"}`)}, nil
	case strings.Contains(url, "/v/vid15"):
		head := `<html><head><title>ABC-015 标题 | JavDB</title>` +
			`<meta name="csrf-token" content="csrf-15" /></head><body>` +
			`<img src="https://c0.jdbstatic.com/covers/vi/vid15.jpg">` +
			`<div class="panel-block"><strong>番號:</strong> ABC-015</div>`
		if authed {
			// data-target 形態（fix14 regex 認唔到嗰種）。
			head += `<div data-target="previewVideo" ` +
				`data-url="/v/vid15/preview_stream">` +
				`<img src="https://c0.jdbstatic.com/samples/vi/vid15_s_0.jpg">` +
				`<span>預告片</span></div>`
		} else {
			head += `<a data-auth-open="signin" href="/login">預告片</a>`
		}
		head += `<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/vid15_l_1.jpg">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/vid15_s_1.jpg"></a>` +
			`<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/vid15_l_2.jpg">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/vid15_s_2.jpg"></a>` +
			`</body></html>`
		return HTTPResponse{Status: 200, Header: http.Header{
			"Set-Cookie": []string{"_jdb_session=anon; Path=/; HttpOnly"},
		}, Body: []byte(head)}, nil
	case strings.Contains(url, "/v/vid16"):
		// 冇預告片格：samples _0 係真劇照，必須保留做第一張。
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><head><title>ABC-016 标题 | JavDB</title></head><body>` +
				`<img src="https://c0.jdbstatic.com/covers/vi/vid16.jpg">` +
				`<div class="panel-block"><strong>番號:</strong> ABC-016</div>` +
				`<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/vid16_l_0.jpg">` +
				`<img src="https://c0.jdbstatic.com/samples/vi/vid16_s_0.jpg"></a>` +
				`<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/vid16_l_1.jpg">` +
				`<img src="https://c0.jdbstatic.com/samples/vi/vid16_s_1.jpg"></a>` +
				`</body></html>`)}, nil
	case strings.Contains(url, "fc2db.net/works"):
		// fix25：FC2 行 fc2db。
		if host.rateLimit {
			return HTTPResponse{Status: 200, Body: []byte(
				`<html><body>fc2db 少々お待ちください</body></html>`)}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			`<html>fc2db<a href="https://fc2db.net/work/1234567/">` +
				`<img class="wp-post-image" src="https://img.fc2db.net/1.jpg">` +
				`<div class="line-clamp-2">作品</div></a></html>`)}, nil
	case strings.Contains(url, "/fc2"):
		if host.rateLimit {
			// 真機限流頁：200 回「正在處理的請求較多」訊息，
			// 唔係 429/503 狀態碼。
			return HTTPResponse{Status: 200, Body: []byte(
				`<html><body>正在處理的請求較多，請稍後再試</body></html>`)}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix15List("FC2-001", "fc2vid15", 0))}, nil
	case strings.Contains(url, "/rankings/"):
		// 排行榜分頁 fixture：第 1 頁有 page=2 連結，第 2 頁
		// 唔同作品＋page=3 連結，第 3 頁冇下一頁連結。
		switch {
		case strings.Contains(url, "page=3"):
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix15List("RANK-003", "rankvid3", 0))}, nil
		case strings.Contains(url, "page=2"):
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix15List("RANK-002", "rankvid2", 3))}, nil
		default:
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix15List("RANK-001", "rankvid1", 2))}, nil
		}
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix15Provider(t *testing.T, host *javbusFix15Host) Provider {
	t.Helper()
	if host.state == nil {
		host.state = map[string][]byte{}
	}
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	return module.provider(host)
}

func TestJavBusFix15LoginSavedByOtherInstanceShowsTrailer(t *testing.T) {
	host := &javbusFix15Host{}
	provider := javbusFix15Provider(t, host)
	ctx := context.Background()

	// 登入前先開一次詳情：匿名頁入快取、冇預告片（正常）。
	detail, _, err := provider.Detail(ctx, "ABC-015|v:vid15")
	if err != nil {
		t.Fatalf("anonymous detail err=%v", err)
	}
	if detail.TrailerURL != "" {
		t.Fatalf("anonymous trailer = %q, want empty", detail.TrailerURL)
	}

	// 模擬 setCookies 喺另一個 VM instance 執行：state 已
	// 保存登入，但本 instance 記憶體仲係匿名＋匿名快取。
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in; locale=zh",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
	})
	host.state["module-javbus-auth"] = saved
	host.requests = nil

	detail, _, err = provider.Detail(ctx, "ABC-015|v:vid15")
	if err != nil {
		t.Fatalf("logged-in detail err=%v", err)
	}
	if detail.TrailerURL != "" { // fix23 登入都唔用 JavDB 預告
		t.Fatalf("logged-in trailer = %q", detail.TrailerURL)
	}
	// 劇照唔含預告片縮圖 _l_0（同封面重複嗰張），只出真劇照。
	if len(detail.Images) != 2 ||
		detail.Images[0] != "https://c0.jdbstatic.com/samples/vi/vid15_l_1.jpg" ||
		detail.Images[1] != "https://c0.jdbstatic.com/samples/vi/vid15_l_2.jpg" {
		t.Fatalf("logged-in stills = %v", detail.Images)
	}
	// 詳情頁必須重新攞（唔用匿名快取）而且帶登入 cookie；
	// fix23 預告片唔行 JavDB preview endpoint。
	sawDetail, sawPreview := false, true
	for _, request := range host.requests {
		if strings.HasSuffix(request.URL, "/v/vid15") {
			sawDetail = true
			if !strings.Contains(request.Header["Cookie"], "_jdb_session=logged-in") {
				t.Fatalf("detail request missing login cookie: %v", request.Header)
			}
		}
		if strings.Contains(request.URL, "preview_stream") {
			sawPreview = true
		}
	}
	if !sawDetail || !sawPreview {
		t.Fatalf("detail refetch=%v preview=%v requests=%v", sawDetail, sawPreview, host.requests)
	}

	// 登出（state 清走）後即刻返匿名，唔出預告片死掣。
	delete(host.state, "module-javbus-auth")
	detail, _, err = provider.Detail(ctx, "ABC-015|v:vid15")
	if err != nil {
		t.Fatalf("logged-out detail err=%v", err)
	}
	if detail.TrailerURL != "" {
		t.Fatalf("logged-out trailer = %q, want empty", detail.TrailerURL)
	}
	// 匿名預告片格（登入牆）一樣唔可以將 _l_0 當劇照。
	for _, image := range detail.Images {
		if strings.Contains(image, "_l_0.jpg") {
			t.Fatalf("anonymous stills contain preview thumb: %v", detail.Images)
		}
	}

	// 冇預告片嘅作品：第一張真劇照 _l_0 保留，唔盲刪。
	detail, _, err = provider.Detail(ctx, "ABC-016|v:vid16")
	if err != nil {
		t.Fatalf("no-preview detail err=%v", err)
	}
	if len(detail.Images) != 2 ||
		detail.Images[0] != "https://c0.jdbstatic.com/samples/vi/vid16_l_0.jpg" {
		t.Fatalf("no-preview stills = %v", detail.Images)
	}
}

func TestJavBusFix15RankingPagination(t *testing.T) {
	host := &javbusFix15Host{}
	provider := javbusFix15Provider(t, host)
	ctx := context.Background()
	// 登入榜單（熱播／TOP250／無碼榜／FC2榜）同公開榜單
	// （有碼日週月／FANZA）全部要碌到下一頁。
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
	})
	host.state["module-javbus-auth"] = saved

	for _, category := range []string{
		"rank:daily", "rank:weekly", "rank:monthly", "rank:fanza",
		"rank:playback", "rank:top",
		"rank:uncensored-daily", "rank:fc2-monthly",
	} {
		host.requests = nil
		page1, more1, err := provider.CatalogPage(ctx, 1, category)
		if err != nil || len(page1) != 1 || !more1 {
			t.Fatalf("%s page1 = %d items more=%v err=%v", category, len(page1), more1, err)
		}
		page2, more2, err := provider.CatalogPage(ctx, 2, category)
		if err != nil || len(page2) != 1 || !more2 {
			t.Fatalf("%s page2 = %d items more=%v err=%v", category, len(page2), more2, err)
		}
		if page1[0].ID == page2[0].ID {
			t.Fatalf("%s page2 repeated page1 item %q", category, page2[0].ID)
		}
		page3, more3, err := provider.CatalogPage(ctx, 3, category)
		if err != nil || len(page3) != 1 || more3 {
			t.Fatalf("%s page3 = %d items more=%v err=%v", category, len(page3), more3, err)
		}
		joined := ""
		for _, request := range host.requests {
			joined += request.URL + "\n"
		}
		if !strings.Contains(joined, "page=2") || !strings.Contains(joined, "page=3") {
			t.Fatalf("%s requests missing page params:\n%s", category, joined)
		}
	}
}

func TestJavBusFix15RateLimitNoStormAndCacheFallback(t *testing.T) {
	host := &javbusFix15Host{}
	provider := javbusFix15Provider(t, host)
	ctx := context.Background()
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
	})
	host.state["module-javbus-auth"] = saved

	// 先成功攞一次 FC2 列表入快取；之後站方限流，同一
	// 列表照出快取、唔再打站（唔成版載入失敗）。
	items, _, err := provider.CatalogPage(ctx, 1, "fc2")
	if err != nil || len(items) != 1 {
		t.Fatalf("fc2 items=%v err=%v", items, err)
	}
	host.rateLimit = true
	host.requests = nil
	items, _, err = provider.CatalogPage(ctx, 1, "fc2")
	if err != nil || len(items) != 1 {
		t.Fatalf("cached fc2 items=%v err=%v", items, err)
	}
	if len(host.requests) != 0 {
		t.Fatalf("cached catalog must not hit network: %v", host.requests)
	}

	// 未快取路徑撞限流頁：一輪最多三個域名請求，唔退避
	// 重打風暴；錯誤講明限流，唔誤報冇內容。
	host.requests = nil
	if _, _, err := provider.CatalogPage(ctx, 2, "fc2"); err == nil ||
		!strings.Contains(err.Error(), "暂时无法取得") {
		t.Fatalf("rate limit err=%v", err)
	}
	dbRequests := 0
	for _, request := range host.requests {
		if strings.Contains(request.URL, "javdb") {
			dbRequests++
		}
	}
	if dbRequests > 3 {
		t.Fatalf("rate limit request storm: %d requests", dbRequests)
	}
	// 冷卻期內再撳：零新請求，直接限流錯誤俾用戶稍後重試。
	host.requests = nil
	if _, _, err := provider.CatalogPage(ctx, 2, "fc2"); err == nil ||
		!strings.Contains(err.Error(), "暂时无法取得") {
		t.Fatalf("cooldown err=%v", err)
	}
	if len(host.requests) != 0 {
		t.Fatalf("cooldown must not hit network: %v", host.requests)
	}
}
