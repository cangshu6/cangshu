package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

// fix18：用戶真機 fix17 重新登入保存成功（11 個 Cookie）
// 但詳情仍冇預告片掣。查實 fix17 保存探測只拒「明確
// 匿名」，首頁標記判唔到（unknown）一律放行，保存成功
// 唔等於確認咗登入版；詳情跌 JavBus 後備／匿名版／
// parser 抽唔到直鏈亦全部靜默，用戶同我哋都睇唔到邊步
// 斷。本 test 驗：首頁 unknown 再探登入頁拒絕唔全
// cookie、探測結果交返前端、詳情診斷 token（來源域名／
// 頁面狀態／直鏈來源／cookie 數目）、後備來源診斷、
// 容器 data-src 直鏈形態。fixture 全部假 URL。
type javbusFix18Host struct {
	moduleTestHost
	requests []HTTPRequest
}

func javbusFix18Detail(code, vid string, authed bool) string {
	// 登出連結用單引號絕對 URL、預告片容器用 data-src：
	// fix17 標記 regex 同容器抽取都認唔到嘅形態。
	body := `<html><head><title>` + code + ` 标题 | JavDB</title></head><body>`
	if authed {
		body += `<a href='https://javdb.com/logout'>登出</a>`
	} else {
		body += `<a href='/login'>登入</a>`
	}
	body += `<img src="https://c0.jdbstatic.com/covers/vi/` + vid + `.jpg">` +
		`<div class="panel-block"><strong>番號:</strong> ` + code + `</div>`
	if authed {
		body += `<a class="tile-item" href="#preview-video-box">` +
			`<img src="https://c0.jdbstatic.com/covers/vi/` + vid + `.jpg">` +
			`<span>預告片</span></a>` +
			`<div id="preview-video-box" data-src="https://cdn.example.test/preview/` +
			vid + `.mp4"></div>`
	} else {
		body += `<a class="tile-item" href="/login">` +
			`<img src="https://c0.jdbstatic.com/covers/vi/` + vid + `.jpg">` +
			`<span>預告片</span></a>`
	}
	for _, n := range []string{"0", "1"} {
		body += `<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/` +
			vid + `_l_` + n + `.jpg">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/` + vid +
			`_s_` + n + `.jpg"></a>`
	}
	return body + `</body></html>`
}

