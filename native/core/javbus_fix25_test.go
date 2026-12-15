package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

// fix25：FC2 改用 fc2db（列表／搜尋／詳情／女優，唔經
// JavDB、唔使登入），樣片 FC2 官方 embed；Heyzo／
// Tokyo-Hot／Heydouga 官網 sample 探測先出掣。mock
// 形態跟 2026-12-16 Oracle 第二部機實測 fc2db 真頁。
type javbusFix25Host struct {
	moduleTestHost
	blocked bool
}

func javbusFix25Work(id, title string) string {
	return `<a href="https://fc2db.net/work/` + id + `/" ` +
		`class="block w-full text-left">` +
		`<img class="wp-post-image" src="https://img.fc2db.net/` +
		id + `.jpg">` +
		`<div class="text-xs text-text-sub">FC2-PPV-` + id + `</div>` +
		`<div class="line-clamp-2">` + title + `</div>` +
		`<div>2026-12-01 60:00</div></a>`
}

func (host *javbusFix25Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	switch {
	case strings.Contains(url, "sample.heyzo.com/contents/3000/3885/"):
		return HTTPResponse{Status: 206, Body: []byte("x")}, nil
	case strings.Contains(url, "sample.heyzo.com"):
		return HTTPResponse{Status: 404}, errors.New("HTTP 404")
	case strings.Contains(url, "my.cdn.tokyo-hot.com/media/samples/n1230.mp4"):
		return HTTPResponse{Status: 206, Body: []byte("x")}, nil
	case strings.Contains(url, "my.cdn.tokyo-hot.com"):
		return HTTPResponse{Status: 404}, errors.New("HTTP 404")
	case strings.Contains(url,
		"sample.heydouga.com/contents/4030/2399/sample.mp4"):
		return HTTPResponse{Status: 206, Body: []byte("x")}, nil
	case strings.Contains(url, "sample.heydouga.com"):
		return HTTPResponse{Status: 404}, errors.New("HTTP 404")
	case strings.Contains(url, "fc2db.net"):
		if host.blocked {
			return HTTPResponse{Status: 200, Body: []byte(
				`<html>fc2db 少々お待ちください</html>`)}, nil
		}
		switch {
		case strings.HasSuffix(url, "fc2db.net/works/"):
			body := "<html>fc2db"
			for i := 0; i < 40; i++ {
				body += javbusFix25Work("50214"+twoDigit(i), "作品")
			}
			return HTTPResponse{Status: 200,
				Body: []byte(body + "</html>")}, nil
		case strings.Contains(url, "fc2db.net/works/page/2/"):
			return HTTPResponse{Status: 200, Body: []byte(
				"<html>fc2db" + javbusFix25Work("5015569", "二頁") +
					"</html>")}, nil
		case strings.Contains(url, "fc2db.net/work/5021492/"):
			return HTTPResponse{Status: 200, Body: []byte(
				`<html><head><meta property="og:image" ` +
					`content="https://img.fc2db.net/5021492.jpg">` +
					`</head><body>fc2db` +
					`<h1>[FC2-PPV-5021492] テスト作品</h1>` +
					`<a href="https://fc2db.net/actress/2672/">女優甲</a>` +
					`<a href="https://fc2db.net/work-tags/tag1/">タグ</a>` +
					`<dl><dt>販売日</dt><dd>2026-12-01</dd>` +
					`<dt>収録時間</dt><dd>60:00</dd></dl>` +
					`</body></html>`)}, nil
		case strings.Contains(url, "fc2db.net/actress/2672/"):
			return HTTPResponse{Status: 200, Body: []byte(
				`<html><body>fc2db<h1>女優甲</h1>` +
					`<img class="w-24 h-24 rounded-full" ` +
					`src="https://img.fc2db.net/a2672.jpg">` +
					`別名義：別名甲 作品一覧（ 9 件）` +
					javbusFix25Work("5021492", "作品") +
					`</body></html>`)}, nil
		case strings.HasSuffix(url, "fc2db.net/actress/"):
			return HTTPResponse{Status: 200, Body: []byte(
				`<html><body>fc2db` +
					`<a href="https://fc2db.net/actress/78/">` +
					`<img class="w-20 h-20 rounded-full" ` +
					`src="https://img.fc2db.net/a78.jpg">` +
					`<span class="font-bold">女優乙</span></a>` +
					`</body></html>`)}, nil
		case strings.Contains(url, "fc2db.net/?s=502149"):
			return HTTPResponse{Status: 200, Body: []byte(
				"<html>fc2db 作品 1 件" +
					javbusFix25Work("5021492", "搜尋") + "</html>")}, nil
		case strings.Contains(url, "fc2db.net/?s="):
			return HTTPResponse{Status: 200, Body: []byte(
				"<html>fc2db 作品 0 件 見つかりませんでした" +
					javbusFix25Work("1111111", "推薦") + "</html>")}, nil
		}
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func twoDigit(i int) string {
	return string([]byte{byte('0' + i/10), byte('0' + i%10)})
}

func javbusFix25Provider(t *testing.T, host *javbusFix25Host) Provider {
	t.Helper()
	if host.state == nil {
		host.state = map[string][]byte{}
	}
	token, _ := json.Marshal(map[string]string{
		"token": "test-token", "serverUrl": "https://sync.happyav.eu.org",
	})
	host.state["module-javbus-api"] = token
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	return module.provider(host)
}

func TestJavBusFix25Fc2dbCatalogDetailActressSearch(t *testing.T) {
	host := &javbusFix25Host{}
	provider := javbusFix25Provider(t, host)
	items, hasMore, err := provider.CatalogPage(
		context.Background(), 1, "fc2db")
	if err != nil || len(items) != 40 || !hasMore ||
		items[0].Remark != "FC2-PPV-5021400" ||
		items[0].SourceID != "fc2db:5021400" {
		t.Fatalf("fc2db list items=%d hasMore=%v err=%v first=%+v",
			len(items), hasMore, err, items)
	}
	page2, _, err := provider.CatalogPage(
		context.Background(), 2, "fc2db")
	if err != nil || len(page2) != 1 ||
		page2[0].Remark != "FC2-PPV-5015569" {
		t.Fatalf("fc2db page2=%v err=%v", page2, err)
	}
	detail, _, err := provider.Detail(
		context.Background(), "fc2db:5021492")
	if err != nil || detail.Remark != "FC2-PPV-5021492" ||
		detail.TrailerURL !=
			"https://adult.contents.fc2.com/embed/5021492" ||
		len(detail.Tags) != 1 ||
		!strings.HasPrefix(detail.Tags[0], "fc2db-tag|tag1|") ||
		len(detail.Cast) != 1 || detail.Cast[0].Actor != "fc2db-2672" {
		t.Fatalf("fc2db detail=%+v err=%v", detail, err)
	}
	actresses, _, err := provider.CatalogPage(
		context.Background(), 1, "fc2db-actresses")
	if err != nil || len(actresses) != 1 ||
		actresses[0].SourceID != "actress:fc2db-78" {
		t.Fatalf("fc2db actresses=%v err=%v", actresses, err)
	}
	works, _, err := provider.CatalogPage(
		context.Background(), 1, "fc2db-actress:2672")
	if err != nil || len(works) != 1 ||
		works[0].Remark != "FC2-PPV-5021492" {
		t.Fatalf("fc2db actress works=%v err=%v", works, err)
	}
	actress, _, err := provider.Detail(
		context.Background(), "actress:fc2db-2672")
	if err != nil || actress.Title != "女優甲" ||
		!strings.Contains(actress.Intro+actress.Desc, "作品: 9 部") {
		t.Fatalf("fc2db actress detail=%+v err=%v", actress, err)
	}
	found, _, err := provider.CatalogPage(
		context.Background(), 1, "fc2db-search:FC2-PPV-502149")
	if err != nil || len(found) != 1 ||
		found[0].Remark != "FC2-PPV-5021492" {
		t.Fatalf("fc2db search=%v err=%v", found, err)
	}
	none, _, err := provider.CatalogPage(
		context.Background(), 1, "fc2db-search:999999")
	if err != nil || len(none) != 0 {
		t.Fatalf("fc2db zero search=%v err=%v, want empty no recommend",
			none, err)
	}
	for _, request := range host.requests {
		if strings.Contains(request.URL, "javdb.com") ||
			strings.Contains(request.URL, "javbus.com") {
			t.Fatalf("fc2db route touched javdb/javbus: %s", request.URL)
		}
	}
}

func TestJavBusFix25Fc2dbBlockedErrors(t *testing.T) {
	host := &javbusFix25Host{blocked: true}
	provider := javbusFix25Provider(t, host)
	if _, _, err := provider.CatalogPage(
		context.Background(), 1, "fc2db"); err == nil {
		t.Fatal("blocked fc2db should error, not empty dead page")
	}
}

func TestJavBusFix25StudioTrailers(t *testing.T) {
	host := &javbusFix25Host{}
	provider := javbusFix25Provider(t, host)
	account, ok := provider.(AccountProvider)
	if !ok {
		t.Fatal("provider has no account")
	}
	for code, want := range map[string]string{
		"HEYZO-3885":    "sample.heyzo.com/contents/3000/3885/sample.mp4",
		"n1230":         "my.cdn.tokyo-hot.com/media/samples/n1230.mp4",
		"4030-PPV2399":  "sample.heydouga.com/contents/4030/2399/sample.mp4",
		"HEYZO-9999":    "",
		"n9999":         "",
		"4030-PPV9999":  "",
	} {
		result, err := account.Account(context.Background(), "avmedia",
			json.RawMessage(`{"code":"`+code+`"}`))
		if err != nil {
			t.Fatalf("avmedia %s err=%v", code, err)
		}
		raw, _ := json.Marshal(result)
		var decoded map[string]any
		if err := json.Unmarshal(raw, &decoded); err != nil {
			t.Fatal(err)
		}
		got, _ := decoded["trailerUrl"].(string)
		if want == "" && got != "" {
			t.Fatalf("avmedia %s trailer=%q want none", code, got)
		}
		if want != "" && !strings.Contains(got, want) {
			t.Fatalf("avmedia %s trailer=%q want %s", code, got, want)
		}
	}
}
