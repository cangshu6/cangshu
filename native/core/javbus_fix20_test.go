package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

// fix20：用戶真機 fix19 詳情診斷 source=www.javbus.com、
// 預告片官網後備、數據通道自家 API 出口受地區限制，撳
// 預告片播放失敗。逐項對 code 實證根因：detail() 先行
// 自家 API，API 詳情只要有預告片直鏈就即刻 return——
// 伺服器出口受限跌 JavBus 後備再補 DMM 官網直鏈嗰陣，
// 直鏈係本機網絡播唔到嘅官網後備，而 App 直連帶保存
// cookie 根本冇行過；診斷寫 JavBus 係伺服器嗰邊結果，
// 唔係本機直連失敗證據。
// 修法驗證（搬機版，取代直連優先）：中間層搬第二部機
// 鏡像上游，詳情 API 優先；API 登入版預告片直接用、
// 唔打直連，API 官網直鏈本機探測播唔到唔出死掣、
// 直連補預告片，兩邊都冇診斷逐域名講明。假 URL。
type javbusFix20Host struct {
	moduleTestHost
}

func (host *javbusFix20Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	authed := strings.Contains(request.Header["Cookie"], "_jdb_session=logged-in")
	switch {
	case strings.HasPrefix(url, "https://sync.happyav.eu.org/javdb/detail") &&
		strings.Contains(string(request.Body), "ABC-203"):
		// 搬機後中間層鏡像上游：登入版詳情＋頁面內嵌預告片。
		return HTTPResponse{Status: 200, Body: []byte(`{
			"drama":{"id":"javbus:ABC-203","source":"javbus",
			"sourceId":"ABC-203|v:vid203","title":"标题",
			"name":"标题","cover":"https://c0.jdbstatic.com/covers/ab/abc203.jpg",
			"trailerUrl":"https://cdn.example.test/preview/vid203.mp4",
			"images":["https://c0.jdbstatic.com/samples/ab/abc203_1.jpg"],
			"tags":[],"remark":"ABC-203","description":"",
			"diagnostic":"source=javdb581.com;page=authed;trailer=page;tile=authed;box=1;cookies=11;expired=0;ua=1;cache=0;fail=none;attempts=javdb581.com-authed;stills=1"},
			"cast":[],"chapters":[],
			"apiMeta":{"geoBlocked":false,"scope":"acct:1"}}`)}, nil
	case strings.HasPrefix(url, "https://sync.happyav.eu.org/javdb/detail"):
		// 伺服器出口受限：詳情跌 JavBus 後備＋官網直鏈，
		// 同 fix19 真機診斷形態一致。
		return HTTPResponse{Status: 200, Body: []byte(`{
			"drama":{"id":"javbus:ABC-201","source":"javbus",
			"sourceId":"ABC-201|v:vid201","title":"标题",
			"name":"标题","cover":"","trailerUrl":"https://cc3001.dmm.co.jp/litevideo/freepv/a/abc/abc00201/abc00201_mhb_w.mp4",
			"images":[],"tags":[],"remark":"ABC-201",
			"description":"","diagnostic":"source=www.javbus.com;page=fallback;trailer=official;tile=none;box=0;cookies=11;expired=0;ua=1;cache=0;fail=loginwall;stills=20"},
			"cast":[],"chapters":[],
			"apiMeta":{"geoBlocked":true,"scope":"acct:1"}}`)}, nil
	case strings.Contains(url, "cc3001.dmm.co.jp"):
		// 本機網絡探測官網直鏈：地區限制 403，播唔到。
		return HTTPResponse{Status: 403}, nil
	case strings.Contains(url, "pics.dmm.co.jp"),
		strings.Contains(url, "api.video.dmm.co.jp"):
		return HTTPResponse{Status: 404}, nil
	case url == "https://javdb.com/":
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><body>首頁</body></html>`)}, nil
	case url == "https://javdb.com/login":
		if authed {
			return HTTPResponse{Status: 200, Body: []byte(
				`<a href='https://javdb.com/logout'>登出</a>`)}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			`<form action="/login"><input type="password"></form>`)}, nil
	case strings.Contains(url, "/v/vid201"):
		if authed && strings.HasPrefix(url, "https://javdb.com/") {
			return HTTPResponse{Status: 200, Body: []byte(
				javbusFix18Detail("ABC-201", "vid201", true))}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix18Detail("ABC-201", "vid201", false))}, nil
	case strings.Contains(url, "/v/vid202"),
		strings.Contains(url, "/search?q=ABC-202"),
		strings.Contains(url, "/search?q=ABC202"):
		// 保存 cookie 用喺詳情三域名都回匿名版。
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix18Detail("ABC-202", "vid202", false))}, nil
	case strings.Contains(url, "www.javbus.com/ABC-202"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<h3>ABC-202 标题</h3>` +
				`<a class="bigImage" href="https://www.javbus.com/pics/cover/ab20_b.jpg"></a>` +
				`<div class="col-md-3 info"><p><span class="header">識別碼:</span> ABC-202</p></div>` +
				`<div id="star-div"></div>` +
				`<img src="https://www.javbus.com/pics/sample/ab20_1.jpg">`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix20Provider(t *testing.T, host *javbusFix20Host) Provider {
	t.Helper()
	if host.state == nil {
		host.state = map[string][]byte{}
	}
	api, _ := json.Marshal(map[string]string{
		"token": "test-token", "serverUrl": "https://sync.happyav.eu.org",
	})
	host.state["module-javbus-api"] = api
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	return module.provider(host)
}

func javbusFix20SaveAuth(t *testing.T, host *javbusFix20Host, probe string) {
	t.Helper()
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in; locale=zh-TW",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
		"probe":   probe,
	})
	host.state["module-javbus-auth"] = saved
}