func (host *javbusFix18Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	authed := strings.Contains(request.Header["Cookie"], "_jdb_session=logged-in")
	switch {
	case url == "https://javdb.com/":
		// 首頁冇登入／登出標記（形態唔同）：fix17 探測回
		// unknown 照放行保存，係今次症狀嘅放行位。
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><body>首頁</body></html>`)}, nil
	case url == "https://javdb.com/login":
		if authed {
			return HTTPResponse{Status: 200, Body: []byte(
				`<a href='https://javdb.com/logout'>登出</a>`)}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			`<form action="/login"><input type="password"></form>`)}, nil
	case strings.Contains(url, "/v/vid181"):
		if authed && strings.HasPrefix(url, "https://javdb.com/") {
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix18Detail("ABC-181", "vid181", true))}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix18Detail("ABC-181", "vid181", false))}, nil
	case strings.Contains(url, "/v/vid182"),
		strings.Contains(url, "javdb.com/search"),
		strings.Contains(url, "javdb581.com/search"),
		strings.Contains(url, "javdb582.com/search"):
		// 保存 cookie 首頁／登入頁探測都登入版，但詳情同
		// 搜尋三域名都回匿名版（站方唔認呢份 cookie 用喺
		// 詳情）：詳情要跌 JavBus 後備，診斷要講明。
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix18Detail("ABC-182", "vid182", false))}, nil
	case strings.Contains(url, "www.javbus.com/ABC-182"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<h3>ABC-182 标题</h3>` +
				`<a class="bigImage" href="https://www.javbus.com/pics/cover/ab18_b.jpg"></a>` +
				`<div class="col-md-3 info"><p><span class="header">識別碼:</span> ABC-182</p></div>` +
				`<div id="star-div"></div>` +
				`<img src="https://www.javbus.com/pics/sample/ab18_1.jpg">`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix18Provider(t *testing.T, host *javbusFix18Host) Provider {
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

func TestJavBusFix18ProbeUnknownHomepageRechecksLoginPage(t *testing.T) {
	host := &javbusFix18Host{}
	provider := javbusFix18Provider(t, host)
	account, _ := providerAs[AccountProvider](provider)
	ctx := context.Background()

	// 唔全 cookie：首頁判唔到、登入頁出密碼表單＝匿名，
	// 必須拒絕保存（fix17 會放行假報已保存）。
	incomplete, _ := json.Marshal(map[string]string{
		"cookie": "locale=zh-TW; over18=1",
		"ua":     "TestUA/1.0",
	})
	_, err := account.Account(ctx, "setCookies", incomplete)
	if err == nil || !strings.Contains(err.Error(), "未取得登录状态") {
		t.Fatalf("incomplete cookie setCookies err = %v", err)
	}
	if len(host.state["module-javbus-auth"]) != 0 {
		t.Fatal("incomplete cookie must not be persisted")
	}

	// 完整 cookie：登入頁探測到登出標記，保存成功而且
	// 結果帶 probe=authed 交前端顯示已確認。
	complete, _ := json.Marshal(map[string]string{
		"cookie": "_jdb_session=logged-in; locale=zh-TW",
		"ua":     "TestUA/1.0",
	})
	result, err := account.Account(ctx, "setCookies", complete)
	if err != nil {
		t.Fatalf("complete cookie setCookies err = %v", err)
	}
	saved, _ := result.(map[string]any)
	if saved["probe"] != "authed" || saved["cookieCount"] != float64(2) {
		t.Fatalf("setCookies result = %v", saved)
	}
}

func TestJavBusFix18DetailDiagnosticAuthedPage(t *testing.T) {
	host := &javbusFix18Host{}
	provider := javbusFix18Provider(t, host)
	account, _ := providerAs[AccountProvider](provider)
	ctx := context.Background()
	complete, _ := json.Marshal(map[string]string{
		"cookie": "_jdb_session=logged-in; locale=zh-TW; over18=1",
		"ua":     "TestUA/1.0",
	})
	if _, err := account.Account(ctx, "setCookies", complete); err != nil {
		t.Fatal(err)
	}
	detail, _, err := provider.Detail(ctx, "ABC-181|v:vid181")
	if err != nil {
		t.Fatalf("vid181 detail err = %v", err)
	}
	// 容器 data-src 直鏈要抽到，預告片掣先出。
	if detail.TrailerURL != "https://cdn.example.test/preview/vid181.mp4" {
		t.Fatalf("vid181 trailer = %q", detail.TrailerURL)
	}
	// 劇照頭張唔可以係封面（預告片格 covers 縮圖唔入劇照）。
	if len(detail.Images) == 0 || detail.Images[0] == detail.Cover {
		t.Fatalf("vid181 stills = %v cover = %q", detail.Images, detail.Cover)
	}
	for _, want := range []string{
		"source=javdb.com", "page=authed", "trailer=page",
		"tile=authed", "box=1", "cookies=3", "expired=0",
		"ua=1", "cache=0", "fail=none", "stills=2",
	} {
		if !strings.Contains(detail.Diagnostic, want) {
			t.Fatalf("diagnostic %q missing %q", detail.Diagnostic, want)
		}
	}
	// 診斷唔可以含 cookie 內容／直鏈地址。
	if strings.Contains(detail.Diagnostic, "logged-in") ||
		strings.Contains(detail.Diagnostic, "cdn.example") {
		t.Fatalf("diagnostic leaks content: %q", detail.Diagnostic)
	}
	// Go 轉發層清洗：合法 token 原樣過，夾帶字元拒絕。
	if NativeDiagnostic(detail.Diagnostic) != detail.Diagnostic {
		t.Fatal("NativeDiagnostic must keep valid token")
	}
	if NativeDiagnostic("cookies=3; session=abc def") != "" {
		t.Fatal("NativeDiagnostic must reject non-token characters")
	}
}

func TestJavBusFix18DetailDiagnosticFallbackSource(t *testing.T) {
	host := &javbusFix18Host{}
	provider := javbusFix18Provider(t, host)
	ctx := context.Background()
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in; locale=zh-TW",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
	})
	host.state["module-javbus-auth"] = saved

	// JavDB 詳情三域名帶 cookie 都匿名版：fix20 搬機
	// 唔帶 cookie 匿名再試出到 JavDB 公開詳情，診斷
	// 講明匿名版＋逐域名嘗試，唔好靜默冇掣。
	detail, _, err := provider.Detail(ctx, "ABC-182|v:vid182")
	if err != nil {
		t.Fatalf("vid182 detail err = %v", err)
	}
	if detail.TrailerURL != "" {
		t.Fatalf("vid182 trailer = %q, want empty", detail.TrailerURL)
	}
	for _, want := range []string{
		"source=javdb.com", "page=anon", "trailer=none",
		"cookies=2", "javdb.com-anonpage", "javdb.com-anon",
	} {
		if !strings.Contains(detail.Diagnostic, want) {
			t.Fatalf("diagnostic %q missing %q", detail.Diagnostic, want)
		}
	}
}
