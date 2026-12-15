package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

// fix17：用戶真機 fix16 登入後詳情冇預告片、劇照頭兩張
// 重複封面，即攞到匿名版詳情。根源鏈：擷取唔全嘅 cookie
// （HttpOnly session 冇攞到）照存照報已登入、鏡像唔認主域
// cookie 回匿名版照收照快取、匿名快取同登入版共用 key。
// 本 test 驗：保存驗證拒絕匿名 cookie、匿名版頁面唔收
// 唔快取、匿名快取唔污染登入版、預告片格 covers 縮圖
// 嗰陣 samples _l_0 唔入劇照。fixture 全部假 URL。
type javbusFix17Host struct {
	moduleTestHost
	requests []HTTPRequest
	mainWall bool
}

func javbusFix17Detail(code, vid string, authed bool) string {
	body := `<html><head><title>` + code + ` 标题 | JavDB</title></head><body>`
	if authed {
		body += `<a href="/logout">登出</a>`
	} else {
		body += `<a href="/login">登入</a>`
	}
	body += `<img src="https://c0.jdbstatic.com/covers/vi/` + vid + `.jpg">` +
		`<div class="panel-block"><strong>番號:</strong> ` + code + `</div>`
	if authed {
		// 預告片格縮圖係 covers 形態（唔係 samples _0），
		// 容器內嵌直鏈（fix16 形態）。
		body += `<a class="tile-item" href="#preview-video-box">` +
			`<img src="https://c0.jdbstatic.com/covers/vi/` + vid + `.jpg">` +
			`<span>預告片</span></a>` +
			`<div id="preview-video-box"><video controls ` +
			`src="https://cdn.example.test/preview/` + vid + `.mp4"></video></div>`
	} else {
		body += `<a class="tile-item" href="/login">` +
			`<img src="https://c0.jdbstatic.com/covers/vi/` + vid + `.jpg">` +
			`<span>預告片</span></a>`
	}
	for _, n := range []string{"0", "1", "2"} {
		body += `<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/` +
			vid + `_l_` + n + `.jpg">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/` + vid +
			`_s_` + n + `.jpg"></a>`
	}
	return body + `</body></html>`
}

