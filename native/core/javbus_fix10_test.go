package core

import (
	"context"
	"errors"
	"strings"
	"testing"
)

// fix10：詳情「找不到这部作品」普遍問題（START-690、
// MVG-184）同無碼冇封面。
//
// 根因一：NativeNormalize 淨係由 drama.ID 拆 SourceID，將
// 列表項 sourceId 帶嘅 JavDB video id（番號|v:<id>）整唔
// 見，詳情被逼靠搜尋反查；搜尋撞登入牆、新番號 JavBus 又
// 未有，就成部找不到。修：normalize/merge 保留擴充
// sourceId，JS 記住番號->vid，詳情回傳 sourceId 帶返 vid。
// 根因二：無碼 /imgs/ 圖被判死路回空封面；實測帶 Referer
// /imgs/cover/<id>_b.jpg 200 且同詳情 bigImage 對得上。
type javbusFix10Host struct {
	moduleTestHost
	urls []string
}

func (host *javbusFix10Host) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.urls = append(host.urls, request.URL)
	switch {
	case strings.Contains(request.URL, "/tags/uncensored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><head><title>登入 | JavDB</title></head></html>`)}, nil
	case strings.Contains(request.URL, "/search"):
		// 搜尋登入牆（實測連打即牆）。
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><head><title>登入 | JavDB</title></head></html>`)}, nil
	case strings.Contains(request.URL, "/v/3nOVnD"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><head><title>START-690 标题 | JavDB 成人影片數據庫</title></head><body>` +
				`<img src="https://c0.jdbstatic.com/covers/3n/3nOVnD.jpg">` +
				`<div class="panel-block"><strong>番號:</strong> START-690</div>` +
				`<div class="panel-block"><strong>日期:</strong> 2027-01-20</div>` +
				`<div class="panel-block"><strong>類別:</strong> <a href="/tags?c1=1">情侶</a></div>` +
				`<div class="panel-block"><strong>演員:</strong> <a href="/actors/Ab1">宮島めい</a></div>` +
				`<img src="https://c0.jdbstatic.com/samples/3n/3nOVnD_s_1.jpg">` +
				`</body></html>`)}, nil
	case strings.Contains(request.URL, "/v/Mvg184"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><head><title>MVG-184 标题 | JavDB 成人影片數據庫</title></head><body>` +
				`<img src="https://c0.jdbstatic.com/covers/mv/Mvg184.jpg">` +
				`<div class="panel-block"><strong>番號:</strong> MVG-184</div>` +
				`</body></html>`)}, nil
	case strings.Contains(request.URL, "javdb") && strings.Contains(request.URL, "/censored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/v/3nOVnD" class="box"><div class="cover"><img src="https://c0.jdbstatic.com/covers/3n/3nOVnD.jpg"></div>` +
				`<div class="video-title"><strong>START-690</strong> t1</div><div class="meta">2027-01-20</div></a>` +
				`<a href="/v/Mvg184" class="box"><div class="cover"><img src="https://c0.jdbstatic.com/covers/mv/Mvg184.jpg"></div>` +
				`<div class="video-title"><strong>MVG-184</strong> t2</div><div class="meta">2026-12-20</div></a>`)}, nil
	case strings.Contains(request.URL, "javbus.com/uncensored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<div id="waterfall"><a class="movie-box" href="https://www.javbus.com/121026_001">` +
				`<img src="/imgs/thumbs/22xy.jpg" title="t"><date>121026_001</date><date>2026-12-10</date></a></div>`)}, nil
	case strings.Contains(request.URL, "javbus.com/121026_001"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<h3>121026_001 标题</h3><a class="bigImage" href="/imgs/cover/22xy_b.jpg">` +
				`<img src="/imgs/cover/22xy_b.jpg"></a>` +
				`<div class="col-md-3 info"><p><span class="header">識別碼:</span> 121026_001</p></div>` +
				`<a href="/imgs/bigsample/22xy_b_1.jpg"><img src="/imgs/sample/22xy_1.jpg"></a>` +
				`<a href="/imgs/bigsample/22xy_b_2.jpg"><img src="/imgs/sample/22xy_2.jpg"></a>`)}, nil
	}
	// JavBus 未有新番號（START-690/MVG-184 實測 404）。
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func TestJavBusFix10DetailDirectAndUncensoredCover(t *testing.T) {
	// NativeNormalize 保留擴充 sourceId；唔符合形態嘅照用
	// ID 後段（其他模組行為不變）。
	normalized := NativeNormalize(Drama{
		ID: "javbus:START-690", Source: "javbus",
		SourceID: "START-690|v:3nOVnD", Title: "t",
	})
	if normalized.SourceID != "START-690|v:3nOVnD" {
		t.Fatalf("normalize SourceID = %q", normalized.SourceID)
	}
	other := NativeNormalize(Drama{
		ID: "javbus:START-690", Source: "javbus",
		SourceID: "something-else", Title: "t",
	})
	if other.SourceID != "START-690" {
		t.Fatalf("normalize unrelated SourceID = %q", other.SourceID)
	}
	// 目錄快取合併唔好俾淨番號蓋走直達擴充。
	merged := MergeNativeDrama(
		LibraryDrama{ID: "javbus:START-690", SourceID: "START-690|v:3nOVnD"},
		LibraryDrama{ID: "javbus:START-690", SourceID: "START-690"},
	)
	if merged.SourceID != "START-690|v:3nOVnD" {
		t.Fatalf("merge SourceID = %q", merged.SourceID)
	}
	// 封面大圖失敗後備：有碼同無碼各自命名空間。
	if got := javbusCoverFallback("https://www.javbus.com/imgs/cover/22xy_b.jpg"); got != "https://www.javbus.com/imgs/thumbs/22xy.jpg" {
		t.Fatalf("imgs cover fallback = %q", got)
	}
	if got := javbusCoverFallback("https://www.javbus.com/pics/cover/ab12_b.jpg"); got != "https://www.javbus.com/pics/thumb/ab12.jpg" {
		t.Fatalf("pics cover fallback = %q", got)
	}

	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	host := &javbusFix10Host{}
	provider := module.provider(host)

	// 列表項直達詳情：normalize 後 sourceId 帶 vid，詳情
	// 唔使搜尋（搜尋登入牆都唔影響）。
	items, _, err := provider.CatalogPage(context.Background(), 1, "censored")
	if err != nil || len(items) != 2 {
		t.Fatalf("censored items=%+v err=%v urls=%v", items, err, host.urls)
	}
	for _, item := range items {
		lib := NativeNormalize(item)
		detail, _, err := provider.Detail(context.Background(), lib.SourceID)
		if err != nil {
			t.Fatalf("detail %s err=%v urls=%v", lib.SourceID, err, host.urls)
		}
		if detail.SourceID != lib.SourceID {
			t.Fatalf("detail SourceID = %q, want %q", detail.SourceID, lib.SourceID)
		}
		if cover, _ := detail.Cover.(string); !strings.Contains(cover, "jdbstatic.com/covers/") {
			t.Fatalf("detail cover = %v", detail.Cover)
		}
	}
	// 淨番號入詳情（歷史/⇄ 入口）：靠記憶快取直達，
	// 一樣唔行搜尋。
	if _, _, err := provider.Detail(context.Background(), "MVG-184"); err != nil {
		t.Fatalf("detail by code err=%v urls=%v", err, host.urls)
	}
	for _, url := range host.urls {
		if strings.Contains(url, "/search") {
			t.Fatalf("detail must not search, urls=%v", host.urls)
		}
	}

	// 無碼列表封面：/imgs/thumbs 正規化做 /imgs/cover 大圖，
	// 唔回空、唔跨去 /pics/。
	unc, _, err := provider.CatalogPage(context.Background(), 1, "uncensored")
	if err != nil || len(unc) != 1 {
		t.Fatalf("uncensored items=%+v err=%v urls=%v", unc, err, host.urls)
	}
	if cover, _ := unc[0].Cover.(string); cover != "https://www.javbus.com/imgs/cover/22xy_b.jpg" {
		t.Fatalf("uncensored cover = %v", unc[0].Cover)
	}
	// 無碼詳情：封面大圖＋劇照 bigsample，唔跨命名空間。
	detail, _, err := provider.Detail(context.Background(), "121026_001")
	if err != nil {
		t.Fatalf("uncensored detail err=%v urls=%v", err, host.urls)
	}
	if cover, _ := detail.Cover.(string); cover != "https://www.javbus.com/imgs/cover/22xy_b.jpg" {
		t.Fatalf("uncensored detail cover = %v", detail.Cover)
	}
	if len(detail.Images) != 2 ||
		detail.Images[0] != "https://www.javbus.com/imgs/bigsample/22xy_b_1.jpg" ||
		detail.Images[1] != "https://www.javbus.com/imgs/bigsample/22xy_b_2.jpg" {
		t.Fatalf("uncensored detail images = %v", detail.Images)
	}
}

func TestJavBusFix10DetailWallErrorIsNotNotFound(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	host := &javbusFix10Host{}
	provider := module.provider(host)
	// 未見過嘅番號＋搜尋登入牆＋JavBus 404：報站方限制，
	// 唔好誤報「找不到这部作品」。
	_, _, err = provider.Detail(context.Background(), "NEWX-999")
	if err == nil || !strings.Contains(err.Error(), "暂时限制") ||
		strings.Contains(err.Error(), "找不到") {
		t.Fatalf("wall detail err = %v urls=%v", err, host.urls)
	}
}
