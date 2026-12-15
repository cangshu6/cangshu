package core

import (
	"context"
	"errors"
	"strings"
	"testing"
)

// fix26：FC2 精確番號搜尋 fc2db 302 跳作品詳情頁
// （2026-12-16 Oracle 第二部機實測搜 1402216／5021492
// 跳 /work/<id>/，og:url 指住詳情頁；搜不存在回
// 作品 0 件頁；部分號碼 14022 回列表 6 件）。fixture
// 跟真詳情頁結構：og:url／og:image／h1 帶 class／
// dt-dd 販売日，冇列表 card。合成單一列表項，唔再空白。
// 中間層 API 回空時 fc2db-search 跌返直連，唔當真冇結果。
type javbusFix26Host struct {
	moduleTestHost
	apiEmpty bool
}

func javbusFix26DetailPage(id string) string {
	return `<html><head>` +
		`<meta property="og:url" content="https://fc2db.net/work/` +
		id + `/">` +
		`<meta property="og:image" ` +
		`content="https://img.fc2db.net/` + id + `.jpg">` +
		`</head><body>fc2db` +
		`<h1 class="text-2xl font-extrabold">` +
		`[FC2-PPV-` + id + `] テスト作品タイトル</h1>` +
		`<dl><dt class="text-text-sub">販売日</dt>` +
		`<dd>2020-06-12</dd>` +
		`<dt class="text-text-sub">収録時間</dt><dd>60:00</dd></dl>` +
		`</body></html>`
}

func (host *javbusFix26Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	switch {
	case strings.Contains(url, "/javdb/catalog"):
		if host.apiEmpty {
			return HTTPResponse{Status: 200, Body: []byte(
				`{"items":[],"hasMore":false}`)}, nil
		}
		return HTTPResponse{Status: 404}, errFix26NotFound
	case strings.Contains(url, "fc2db.net/?s=1402216"):
		// 精確番號：跟住 redirect 後嘅詳情頁。
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix26DetailPage("1402216"))}, nil
	case strings.Contains(url, "fc2db.net/?s=5021492"):
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix26DetailPage("5021492"))}, nil
	case strings.Contains(url, "fc2db.net/?s=14022"):
		body := "<html>fc2db 作品 6 件"
		for i := 0; i < 6; i++ {
			body += javbusFix25Work("14022"+twoDigit(i), "部分")
		}
		return HTTPResponse{Status: 200, Body: []byte(body + "</html>")}, nil
	case strings.Contains(url, "fc2db.net/?s="):
		return HTTPResponse{Status: 200, Body: []byte(
			"<html>fc2db 作品 0 件 見つかりませんでした" +
				javbusFix25Work("1111111", "推薦") + "</html>")}, nil
	}
	return HTTPResponse{Status: 404}, errFix26NotFound
}

var errFix26NotFound = errors.New("HTTP 404")

func TestJavBusFix26Fc2dbExactSearchDetailPage(t *testing.T) {
	host := &javbusFix26Host{}
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	host.state = map[string][]byte{}
	host.state["module-javbus-api"] = []byte(
		`{"token":"test-token","serverUrl":"https://sync.happyav.eu.org"}`)
	provider := module.provider(host)

	for _, code := range []string{"1402216", "FC2-PPV-5021492"} {
		items, hasMore, err := provider.CatalogPage(
			context.Background(), 1, "fc2db-search:"+code)
		if err != nil || len(items) != 1 || hasMore {
			t.Fatalf("exact search %s items=%v hasMore=%v err=%v",
				code, items, hasMore, err)
		}
		id := strings.TrimPrefix(code, "FC2-PPV-")
		if items[0].SourceID != "fc2db:"+id ||
			items[0].Remark != "FC2-PPV-"+id ||
			items[0].Title != "テスト作品タイトル" ||
			items[0].Cover != "https://img.fc2db.net/"+id+".jpg" ||
			items[0].OnlineDate != "2020-06-12" {
			t.Fatalf("exact search %s item=%+v", code, items[0])
		}
	}

	partial, _, err := provider.CatalogPage(
		context.Background(), 1, "fc2db-search:14022")
	if err != nil || len(partial) != 6 {
		t.Fatalf("partial search items=%d err=%v", len(partial), err)
	}

	none, _, err := provider.CatalogPage(
		context.Background(), 1, "fc2db-search:999999999")
	if err != nil || len(none) != 0 {
		t.Fatalf("missing search items=%v err=%v, want empty",
			none, err)
	}
}

func TestJavBusFix26Fc2dbSearchApiEmptyFallsBackDirect(t *testing.T) {
	host := &javbusFix26Host{apiEmpty: true}
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	host.state = map[string][]byte{}
	host.state["module-javbus-api"] = []byte(
		`{"token":"test-token","serverUrl":"https://sync.happyav.eu.org"}`)
	provider := module.provider(host)

	items, _, err := provider.CatalogPage(
		context.Background(), 1, "fc2db-search:1402216")
	if err != nil || len(items) != 1 ||
		items[0].SourceID != "fc2db:1402216" {
		t.Fatalf("api-empty fallback items=%v err=%v", items, err)
	}
}
