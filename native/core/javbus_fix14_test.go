package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

// fix14：日本AV tab 加 JavDB 登入（跟模組同一套 browser
// 手動保存：account setCookies 存本機 state、所有 JavDB
// 請求帶 cookie、clearCookies 登出、過期探測），登入後
// FC2／熱播／TOP250／無碼榜／FC2榜／無碼正規列表／無碼
// 女優庫／類別直達／年份時長篩選加返；未登入行為唔退化。
type javbusFix14Host struct {
	moduleTestHost
	requests  []HTTPRequest
	loggedOut bool
}

func javbusFix14List(code, vid string) string {
	return `<a href="/v/` + vid + `" class="box"><div class="cover">` +
		`<img src="https://c0.jdbstatic.com/covers/xx/` + vid + `.jpg"></div>` +
		`<div class="video-title"><strong>` + code + `</strong> title</div>` +
		`<div class="meta">2026-12-01</div></a>`
}

func (host *javbusFix14Host) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	cookie := request.Header["Cookie"]
	authed := strings.Contains(cookie, "_jdb_session=logged-in")
	loginPage := `<html><head><title>登入 | JavDB 成人影片數據庫</title></head>` +
		`<body><a href="/login">登入</a></body></html>`
	switch {
	case strings.Contains(url, "fc2db.net/works"):
		// fix25：FC2 行 fc2db，唔經 JavDB、唔使登入。
		return HTTPResponse{Status: 200, Body: []byte(
			`<html>fc2db<a href="https://fc2db.net/work/1234567/">` +
				`<img class="wp-post-image" src="https://img.fc2db.net/1.jpg">` +
				`<div class="line-clamp-2">作品</div></a></html>`)}, nil
	case url == "https://javdb.com/":
		if host.loggedOut || !authed {
			return HTTPResponse{Status: 200, Body: []byte(
				`<a href="/users/new">注冊</a><a href="/login">登入</a>`)}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/logout">登出</a>`)}, nil
	case strings.Contains(url, "javdb.com/fc2"),
		strings.Contains(url, "javdb.com/rankings/playback"),
		strings.Contains(url, "javdb.com/rankings/top"),
		strings.Contains(url, "t=uncensored"),
		strings.Contains(url, "t=fc2"),
		strings.Contains(url, "javdb.com/uncensored"),
		strings.Contains(url, "javdb.com/tags"):
		if !authed || host.loggedOut {
			return HTTPResponse{Status: 200, Body: []byte(loginPage)}, nil
		}
		if strings.Contains(url, "/tags?c10=1") && !strings.Contains(url, "c11=") {
			// /tags 篩選頁：年份／時長連結（參數名由站方定，
			// 核心按文字解析，唔估）。
			return HTTPResponse{Status: 200, Body: []byte(
				`<a href="/tags?c11=2024&amp;c10=1">2024</a>` +
					`<a href="/tags?c12=3&amp;c10=1">90-120分鐘</a>` +
					`<a href="/tags?c4=17">巨乳</a>`)}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix14List("FC2-PPV-1234567", "fc2vid1"))}, nil
	case strings.Contains(url, "javdb.com/actors/uncensored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/actors/AbC1" title="無碼女優甲"><span class="avatar">` +
				`<img src="https://c0.jdbstatic.com/avatars/ab/AbC1.jpg"></span>` +
				`<strong>無碼女優甲</strong></a>`)}, nil
	case strings.Contains(url, "javdb.com/censored"):
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix14List("ABC-123", "vid123"))}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix14Provider(t *testing.T, host *javbusFix14Host) Provider {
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

func TestJavBusFix14AuthDeclaration(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	descriptor := module.descriptor()
	if descriptor.Auth == nil || descriptor.Auth.Type != "browser" ||
		descriptor.Auth.URL != "https://javdb.com/login" ||
		descriptor.Auth.SaveMode != "manual" || descriptor.Auth.Bridge {
		t.Fatalf("auth declaration = %+v", descriptor.Auth)
	}
	provider := module.provider(&javbusFix14Host{})
	if _, ok := providerAs[AccountProvider](provider); !ok {
		t.Fatal("account capability missing")
	}
	for _, category := range []string{
		"fc2", "fc2|date", "rank:playback", "rank:top",
		"rank:uncensored-daily", "rank:fc2-monthly",
		"censored|year=2024", "uncensored|dur=90-120+date",
		"fc2|year=2025+dur=lt60",
	} {
		if !descriptor.ValidCategory(category) {
			t.Fatalf("validCategory(%q) = false", category)
		}
	}
	if descriptor.ValidCategory("censored|year=24") ||
		descriptor.ValidCategory("rank:bogus") {
		t.Fatal("validCategory accepted bogus category")
	}
}

func TestJavBusFix14LoginFlowAndContent(t *testing.T) {
	host := &javbusFix14Host{}
	provider := javbusFix14Provider(t, host)
	account, _ := providerAs[AccountProvider](provider)
	ctx := context.Background()

	// fix25：未登入 FC2 行 fc2db 照出，categories 出 FC2；
	// JavDB 登入專屬榜先撞登入牆出明確登入錯誤。
	if items, _, err := provider.CatalogPage(ctx, 1, "fc2"); err != nil ||
		len(items) != 1 {
		t.Fatalf("anonymous fc2 items=%v err=%v", items, err)
	}
	if _, _, err := provider.CatalogPage(ctx, 1, "rank:top"); err == nil ||
		!strings.Contains(err.Error(), "需要登录") {
		t.Fatalf("anonymous rank:top err = %v", err)
	}
	categories, err := provider.Categories(ctx, false)
	if err != nil {
		t.Fatal(err)
	}
	hasFc2 := false
	for _, category := range categories {
		if category.ID == "fc2" {
			hasFc2 = true
		}
	}
	if !hasFc2 {
		t.Fatal("anonymous categories must list fc2 (fc2db)")
	}
	status, err := account.Account(ctx, "", nil)
	if err != nil || status.(map[string]any)["loggedIn"] != false {
		t.Fatalf("anonymous status = %v, %v", status, err)
	}

	// 保存登入（瀏覽器登入頁交回 cookie＋UA）。
	payload, _ := json.Marshal(map[string]string{
		"cookie": "_jdb_session=logged-in; locale=zh",
		"ua":     "TestUA/1.0",
	})
	if _, err := account.Account(ctx, "setCookies", payload); err != nil {
		t.Fatal(err)
	}
	if len(host.state["module-javbus-auth"]) == 0 {
		t.Fatal("auth state was not persisted locally")
	}
	status, err = account.Account(ctx, "", nil)
	if err != nil || status.(map[string]any)["loggedIn"] != true {
		t.Fatalf("logged-in status = %v, %v", status, err)
	}
	categories, err = provider.Categories(ctx, false)
	if err != nil || len(categories) != 6 || categories[2].ID != "fc2" {
		t.Fatalf("logged-in categories = %+v, %v", categories, err)
	}

	// 登入後內容：FC2／熱播／TOP250／無碼榜／FC2榜／無碼
	// 正規列表／無碼女優庫，全部帶 cookie＋保存嘅 UA，
	// 而且固定主域先行（cookie 綁 javdb.com）。
	host.requests = nil
	for _, category := range []string{
		"fc2", "rank:playback", "rank:top",
		"rank:uncensored-weekly",
		"uncensored", "actresses-uncensored",
	} {
		items, _, err := provider.CatalogPage(ctx, 1, category)
		if err != nil || len(items) != 1 {
			t.Fatalf("catalog %s = %v items, err %v", category, len(items), err)
		}
	}
	for _, request := range host.requests {
		if strings.Contains(request.URL, "fc2db.net") {
			continue // fix25 FC2 唔經 JavDB
		}
		if !strings.HasPrefix(request.URL, "https://javdb.com/") {
			t.Fatalf("logged-in request must try main domain first: %s", request.URL)
		}
		if !strings.Contains(request.Header["Cookie"], "_jdb_session=logged-in") ||
			request.Header["User-Agent"] != "TestUA/1.0" {
			t.Fatalf("logged-in request missing cookie/ua: %s %v", request.URL, request.Header)
		}
	}

	// 年份／時長：核心攞 /tags 頁按文字解析參數再砌列表。
	host.requests = nil
	items, _, err := provider.CatalogPage(ctx, 1, "censored|year=2024+dur=90-120")
	if err != nil || len(items) != 1 {
		t.Fatalf("year/duration catalog = %v, %v", items, err)
	}
	joined := ""
	for _, request := range host.requests {
		joined += request.URL + "\n"
	}
	if !strings.Contains(joined, "/tags?c10=1") ||
		!strings.Contains(joined, "c11=2024") ||
		!strings.Contains(joined, "c12=3") {
		t.Fatalf("year/duration requests = %s", joined)
	}

	// 類別直達 /tags?c4=17（唔再搜尋類別名）。
	host.requests = nil
	if _, _, err := provider.CatalogPage(ctx, 1, "genre:db-c4-17_5bqo"); err != nil {
		// id 名段係 b64url，呢度只驗路徑分流，名段隨意。
		t.Logf("genre catalog err (path check only): %v", err)
	}
	joined = ""
	for _, request := range host.requests {
		joined += request.URL + "\n"
	}
	if !strings.Contains(joined, "/tags?c4=17") ||
		strings.Contains(joined, "/search?") {
		t.Fatalf("genre requests = %s", joined)
	}

	// 重開 App（新 provider、同一本機 state）：登入仍在。
	provider2 := javbusFix14Provider(t, host)
	account2, _ := providerAs[AccountProvider](provider2)
	status, err = account2.Account(ctx, "", nil)
	if err != nil || status.(map[string]any)["loggedIn"] != true {
		t.Fatalf("restored status = %v, %v", status, err)
	}

	// 登出清除：state 清走、status 未登入、FC2 返登入錯誤。
	if _, err := account2.Account(ctx, "clearCookies", nil); err != nil {
		t.Fatal(err)
	}
	if len(host.state["module-javbus-auth"]) != 0 {
		t.Fatal("auth state not cleared on logout")
	}
	status, err = account2.Account(ctx, "", nil)
	if err != nil || status.(map[string]any)["loggedIn"] != false {
		t.Fatalf("logged-out status = %v, %v", status, err)
	}
	if _, _, err := provider2.CatalogPage(ctx, 1, "rank:top"); err == nil ||
		!strings.Contains(err.Error(), "需要登录") {
		t.Fatalf("logged-out rank:top err = %v", err)
	}
}

func TestJavBusFix14ExpiredDetection(t *testing.T) {
	host := &javbusFix14Host{}
	provider := javbusFix14Provider(t, host)
	account, _ := providerAs[AccountProvider](provider)
	ctx := context.Background()
	payload, _ := json.Marshal(map[string]string{
		"cookie": "_jdb_session=logged-in",
		"ua":     "TestUA/1.0",
	})
	if _, err := account.Account(ctx, "setCookies", payload); err != nil {
		t.Fatal(err)
	}
	// 站方 session 已失效：登入專屬頁跳登入頁、首頁導航
	// 顯示未登入。探測後標過期，錯誤講明重新登入。
	host.loggedOut = true
	if _, _, err := provider.CatalogPage(ctx, 1, "rank:top"); err == nil ||
		!strings.Contains(err.Error(), "登录已过期") {
		t.Fatalf("expired rank:top err = %v", err)
	}
	status, err := account.Account(ctx, "", nil)
	row := status.(map[string]any)
	if err != nil || row["loggedIn"] != false || row["expired"] != true {
		t.Fatalf("expired status = %v, %v", status, err)
	}
}