func (host *javbusFix17Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	authed := strings.Contains(request.Header["Cookie"], "_jdb_session=logged-in")
	switch {
	case url == "https://javdb.com/":
		if authed {
			return HTTPResponse{Status: 200, Body: []byte(
				`<a href="/logout">登出</a>`)}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/login">登入</a>`)}, nil
	case strings.Contains(url, "/v/vid171"):
		// 主域認 cookie 出登入版；鏡像唔認，回匿名版。
		if authed && strings.HasPrefix(url, "https://javdb.com/") {
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix17Detail("ABC-171", "vid171", true))}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix17Detail("ABC-171", "vid171", false))}, nil
	case strings.Contains(url, "/v/vid172"):
		if host.mainWall && strings.HasPrefix(url, "https://javdb.com/") {
			return HTTPResponse{Status: 403}, errors.New("HTTP 403")
		}
		if authed && strings.HasPrefix(url, "https://javdb.com/") {
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix17Detail("ABC-172", "vid172", true))}, nil
		}
		// 鏡像唔認主域 cookie：匿名版。
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix17Detail("ABC-172", "vid172", false))}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix17Provider(t *testing.T, host *javbusFix17Host) Provider {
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

func TestJavBusFix17IncompleteCookieRejectedAtSave(t *testing.T) {
	host := &javbusFix17Host{}
	provider := javbusFix17Provider(t, host)
	account, _ := providerAs[AccountProvider](provider)
	ctx := context.Background()

	// 擷取唔全：只有 locale，冇 HttpOnly session。
	incomplete, _ := json.Marshal(map[string]string{
		"cookie": "locale=zh-TW",
		"ua":     "TestUA/1.0",
	})
	_, err := account.Account(ctx, "setCookies", incomplete)
	if err == nil || !strings.Contains(err.Error(), "未取得登录状态") {
		t.Fatalf("incomplete cookie setCookies err = %v", err)
	}
	if len(host.state["module-javbus-auth"]) != 0 {
		t.Fatal("incomplete cookie must not be persisted")
	}
	status, err := account.Account(ctx, "", nil)
	if err != nil || status.(map[string]any)["loggedIn"] != false {
		t.Fatalf("status after rejected save = %v, %v", status, err)
	}

	// 完整 cookie（連 HttpOnly session）：保存成功，
	// 詳情帶 cookie 出預告片，劇照唔含 _l_0 封面。
	complete, _ := json.Marshal(map[string]string{
		"cookie": "_jdb_session=logged-in; locale=zh-TW",
		"ua":     "TestUA/1.0",
	})
	if _, err := account.Account(ctx, "setCookies", complete); err != nil {
		t.Fatalf("complete cookie setCookies err = %v", err)
	}
	detail, _, err := provider.Detail(ctx, "ABC-171|v:vid171")
	if err != nil {
		t.Fatalf("vid171 detail err = %v", err)
	}
	if detail.TrailerURL != "https://cdn.example.test/preview/vid171.mp4" {
		t.Fatalf("vid171 trailer = %q", detail.TrailerURL)
	}
	// _l_0 係真劇照照保留（fix5 ZN3EA 實證）；預告片格
	// 本身（covers 縮圖）唔入劇照。
	if len(detail.Images) != 3 ||
		detail.Images[0] != "https://c0.jdbstatic.com/samples/vi/vid171_l_0.jpg" ||
		detail.Images[2] != "https://c0.jdbstatic.com/samples/vi/vid171_l_2.jpg" {
		t.Fatalf("vid171 stills = %v", detail.Images)
	}
	// 詳情請求必須帶完整 cookie 去主域。
	found := false
	for _, request := range host.requests {
		if strings.Contains(request.URL, "javdb.com/v/vid171") &&
			strings.Contains(request.Header["Cookie"], "_jdb_session=logged-in") {
			found = true
		}
	}
	if !found {
		t.Fatal("detail request did not carry login cookie to main domain")
	}
}

func TestJavBusFix17AnonymousCacheDoesNotPolluteLoggedIn(t *testing.T) {
	host := &javbusFix17Host{}
	provider := javbusFix17Provider(t, host)
	ctx := context.Background()

	// 登入前開詳情：匿名版入快取、冇預告片（正常）。
	detail, _, err := provider.Detail(ctx, "ABC-171|v:vid171")
	if err != nil {
		t.Fatalf("anonymous detail err = %v", err)
	}
	if detail.TrailerURL != "" {
		t.Fatalf("anonymous trailer = %q, want empty", detail.TrailerURL)
	}

	// 另一 instance 保存登入（直接寫 state），本 instance
	// 唔可以再出匿名快取，必須帶 cookie 重新攞登入版。
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in; locale=zh-TW",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
	})
	host.state["module-javbus-auth"] = saved
	detail, _, err = provider.Detail(ctx, "ABC-171|v:vid171")
	if err != nil {
		t.Fatalf("logged-in detail err = %v", err)
	}
	if detail.TrailerURL != "https://cdn.example.test/preview/vid171.mp4" {
		t.Fatalf("logged-in trailer = %q (anonymous cache pollution?)",
			detail.TrailerURL)
	}
}

func TestJavBusFix17MirrorAnonymousPageNotAccepted(t *testing.T) {
	host := &javbusFix17Host{mainWall: true}
	provider := javbusFix17Provider(t, host)
	account, _ := providerAs[AccountProvider](provider)
	ctx := context.Background()
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in; locale=zh-TW",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
	})
	host.state["module-javbus-auth"] = saved

	// 主域 403、鏡像回匿名版：唔可以當登入版詳情出。
	// fix20 搬機：唔帶 cookie 匿名再試出公開詳情，
	// 診斷標明匿名版、冇預告片掣，唔冒充登入版；
	// 登入狀態唔誤標過期。
	detail, _, err := provider.Detail(ctx, "ABC-172|v:vid172")
	if err != nil {
		t.Fatalf("mirror anonymous detail err = %v", err)
	}
	if detail.TrailerURL != "" ||
		!strings.Contains(detail.Diagnostic, "page=anon") ||
		!strings.Contains(detail.Diagnostic, "anonpage") {
		t.Fatalf("mirror anonymous detail trailer=%q diagnostic=%q",
			detail.TrailerURL, detail.Diagnostic)
	}
	status, err := account.Account(ctx, "", nil)
	if err != nil || status.(map[string]any)["loggedIn"] != true ||
		status.(map[string]any)["expired"] != false {
		t.Fatalf("status after mirror anon = %v, %v", status, err)
	}
}
