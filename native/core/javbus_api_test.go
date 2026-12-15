package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

// fix18 自家中間層 API：App 先行 sync 域名 /javdb/*（伺服器
// 代攞資料＋快取＋cookie 綁同步帳號），API 唔通跌返直連。
// fix20 搬機：詳情 API 優先，API 冇預告片先直連補
// （API 官網後備直鏈本機播唔到唔出死掣）。
// fixture 全部假 URL／假 token。
type javbusAPIHost struct {
	moduleTestHost
	apiDown   bool
	apiBodies []string
}

func (host *javbusAPIHost) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	if strings.HasPrefix(url, "https://sync.happyav.eu.org/javdb/") {
		if request.Header["Authorization"] != "Bearer test-token" {
			return HTTPResponse{Status: 401, Body: []byte(
				`{"error":"unauthorized"}`)}, nil
		}
		host.apiBodies = append(host.apiBodies, string(request.Body))
		if host.apiDown {
			return HTTPResponse{Status: 502, Body: []byte(
				`{"error":"javdb api unavailable"}`)}, nil
		}
		switch {
		case strings.HasSuffix(url, "/javdb/catalog"):
			return HTTPResponse{Status: 200, Body: []byte(`{
				"items":[{"id":"javbus:ABC-001","source":"javbus",
				"sourceId":"ABC-001|v:vid001","title":"标题",
				"name":"标题","cover":"","onlineDate":"2026-01-01",
				"tags":[],"remark":"ABC-001","badge":"ABC-001"}],
				"hasMore":true,
				"apiMeta":{"geoBlocked":true,"scope":"anon"}}`)}, nil
		case strings.HasSuffix(url, "/javdb/detail"):
			return HTTPResponse{Status: 200, Body: []byte(`{
				"drama":{"id":"javbus:ABC-181","source":"javbus",
				"sourceId":"ABC-181|v:vid181","title":"标题",
				"name":"标题","cover":"","trailerUrl":"",
				"images":[],"tags":[],"remark":"ABC-181",
				"description":"","diagnostic":"source=www.javbus.com;page=fallback;trailer=none"},
				"cast":[],"chapters":[],
				"apiMeta":{"geoBlocked":true,"scope":"acct:1"}}`)}, nil
		case strings.HasSuffix(url, "/javdb/account"):
			if strings.Contains(string(request.Body), "setCookies") {
				return HTTPResponse{Status: 200, Body: []byte(
					`{"loggedIn":true,"probe":"unknown","cookieCount":2}`)}, nil
			}
			if strings.Contains(string(request.Body), "clearCookies") {
				return HTTPResponse{Status: 200, Body: []byte(
					`{"loggedIn":false}`)}, nil
			}
			return HTTPResponse{Status: 200, Body: []byte(
				`{"loggedIn":true,"expired":false}`)}, nil
		}
	}
	// 直連後備：登入探測＋詳情預告片（同 fix18 fixture 形態）。
	authed := strings.Contains(request.Header["Cookie"], "_jdb_session=logged-in")
	if url == "https://javdb.com/" {
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><body>首頁</body></html>`)}, nil
	}
	if url == "https://javdb.com/login" {
		if authed {
			return HTTPResponse{Status: 200, Body: []byte(
				`<a href='https://javdb.com/logout'>登出</a>`)}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			`<form action="/login"><input type="password"></form>`)}, nil
	}
	if strings.Contains(url, "/v/vid181") && authed {
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix18Detail("ABC-181", "vid181", true))}, nil
	}
	if strings.Contains(url, "/censored") {
		// JavDB 列表限流：直連跌 JavBus 後備。
		return HTTPResponse{Status: 503}, errors.New("HTTP 503")
	}
	if strings.Contains(url, "www.javbus.com/") &&
		strings.Contains(url, "waterfall") == false {
		// 直連列表後備（API 唔通嗰陣）。
		return HTTPResponse{Status: 200, Body: []byte(
			`<div id="waterfall"><a class="movie-box" href="https://www.javbus.com/XYZ-999">` +
				`<img title="后备标题" src="https://www.javbus.com/pics/thumb/xy99.jpg">` +
				`<date>XYZ-999</date><date>2026-01-02</date></a></div>`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusAPIProvider(t *testing.T, host *javbusAPIHost) Provider {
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

func TestJavBusAPIChannelAndFallback(t *testing.T) {
	host := &javbusAPIHost{}
	provider := javbusAPIProvider(t, host)
	account, _ := providerAs[AccountProvider](provider)
	ctx := context.Background()

	// Dart 交入同步 token（只存本機 state）。
	payload, _ := json.Marshal(map[string]string{
		"token": "test-token", "serverUrl": "https://sync.happyav.eu.org",
	})
	if _, err := account.Account(ctx, "setApiToken", payload); err != nil {
		t.Fatal(err)
	}
	if len(host.state["module-javbus-api"]) == 0 {
		t.Fatal("api token not stored locally")
	}

	// 列表行 API。
	items, hasMore, err := provider.CatalogPage(ctx, 1, "censored")
	if err != nil || len(items) != 1 || items[0].Remark != "ABC-001" || !hasMore {
		t.Fatalf("api catalog = %v %v %v", items, hasMore, err)
	}

	// 保存 cookie：本機探測通過後上傳伺服器（apiSaved）。
	complete, _ := json.Marshal(map[string]string{
		"cookie": "_jdb_session=logged-in; locale=zh-TW",
		"ua":     "TestUA/1.0",
	})
	result, err := account.Account(ctx, "setCookies", complete)
	if err != nil {
		t.Fatal(err)
	}
	saved, _ := result.(map[string]any)
	if saved["apiSaved"] != true {
		t.Fatalf("setCookies apiSaved = %v", saved)
	}
	uploaded := false
	for _, body := range host.apiBodies {
		if strings.Contains(body, "setCookies") &&
			strings.Contains(body, "_jdb_session=logged-in") {
			uploaded = true
		}
	}
	if !uploaded {
		t.Fatal("cookie not uploaded to middleware")
	}

	// fix20 搬機：詳情 API 優先，API 版冇預告片先直連
	// 補登入版預告片，診斷標明預告片由直連補上。
	detail, _, err := provider.Detail(ctx, "ABC-181|v:vid181")
	if err != nil {
		t.Fatal(err)
	}
	if detail.TrailerURL != "https://cdn.example.test/preview/vid181.mp4" {
		t.Fatalf("merged trailer = %q", detail.TrailerURL)
	}
	if !strings.Contains(detail.Diagnostic, "api=geo-direct") ||
		!strings.Contains(detail.Diagnostic, "source=javdb.com") ||
		!strings.Contains(detail.Diagnostic, "attempts=javdb.com-authed") ||
		!strings.Contains(detail.Diagnostic, "probe=authed") {
		t.Fatalf("diagnostic = %q", detail.Diagnostic)
	}
	if NativeDiagnostic(detail.Diagnostic) != detail.Diagnostic {
		t.Fatal("diagnostic must pass native token cleaning")
	}

	// 登出：本機＋伺服器一齊清。
	cleared, err := account.Account(ctx, "clearCookies", []byte(`{}`))
	if err != nil {
		t.Fatal(err)
	}
	if cleared.(map[string]any)["apiCleared"] != true {
		t.Fatalf("clearCookies = %v", cleared)
	}
	if len(host.state["module-javbus-auth"]) != 0 {
		t.Fatal("local cookie not cleared")
	}

	// API 唔通跌返直連列表，唔成版死。
	host.apiDown = true
	items, _, err = provider.CatalogPage(ctx, 1, "censored")
	if err != nil || len(items) != 1 || items[0].Remark != "XYZ-999" {
		t.Fatalf("fallback catalog = %v %v", items, err)
	}
}
