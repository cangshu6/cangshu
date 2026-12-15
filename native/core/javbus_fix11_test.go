package core

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"
)

// fix11：封面/劇照/預告片官網直鏈優先，JavDB 只攞番號同資料。
// 有碼 DMM：劇照 pics.dmm.co.jp jp-<n>（placeholder 2732
// bytes 驗大小剔走）、預告片 GraphQL sampleMovie 探測後先
// 出掣（地區限制 403 唔出死掣）。無碼按製作商分流
// Caribbeancom/一本道官網，同番號唔同製作商唔估錯圖。
type javbusFix11Host struct {
	moduleTestHost
	urls         []string
	trailerOK    bool
	uncensoredBy string // studio name for date-code detail
}

func (host *javbusFix11Host) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.urls = append(host.urls, request.Method+" "+request.URL)
	url := request.URL
	switch {
	case strings.Contains(url, "pics.dmm.co.jp"):
		// 只有 1start00690 係真 cid，其餘 placeholder。
		length := "2732"
		if strings.Contains(url, "/1start00690/") {
			length = "122912"
		}
		return HTTPResponse{Status: 200, Header: http.Header{
			"Content-Length": []string{length},
		}}, nil
	case strings.Contains(url, "api.video.dmm.co.jp/graphql"):
		images := ""
		for n := 1; n <= 20; n++ {
			if n > 1 {
				images += ","
			}
			images += fmt.Sprintf(
				`{"largeUrl":"https://awsimgsrc.dmm.co.jp/pics_dig/digital/video/1start00690/1start00690jp-%d.jpg"}`, n)
		}
		body := `{"data":{"legacySearchPPV":{"result":{"contents":[{` +
			`"id":"1start00690","sampleMovie":{"mp4Url":"https://tencc3001.dmm.co.jp/pv/token/1start006904k.mp4"},` +
			`"sampleImages":[` + images + `]}]}}}}`
		return HTTPResponse{Status: 200, Body: []byte(body)}, nil
	case strings.Contains(url, "tencc3001.dmm.co.jp"):
		if host.trailerOK {
			return HTTPResponse{Status: 206, Header: http.Header{
				"Content-Range": []string{"bytes 0-1023/10000000"},
			}, Body: make([]byte, 1024)}, nil
		}
		return HTTPResponse{Status: 403}, nil
	case strings.Contains(url, "caribbeancom.com/moviepages/121026-001/images/l_l.jpg"):
		return HTTPResponse{Status: 200, Header: http.Header{
			"Content-Length": []string{"175091"}}}, nil
	case strings.Contains(url, "caribbeancom.com/moviepages/121026-001/images/l/"):
		if strings.Contains(url, "/l/005.jpg") {
			return HTTPResponse{Status: 404}, nil
		}
		return HTTPResponse{Status: 200, Header: http.Header{
			"Content-Length": []string{"158769"}}}, nil
	case strings.Contains(url, "smovie.caribbeancom.com"):
		return HTTPResponse{Status: 206, Body: make([]byte, 1024)}, nil
	case strings.Contains(url, "1pondo.tv/moviepages/121026_001/images/str.jpg"):
		return HTTPResponse{Status: 200}, nil
	case strings.Contains(url, "smovie.1pondo.tv"):
		return HTTPResponse{Status: 206, Body: make([]byte, 1024)}, nil
	case strings.Contains(url, "/v/3nOVnD"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<html><head><title>START-690 标题 | JavDB 成人影片數據庫</title></head><body>` +
				`<img src="https://c0.jdbstatic.com/covers/3n/3nOVnD.jpg">` +
				`<div class="panel-block"><strong>番號:</strong> START-690</div>` +
				`<div class="panel-block"><strong>日期:</strong> 2027-01-20</div>` +
				`<img src="https://c0.jdbstatic.com/samples/3n/3nOVnD_s_1.jpg">` +
				`</body></html>`)}, nil
	case strings.Contains(url, "javbus.com/121026_001"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<h3>121026_001 标题</h3><a class="bigImage" href="/imgs/cover/22xy_b.jpg">` +
				`<img src="/imgs/cover/22xy_b.jpg"></a>` +
				`<div class="col-md-3 info">` +
				`<p><span class="header">識別碼:</span> 121026_001</p>` +
				`<p><span class="header">製作商:</span> <a href="/uncensored/studio/x">` +
				host.uncensoredBy + `</a></p></div>` +
				`<a href="/imgs/bigsample/22xy_b_1.jpg"><img src="/imgs/sample/22xy_1.jpg"></a>` +
				`</body>`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func TestJavBusFix11OfficialStillsAndTrailerGate(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	// 預告片地區限制（海外 403）：劇照換官網 20 張，唔出死掣。
	host := &javbusFix11Host{}
	host.state = map[string][]byte{}
	provider := module.provider(host)
	detail, _, err := provider.Detail(context.Background(), "START-690|v:3nOVnD")
	if err != nil {
		t.Fatalf("detail err=%v urls=%v", err, host.urls)
	}
	// fix23：劇照背景後補（avmedia），詳情先出。
	media := javbusFix23Avmedia(t, provider, "START-690")
	images, _ := media["images"].([]any)
	if len(images) != 20 ||
		images[0] != "https://pics.dmm.co.jp/digital/video/1start00690/1start00690jp-1.jpg" ||
		images[19] != "https://pics.dmm.co.jp/digital/video/1start00690/1start00690jp-20.jpg" {
		t.Fatalf("official images = %v", media["images"])
	}
	if detail.TrailerURL != "" {
		t.Fatalf("geo-blocked trailer must not show, got %q", detail.TrailerURL)
	}
	// 用戶網絡播到（206）：出預告片掣，官網簽名直鏈。
	host2 := &javbusFix11Host{trailerOK: true}
	provider2 := module.provider(host2)
	detail2, _, err := provider2.Detail(context.Background(), "START-690|v:3nOVnD")
	if err != nil {
		t.Fatalf("detail2 err=%v urls=%v", err, host2.urls)
	}
	if detail2.TrailerURL != "" { // fix23 DMM 預告唔用，JavTrailers/MGS 探測唔到唔出掣
		t.Fatalf("official trailer = %q", detail2.TrailerURL)
	}
}

func TestJavBusFix11UncensoredOfficialByStudio(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	// 一本道：封面＋樣片官網，劇照構造未核實跌返 JavBus。
	host := &javbusFix11Host{uncensoredBy: "一本道"}
	provider := module.provider(host)
	detail, _, err := provider.Detail(context.Background(), "121026_001")
	if err != nil {
		t.Fatalf("1pondo detail err=%v urls=%v", err, host.urls)
	}
	if cover, _ := detail.Cover.(string); cover !=
		"https://www.1pondo.tv/moviepages/121026_001/images/str.jpg" {
		t.Fatalf("1pondo cover = %v", detail.Cover)
	}
	if detail.TrailerURL !=
		"https://smovie.1pondo.tv/sample/movies/121026_001/1080p.mp4" {
		t.Fatalf("1pondo trailer = %q", detail.TrailerURL)
	}
	if len(detail.Images) != 1 ||
		!strings.Contains(detail.Images[0], "javbus.com/imgs/bigsample/") {
		t.Fatalf("1pondo images fallback = %v", detail.Images)
	}
	// Caribbeancom：封面＋劇照＋樣片全部官網。
	host2 := &javbusFix11Host{uncensoredBy: "カリビアンコム"}
	provider2 := module.provider(host2)
	detail2, _, err := provider2.Detail(context.Background(), "121026_001")
	if err != nil {
		t.Fatalf("caribbean detail err=%v urls=%v", err, host2.urls)
	}
	if cover, _ := detail2.Cover.(string); cover !=
		"https://www.caribbeancom.com/moviepages/121026-001/images/l_l.jpg" {
		t.Fatalf("caribbean cover = %v", detail2.Cover)
	}
	if len(detail2.Images) != 4 ||
		detail2.Images[0] != "https://www.caribbeancom.com/moviepages/121026-001/images/l/001.jpg" {
		t.Fatalf("caribbean images = %v", detail2.Images)
	}
	if detail2.TrailerURL !=
		"https://smovie.caribbeancom.com/sample/movies/121026-001/1080p.mp4" {
		t.Fatalf("caribbean trailer = %q", detail2.TrailerURL)
	}
}

func TestDmmCoverCandidatesAndReferer(t *testing.T) {
	candidates := dmmCoverCandidates("START-690")
	found := false
	for _, cid := range candidates {
		if cid == "1start00690" {
			found = true
		}
	}
	if !found || len(candidates) == 0 || candidates[0] != "1start00690" {
		t.Fatalf("START-690 candidates = %v", candidates)
	}
	if got := dmmCoverCandidates("121026_001"); got != nil {
		t.Fatalf("date code must not guess DMM cid, got %v", got)
	}
	downloader := &Downloader{}
	if got := nativeCoverReferer(downloader, "javbus",
		"https://pics.dmm.co.jp/digital/video/1start00690/1start00690pl.jpg"); got != "https://www.dmm.co.jp/" {
		t.Fatalf("dmm referer = %q", got)
	}
	if got := nativeCoverReferer(downloader, "javbus",
		"https://www.javbus.com/imgs/cover/22xy_b.jpg"); got != "https://www.javbus.com/" {
		t.Fatalf("javbus referer = %q", got)
	}
}
