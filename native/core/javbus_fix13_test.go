package core

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"testing"
)

// fix13：有碼預告片改返 JavDB 來源（網頁 previewVideo
// data-url endpoint＋CSRF＋session cookie 回簽名 HLS，
// 海外播到；DMM 官網日本地區限制只做後備）；無碼劇照
// placeholder 根因 repairCover 清走 /imgs/bigsample；
// 日期番號底線／hyphen exact match 防配錯製作商；
// Caribbeancom hyphen／10musume 兩位官網分流。
type javbusFix13Host struct {
	moduleTestHost
	requests []HTTPRequest
}

func (host *javbusFix13Host) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	switch {
	case strings.Contains(url, "/v/3nOVnD/preview_stream"):
		// 網頁 JS 同一方法：CSRF＋same-origin cookie 先回直鏈。
		if request.Header["X-CSRF-Token"] != "csrf-token-13" ||
			!strings.Contains(request.Header["Cookie"], "_jdb_session=abc") {
			return HTTPResponse{Status: 403}, nil
		}
		return HTTPResponse{Status: 200, Body: []byte(
			`{"url":"https://c0.jdbstatic.com/previews/3n/3nOVnD.m3u8?sig=xyz"}`)}, nil
	case strings.Contains(url, "/v/3nOVnD"):
		return HTTPResponse{Status: 200, Header: http.Header{
			"Set-Cookie": []string{"_jdb_session=abc; Path=/; HttpOnly"},
		}, Body: []byte(
			`<html><head><title>START-690 标题 | JavDB 成人影片數據庫</title>` +
				`<meta name="csrf-token" content="csrf-token-13" /></head><body>` +
				`<img src="https://c0.jdbstatic.com/covers/3n/3nOVnD.jpg">` +
				`<div class="panel-block"><strong>番號:</strong> START-690</div>` +
				`<div class="tile-images preview-images">` +
				`<video id="preview-video" data-url="/v/3nOVnD/preview_stream" ` +
				`poster="https://c0.jdbstatic.com/covers/3n/3nOVnD.jpg"></video></div>` +
				`<img src="https://c0.jdbstatic.com/samples/3n/3nOVnD_s_1.jpg">` +
				`</body></html>`)}, nil
	case strings.Contains(url, "pics.dmm.co.jp"):
		length := "2732"
		if strings.Contains(url, "/1start00690/") {
			length = "122912"
		}
		return HTTPResponse{Status: 200, Header: http.Header{
			"Content-Length": []string{length},
		}}, nil
	case strings.Contains(url, "api.video.dmm.co.jp/graphql"):
		// DMM 預告片存在但地區限制；JavDB 已有預告片時
		// 唔應該再探測／覆蓋。
		return HTTPResponse{Status: 200, Body: []byte(
			`{"data":{"legacySearchPPV":{"result":{"contents":[{` +
				`"id":"1start00690","sampleMovie":{"mp4Url":"https://tencc3001.dmm.co.jp/pv/token/1start006904k.mp4"},` +
				`"sampleImages":[{"largeUrl":"https://awsimgsrc.dmm.co.jp/pics_dig/digital/video/1start00690/1start00690jp-1.jpg"}]}]}}}}`)}, nil
	case strings.Contains(url, "tencc3001.dmm.co.jp"):
		return HTTPResponse{Status: 206, Body: make([]byte, 1024)}, nil
	case strings.Contains(url, "javdb.com/search"):
		// 日期番號搜尋只回 hyphen 另一部（Caribbeancom），
		// 底線一本道唔可以配中。
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/v/7ye7nV" class="box"><div class="cover">` +
				`<img src="https://c0.jdbstatic.com/covers/7y/7ye7nV.jpg"></div>` +
				`<div class="video-title"><strong>121026-001</strong> other</div>` +
				`<div class="meta">2026-12-10</div></a>`)}, nil
	case strings.Contains(url, "javbus.com/121026_001"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<h3>121026_001 标题</h3><a class="bigImage" href="/imgs/cover/22xy_b.jpg">` +
				`<img src="/imgs/cover/22xy_b.jpg"></a>` +
				`<div class="col-md-3 info">` +
				`<p><span class="header">識別碼:</span> 121026_001</p>` +
				`<p><span class="header">製作商:</span> <a href="/uncensored/studio/x">一本道</a></p></div>` +
				`<a href="/imgs/bigsample/22xy_b_1.jpg"><img src="/imgs/sample/22xy_1.jpg"></a>` +
				`<a href="/imgs/bigsample/22xy_b_2.jpg"><img src="/imgs/sample/22xy_2.jpg"></a>`)}, nil
	case strings.Contains(url, "1pondo.tv/moviepages/121026_001/images/str.jpg"):
		return HTTPResponse{Status: 200}, nil
	case strings.Contains(url, "smovie.1pondo.tv"):
		return HTTPResponse{Status: 206, Body: make([]byte, 1024)}, nil
	case strings.Contains(url, "javbus.com/121026-001"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<h3>121026-001 标题</h3><a class="bigImage" href="/imgs/cover/33ab_b.jpg">` +
				`<img src="/imgs/cover/33ab_b.jpg"></a>` +
				`<div class="col-md-3 info">` +
				`<p><span class="header">識別碼:</span> 121026-001</p>` +
				`<p><span class="header">製作商:</span> <a href="/uncensored/studio/y">カリビアンコム</a></p></div>` +
				`<a href="/imgs/bigsample/33ab_b_1.jpg"><img src="/imgs/sample/33ab_1.jpg"></a>`)}, nil
	case strings.Contains(url, "caribbeancom.com/moviepages/121026-001/images/l_l.jpg"):
		return HTTPResponse{Status: 200, Header: http.Header{
			"Content-Length": []string{"175091"}}}, nil
	case strings.Contains(url, "caribbeancom.com/moviepages/121026-001/images/l/"):
		if strings.Contains(url, "/l/003.jpg") {
			return HTTPResponse{Status: 404}, nil
		}
		return HTTPResponse{Status: 200, Header: http.Header{
			"Content-Length": []string{"158769"}}}, nil
	case strings.Contains(url, "smovie.caribbeancom.com"):
		return HTTPResponse{Status: 206, Body: make([]byte, 1024)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func TestJavBusFix13DbTrailerEndpointPriority(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	host := &javbusFix13Host{}
	host.state = map[string][]byte{}
	provider := module.provider(host)
	detail, _, err := provider.Detail(context.Background(), "START-690|v:3nOVnD")
	if err != nil {
		t.Fatalf("detail err=%v", err)
	}
	if detail.TrailerURL != "" { // fix23 唔用 JavDB 預告
		t.Fatalf("javdb trailer = %q", detail.TrailerURL)
	}
	for _, request := range host.requests {
		if strings.Contains(request.URL, "tencc3001.dmm.co.jp") {
			t.Fatalf("DMM trailer must not override/probe when JavDB trailer exists: %v", request.URL)
		}
	}
	// 劇照背景後補仍然官網優先（fix12 唔倒退）。
	media := javbusFix23Avmedia(t, provider, "START-690")
	images, _ := media["images"].([]any)
	if len(images) != 1 ||
		images[0] != "https://pics.dmm.co.jp/digital/video/1start00690/1start00690jp-1.jpg" {
		t.Fatalf("official stills = %v", media["images"])
	}
}

func TestJavBusFix13UncensoredStillsAndExactDateCode(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	// 一本道底線番號：JavDB 搜尋 hyphen 另一部唔配中，
	// 詳情跌返 JavBus，劇照 bigsample 唔俾 repair 清走。
	host := &javbusFix13Host{}
	provider := module.provider(host)
	detail, _, err := provider.Detail(context.Background(), "121026_001")
	if err != nil {
		t.Fatalf("1pondo detail err=%v", err)
	}
	if len(detail.Images) != 2 ||
		detail.Images[0] != "https://www.javbus.com/imgs/bigsample/22xy_b_1.jpg" {
		t.Fatalf("1pondo stills = %v", detail.Images)
	}
	if got := repairJavBusCover(detail.Images[0]); got != detail.Images[0] {
		t.Fatalf("repair must keep bigsample, got %q", got)
	}
	if detail.TrailerURL != "https://smovie.1pondo.tv/sample/movies/121026_001/1080p.mp4" {
		t.Fatalf("1pondo trailer = %q", detail.TrailerURL)
	}
	for _, request := range host.requests {
		if strings.Contains(request.URL, "/v/7ye7nV") {
			t.Fatalf("hyphen date code must not match underscore code: %v", request.URL)
		}
	}
	// Caribbeancom hyphen 番號：官網封面／劇照／樣片生效。
	host2 := &javbusFix13Host{}
	provider2 := module.provider(host2)
	detail2, _, err := provider2.Detail(context.Background(), "121026-001")
	if err != nil {
		t.Fatalf("caribbean detail err=%v", err)
	}
	if cover, _ := detail2.Cover.(string); cover !=
		"https://www.caribbeancom.com/moviepages/121026-001/images/l_l.jpg" {
		t.Fatalf("caribbean cover = %v", detail2.Cover)
	}
	if len(detail2.Images) != 2 ||
		detail2.Images[0] != "https://www.caribbeancom.com/moviepages/121026-001/images/l/001.jpg" {
		t.Fatalf("caribbean stills = %v", detail2.Images)
	}
	if detail2.TrailerURL != "https://smovie.caribbeancom.com/sample/movies/121026-001/1080p.mp4" {
		t.Fatalf("caribbean trailer = %q", detail2.TrailerURL)
	}
}
