package core

import (
	"context"
	"errors"
	"strings"
	"testing"
)

// fix9：發布日期排序分類唔再俾 ValidNativeCategory 嘅 '|' 禁令
// 誤殺（用戶揀排序出「内容分类无效」）；無碼列表先試 JavDB
// 無碼 tag 頁攞正確封面，登入牆跌返 JavBus。
type javbusFix9Host struct {
	moduleTestHost
	urls []string
}

func (host *javbusFix9Host) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.urls = append(host.urls, request.URL)
	switch {
	case strings.Contains(request.URL, "/tags/uncensored"):
		// 用戶網絡公開時嘅形態：同其他 JavDB 列表同款，
		// 日期型番號封面 covers/<xx>/<vid>.jpg 對得上。
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/v/Unc1" class="box" title="t1"><div class="cover"><img src="https://c0.jdbstatic.com/covers/un/Unc1.jpg"></div>` +
				`<div class="video-title"><strong>121026_001</strong> t1</div><div class="meta">2026-12-10</div></a>` +
				`<a href="/v/Unc2" class="box" title="t2"><div class="cover"><img src="https://c0.jdbstatic.com/covers/un/Unc2.jpg"></div>` +
				`<div class="video-title"><strong>010115_001</strong> t2</div><div class="meta">2026-12-09</div></a>` +
				`<a href="/tags/uncensored?c10=1&amp;page=2">2</a>`)}, nil
	case strings.Contains(request.URL, "javbus.com/uncensored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<div id="waterfall"><a class="movie-box" href="https://www.javbus.com/121026_001">` +
				`<img src="/imgs/thumbs/22xy.jpg" title="t"><date>121026_001</date><date>2026-12-10</date></a></div>`)}, nil
	case strings.Contains(request.URL, "/censored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/v/ZN3EA" class="box"><div class="cover"><img src="https://c0.jdbstatic.com/covers/zn/ZN3EA.jpg"></div>` +
				`<div class="video-title"><strong>DV-1494</strong> t</div><div class="meta">2026-01-01</div></a>`)}, nil
	case strings.Contains(request.URL, "javbus.com/genre/62"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<div id="waterfall"><a class="movie-box" href="https://www.javbus.com/DV-1494">` +
				`<img src="/pics/thumb/cr2q.jpg" title="t"><date>DV-1494</date><date>2026-01-01</date></a></div>`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func TestJavBusFix9SortAndUncensoredTags(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	// 排序分類組合全部要過模組 validCategory；Go 把關層
	// ValidNativeCategory 唔再禁 '|'（見 app_categories.go），
	// 唔好再出「内容分类无效」。
	host := &javbusFix9Host{}
	provider := module.provider(host)
	descriptor := module.descriptor()
	for _, category := range []string{
		"censored", "censored|date", "uncensored", "uncensored|date",
		"genre:62", "genre:62|date", "uncensored-genre:gre022|date",
	} {
		if descriptor.ValidCategory == nil || !descriptor.ValidCategory(category) {
			t.Fatalf("validCategory(%q) = false", category)
		}
	}
	// 有碼＋排序：行 JavDB vst=1。
	if _, _, err := provider.CatalogPage(context.Background(), 1, "censored|date"); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(host.urls[len(host.urls)-1], "vst=1") {
		t.Fatalf("censored|date url = %v", host.urls)
	}
	// 類別＋排序：唔報錯（JavBus genre 頁，本地日期排序保證）。
	items, _, err := provider.CatalogPage(context.Background(), 1, "genre:62|date")
	if err != nil || len(items) != 1 {
		t.Fatalf("genre|date items=%+v err=%v urls=%v", items, err, host.urls)
	}
	// 無碼：先行 JavDB 無碼 tag 頁，日期型番號封面正確、
	// sourceId 帶 |v:、分頁 hasMore 認 page=2。
	items, hasMore, err := provider.CatalogPage(context.Background(), 1, "uncensored")
	if err != nil || len(items) != 2 || !hasMore {
		t.Fatalf("uncensored items=%+v hasMore=%v err=%v urls=%v", items, hasMore, err, host.urls)
	}
	if items[0].Remark != "121026_001" ||
		items[0].Cover.(string) != "https://c0.jdbstatic.com/covers/un/Unc1.jpg" ||
		items[0].SourceID != "121026_001|v:Unc1" {
		t.Fatalf("uncensored item = %+v", items[0])
	}
	if !strings.Contains(host.urls[len(host.urls)-1], "/tags/uncensored?c10=1") {
		t.Fatalf("uncensored url = %v", host.urls)
	}
	// 無碼＋排序＋第 2 頁：帶 vst=1 同 page=2。
	if _, _, err := provider.CatalogPage(context.Background(), 2, "uncensored|date"); err != nil {
		t.Fatal(err)
	}
	last := host.urls[len(host.urls)-1]
	if !strings.Contains(last, "c10=1") || !strings.Contains(last, "vst=1") ||
		!strings.Contains(last, "page=2") {
		t.Fatalf("uncensored|date page2 url = %v", host.urls)
	}
}
