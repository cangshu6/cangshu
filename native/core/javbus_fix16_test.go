package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

// fix16：2026-12-15 用戶 Edge 登入實測（IPZZ-048）——
// 登入後預告片直鏈內嵌喺詳情頁 HTML 嘅
// #preview-video-box 容器入面 <video src="...mp4">，
// gallery 第一格 href="#preview-video-box"；未登入
// 嗰格 href="/login"、頁面冇 video src。唔係 endpoint
// 請求。fixture 全部假 URL。
type javbusFix16Host struct {
	moduleTestHost
	requests []HTTPRequest
}

func (host *javbusFix16Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	head := func(code, vid string) string {
		return `<html><head><title>` + code + ` 标题 | JavDB</title></head><body>` +
			`<img src="https://c0.jdbstatic.com/covers/vi/` + vid + `.jpg">` +
			`<div class="panel-block"><strong>番號:</strong> ` + code + `</div>`
	}
	tiles := func(vid string) string {
		return `<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/` + vid + `_l_1.jpg">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/` + vid + `_s_1.jpg"></a>` +
			`<a class="tile-item" href="https://c0.jdbstatic.com/samples/vi/` + vid + `_l_2.jpg">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/` + vid + `_s_2.jpg"></a>`
	}
	switch {
	case strings.Contains(url, "/v/vid161"):
		// 登入後：第一格預告片（tile-item + href=
		// #preview-video-box，縮圖 samples _s_0），容器
		// 單引號 id、video 屬性順序唔同、src 單引號
		// 帶 &amp;。
		body := head("ABC-161", "vid161") +
			`<a class="tile-item" href="#preview-video-box">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/vid161_s_0.jpg">` +
			`<span>預告片</span></a>` + tiles("vid161") +
			`<div class="modal" id='preview-video-box'><div>` +
			`<video controls poster="https://c0.jdbstatic.com/samples/vi/vid161_s_0.jpg" ` +
			`src='https://cdn.example.test/preview/vid161.mp4?sig=ok&amp;exp=1'></video>` +
			`</div></div></body></html>`
		return HTTPResponse{Status: 200, Body: []byte(body)}, nil
	case strings.Contains(url, "/v/vid162"):
		// 登入後 source 形態＋protocol-relative src。
		body := head("ABC-162", "vid162") +
			`<a class="tile-item" href="#preview-video-box">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/vid162_s_0.jpg">` +
			`<span>預告片</span></a>` + tiles("vid162") +
			`<div id="preview-video-box"><video controls>` +
			`<source type="video/mp4" src="//cdn.example.test/preview/vid162.mp4">` +
			`</video></div></body></html>`
		return HTTPResponse{Status: 200, Body: []byte(body)}, nil
	case strings.Contains(url, "/v/vid163"):
		// 未登入：第一格 href=/login、冇
		// #preview-video-box、冇 video。
		body := head("ABC-163", "vid163") +
			`<a class="tile-item" href="/login">` +
			`<img src="https://c0.jdbstatic.com/samples/vi/vid163_s_0.jpg">` +
			`<span>預告片</span></a>` + tiles("vid163") +
			`</body></html>`
		return HTTPResponse{Status: 200, Body: []byte(body)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix16Provider(t *testing.T, host *javbusFix16Host) Provider {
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

func TestJavBusFix16PreviewVideoBoxTrailer(t *testing.T) {
	host := &javbusFix16Host{}
	provider := javbusFix16Provider(t, host)
	ctx := context.Background()
	// 已保存登入（fix15 state 格式）裝 fix16 即生效，
	// 唔使重新登入。
	saved, _ := json.Marshal(map[string]any{
		"cookie":  "_jdb_session=logged-in; locale=zh",
		"ua":      "TestUA/1.0",
		"savedAt": 123456789,
		"expired": false,
	})
	host.state["module-javbus-auth"] = saved

	detail, _, err := provider.Detail(ctx, "ABC-161|v:vid161")
	if err != nil {
		t.Fatalf("vid161 detail err=%v", err)
	}
	if detail.TrailerURL !=
		"https://cdn.example.test/preview/vid161.mp4?sig=ok&exp=1" {
		t.Fatalf("vid161 trailer = %q", detail.TrailerURL)
	}
	// 劇照唔含預告片封面 _l_0，只出真劇照 _l_1/_l_2。
	if len(detail.Images) != 2 ||
		detail.Images[0] != "https://c0.jdbstatic.com/samples/vi/vid161_l_1.jpg" ||
		detail.Images[1] != "https://c0.jdbstatic.com/samples/vi/vid161_l_2.jpg" {
		t.Fatalf("vid161 stills = %v", detail.Images)
	}
	// 直鏈喺 HTML 抽到，唔可以再打 preview endpoint。
	for _, request := range host.requests {
		if strings.Contains(request.URL, "preview_stream") ||
			strings.Contains(request.URL, "preview-video") {
			t.Fatalf("unexpected preview endpoint request: %s", request.URL)
		}
	}

	detail, _, err = provider.Detail(ctx, "ABC-162|v:vid162")
	if err != nil {
		t.Fatalf("vid162 detail err=%v", err)
	}
	if detail.TrailerURL != "https://cdn.example.test/preview/vid162.mp4" {
		t.Fatalf("vid162 trailer = %q", detail.TrailerURL)
	}
	for _, image := range detail.Images {
		if strings.Contains(image, "_l_0.jpg") {
			t.Fatalf("vid162 stills contain preview thumb: %v", detail.Images)
		}
	}

	// 未登入：trailerUrl 空（唔出死掣），劇照一樣唔含
	// 預告片封面。
	delete(host.state, "module-javbus-auth")
	detail, _, err = provider.Detail(ctx, "ABC-163|v:vid163")
	if err != nil {
		t.Fatalf("vid163 detail err=%v", err)
	}
	if detail.TrailerURL != "" {
		t.Fatalf("vid163 anonymous trailer = %q, want empty", detail.TrailerURL)
	}
	if len(detail.Images) != 2 ||
		detail.Images[0] != "https://c0.jdbstatic.com/samples/vi/vid163_l_1.jpg" {
		t.Fatalf("vid163 stills = %v", detail.Images)
	}
}