func TestJavBusFix20ApiOfficialDeadTrailerDirectSupplements(t *testing.T) {
	host := &javbusFix20Host{}
	provider := javbusFix20Provider(t, host)
	javbusFix20SaveAuth(t, host, "authed")
	ctx := context.Background()

	detail, _, err := provider.Detail(ctx, "ABC-201|v:vid201")
	if err != nil {
		t.Fatalf("detail err = %v", err)
	}
	// fix23：API 官網/JavDB 預告都唔用，JavTrailers/MGS
	// 探測唔到唔出死掣。
	if detail.TrailerURL != "" {
		t.Fatalf("trailer = %q", detail.TrailerURL)
	}
	for _, want := range []string{
		"trailer=none", "api=geo", "media=pending",
	} {
		if !strings.Contains(detail.Diagnostic, want) {
			t.Fatalf("diagnostic %q missing %q", detail.Diagnostic, want)
		}
	}
	if NativeDiagnostic(detail.Diagnostic) != detail.Diagnostic {
		t.Fatalf("diagnostic must pass native cleaning: %q", detail.Diagnostic)
	}
	// API 先行；封面劇照預告背景後補，詳情唔等探測。
	var sawAPI bool
	for _, request := range host.requests {
		if strings.Contains(request.URL, "/javdb/detail") {
			sawAPI = true
		}
	}
	if !sawAPI {
		t.Fatalf("api-first request missing")
	}
	// 劇照頭張唔可以係封面重複。
	if len(detail.Images) == 0 || detail.Images[0] == detail.Cover {
		t.Fatalf("stills = %v cover = %q", detail.Images, detail.Cover)
	}
}

func TestJavBusFix20ApiOfficialTrailerDeviceProbeFailsNoDeadButton(t *testing.T) {
	host := &javbusFix20Host{}
	provider := javbusFix20Provider(t, host)
	ctx := context.Background()

	// 未保存登入：API 官網直鏈本機探測 403，唔出死掣；
	// 直連匿名版補唔到預告片就冇掣，診斷講明逐域名結果。
	detail, _, err := provider.Detail(ctx, "ABC-201|v:vid201")
	if err != nil {
		t.Fatalf("detail err = %v", err)
	}
	if detail.TrailerURL != "" {
		t.Fatalf("trailer = %q, want empty (no dead button)", detail.TrailerURL)
	}
	for _, want := range []string{
		"trailer=none", "api=geo",
	} {
		if !strings.Contains(detail.Diagnostic, want) {
			t.Fatalf("diagnostic %q missing %q", detail.Diagnostic, want)
		}
	}
}

func TestJavBusFix20DirectAnonAllDomainsDiagnostic(t *testing.T) {
	host := &javbusFix20Host{}
	provider := javbusFix20Provider(t, host)
	javbusFix20SaveAuth(t, host, "unknown")
	ctx := context.Background()

	// 直連三域名帶 cookie 都匿名版、API 官網直鏈本機
	// 播唔到：唔帶 cookie 匿名再試出到 JavDB 公開詳情
	// （搬機實測壞 cookie 唔好拖到跌 JavBus），冇死掣，
	// 診斷逐域名講明匿名版＋保存探測未確認。
	detail, _, err := provider.Detail(ctx, "ABC-202|v:vid202")
	if err != nil {
		t.Fatalf("detail err = %v", err)
	}
	if detail.TrailerURL != "" {
		t.Fatalf("trailer = %q, want empty", detail.TrailerURL)
	}
	for _, want := range []string{
		// fix23：詳情先出，唔為診斷直連阻塞頁面。
		"source=www.javbus.com", "page=fallback", "trailer=none",
		"media=pending", "api=geo",
	} {
		if !strings.Contains(detail.Diagnostic, want) {
			t.Fatalf("diagnostic %q missing %q", detail.Diagnostic, want)
		}
	}
	if strings.Contains(detail.Diagnostic, "logged-in") {
		t.Fatalf("diagnostic leaks cookie content: %q", detail.Diagnostic)
	}
	if NativeDiagnostic(detail.Diagnostic) != detail.Diagnostic {
		t.Fatalf("diagnostic must pass native cleaning: %q", detail.Diagnostic)
	}
}

func TestJavBusFix20ApiAuthedTrailerNoDirectCall(t *testing.T) {
	host := &javbusFix20Host{}
	provider := javbusFix20Provider(t, host)
	javbusFix20SaveAuth(t, host, "authed")
	detail, _, err := provider.Detail(context.Background(), "ABC-203|v:vid203")
	if err != nil {
		t.Fatalf("detail err = %v", err)
	}
	if detail.TrailerURL != "" { // fix23 唔用 JavDB 預告
		t.Fatalf("trailer = %q", detail.TrailerURL)
	}
	for _, want := range []string{
		"source=javdb581.com", "page=authed", "trailer=none",
		"api=ok", "attempts=javdb581.com-authed",
	} {
		if !strings.Contains(detail.Diagnostic, want) {
			t.Fatalf("diagnostic %q missing %q", detail.Diagnostic, want)
		}
	}
	// fix23：冇 JavTrailers/MGS 預告時直連補診斷，
	// 但唔攞 JavDB 登入預告（上面 trailer 已驗空）。
}
