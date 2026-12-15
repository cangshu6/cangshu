package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"
)

// fix23：JavDB 主路（列表／詳情／女優／排行榜回復），
// 封面劇照查 avbase 官網無水印圖，預告片 JavTrailers／
// MGS，唔用 JavDB 登入預告；fix22 avbase 模式舊狀態同
// 目錄快取升級首次入 tab 清走。mock 形態跟 2026-12-15
// Oracle 第二部機實測：avbase 搜尋 works[].prefix/
// work_id/products[0].image_url、詳情 /works/<prefix>:
// <番號> sample_image_urls jp 圖。
type javbusFix23Host struct {
	moduleTestHost
	avBlocked bool
}

func javbusFix23Page(props map[string]any) []byte {
	raw, _ := json.Marshal(map[string]any{
		"props": map[string]any{"pageProps": props},
	})
	// 正常 avbase 頁尾有 challenge-platform script（實測
	// 2026-12-15），唔可以誤判被擋。
	return []byte(`<html><head><script id="__NEXT_DATA__" ` +
		`type="application/json">` + string(raw) +
		`</script></head><body><script src="/cdn-cgi/` +
		`challenge-platform/scripts/jsd/main.js"></script>` +
		`</body></html>`)
}

func javbusFix23Work(prefix, workID, productID, source, cover string) map[string]any {
	return map[string]any{
		"id": 1, "prefix": prefix, "work_id": workID, "title": "作品",
		"products": []any{map[string]any{
			"id": 21, "product_id": productID, "source": source,
			"title": "作品", "image_url": cover,
			"sample_image_urls": []any{
				map[string]any{
					"s": "https://pics.dmm.co.jp/digital/video/" +
						productID + "/" + productID + "-1.jpg",
					"l": "https://pics.dmm.co.jp/digital/video/" +
						productID + "/" + productID + "jp-1.jpg",
				},
				map[string]any{
					"l": "https://pics.dmm.co.jp/digital/video/" +
						productID + "/" + productID + "jp-2.jpg",
				},
			},
		}},
	}
}

func (host *javbusFix23Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	switch {
	case strings.Contains(url, "media.javtrailers.com"):
		if strings.Contains(url, "/midv00001/playlist.m3u8") {
			return HTTPResponse{Status: 200, Body: []byte(
				"#EXTM3U\n#EXTINF:6,\nseg-1.ts\n")}, nil
		}
		if strings.Contains(url, "/midv00001/seg-1.ts") {
			return HTTPResponse{Status: 206, Body: []byte("x")}, nil
		}
		return HTTPResponse{Status: 404}, errors.New("HTTP 404")
	case strings.Contains(url, "sync.happyav.eu.org/avbase/trailer"):
		raw, _ := json.Marshal(map[string]any{
			"trailerUrl": "https://sample.mgstage.com/sample/" +
				"prestige/abw/001/abw-001_sample.ism/request?pid=x",
		})
		return HTTPResponse{Status: 200, Body: raw}, nil
	case strings.Contains(url, "sample.mgstage.com"):
		return HTTPResponse{Status: 206, Body: []byte("x")}, nil
	case strings.Contains(url, "avbase.net/works?q=MIDV-001"):
		if host.avBlocked {
			return HTTPResponse{Status: 403,
				Body: []byte("Just a moment...")}, nil
		}
		return HTTPResponse{Status: 200, Body: javbusFix23Page(
			map[string]any{"works": []any{javbusFix23Work(
				"moodyz", "MIDV-001", "midv00001", "fanza",
				"https://awsimgsrc.dmm.co.jp/pics_dig/digital/"+
					"video/midv00001/midv00001pl.jpg")},
				"total": 1, "page": 1})}, nil
	case strings.Contains(url, "avbase.net/works/moodyz:MIDV-001"):
		return HTTPResponse{Status: 200, Body: javbusFix23Page(
			map[string]any{"work": javbusFix23Work(
				"moodyz", "MIDV-001", "midv00001", "fanza",
				"https://awsimgsrc.dmm.co.jp/pics_dig/digital/"+
					"video/midv00001/midv00001pl.jpg")})}, nil
	case strings.Contains(url, "avbase.net/works?q=ABW-001"):
		return HTTPResponse{Status: 200, Body: javbusFix23Page(
			map[string]any{"works": []any{javbusFix23Work(
				"prestige", "ABW-001", "118abw00001", "mgstage",
				"https://image.mgstage.com/images/prestige/"+
					"abw/001/pb_e_abw-001.jpg")},
				"total": 1, "page": 1})}, nil
	case strings.Contains(url, "avbase.net/works/prestige:ABW-001"):
		return HTTPResponse{Status: 200, Body: javbusFix23Page(
			map[string]any{"work": javbusFix23Work(
				"prestige", "ABW-001", "118abw00001", "mgstage",
				"https://image.mgstage.com/images/prestige/"+
					"abw/001/pb_e_abw-001.jpg")})}, nil
	case strings.Contains(url, "avbase.net/works?q="):
		// 其他番號 avbase 查唔到：回空，跌返後備圖。
		return HTTPResponse{Status: 200, Body: javbusFix23Page(
			map[string]any{"works": []any{}, "total": 0, "page": 1})}, nil
	case strings.Contains(url, "/v/vidmidv"):
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix21Detail("MIDV-001", "vidmidv",
				`<div id="preview-video-box"><video `+
					`src="https://h1.example.test/preview_videos/`+
					`midv.mp4/index.m3u8"></video></div>`))}, nil
	case strings.Contains(url, "/v/vidabw"):
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix21Detail("ABW-001", "vidabw", ""))}, nil
	case strings.Contains(url, "javdb") && strings.Contains(url, "/censored"):
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix21List("cen", 1, 24))}, nil
	case strings.Contains(url, "/searchstar/"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<div id="waterfall"><a class="avatar-box" ` +
				`href="https://www.javbus.com/star/abc123">` +
				`<img src="https://www.javbus.com/pics/actress/` +
				`abc123_a.jpg" title="夢見るぅ">` +
				`<date>夢見るぅ</date></a></div>`)}, nil
	case strings.Contains(url, "/star/abc123"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<div id="waterfall"><a class="movie-box" ` +
				`href="https://www.javbus.com/MIDV-001">` +
				`<img src="https://www.javbus.com/pics/thumb/` +
				`midv.jpg" title="t"><date>MIDV-001</date>` +
				`<date>2021-11-12</date></a></div>`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix23Provider(t *testing.T, host *javbusFix23Host) Provider {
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

func javbusFix23Avmedia(
	t *testing.T, provider Provider, code string,
) map[string]any {
	t.Helper()
	account, ok := provider.(AccountProvider)
	if !ok {
		t.Fatal("provider has no account")
	}
	result, err := account.Account(context.Background(), "avmedia",
		json.RawMessage(`{"code":"`+code+`"}`))
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(result)
	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatal(err)
	}
	return decoded
}

// 詳情先出 JavDB 資料（media=pending），背景 avmedia
// 後補 avbase 官網封面劇照＋JavTrailers 預告，JavDB
// 登入預告直鏈唔用；第二次開快取即出。
func TestJavBusFix23DetailAvbaseMediaJavTrailers(t *testing.T) {
	host := &javbusFix23Host{}
	provider := javbusFix23Provider(t, host)
	detail, _, err := provider.Detail(
		context.Background(), "MIDV-001|v:vidmidv")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(detail.Diagnostic, "media=pending") ||
		detail.TrailerURL != "" {
		t.Fatalf("first detail diagnostic=%q trailer=%q, "+
			"want pending + no javdb trailer",
			detail.Diagnostic, detail.TrailerURL)
	}
	media := javbusFix23Avmedia(t, provider, "MIDV-001")
	if !strings.Contains(media["cover"].(string), "midv00001pl.jpg") {
		t.Fatalf("backfill cover = %v", media["cover"])
	}
	images, _ := media["images"].([]any)
	if len(images) != 2 ||
		!strings.Contains(images[0].(string), "midv00001jp-1.jpg") {
		t.Fatalf("backfill images = %v", media["images"])
	}
	if !strings.Contains(media["trailerUrl"].(string),
		"media.javtrailers.com") ||
		media["trailerKind"] != "javtrailers" ||
		media["media"] != "avbase" {
		t.Fatalf("backfill media = %v", media)
	}
	// 第二次開詳情：快取即出官網圖＋預告掣。
	detail2, _, err := provider.Detail(
		context.Background(), "MIDV-001|v:vidmidv")
	if err != nil {
		t.Fatal(err)
	}
	cover, _ := detail2.Cover.(string)
	if !strings.Contains(cover, "midv00001pl.jpg") ||
		len(detail2.Images) != 2 ||
		!strings.Contains(detail2.TrailerURL, "media.javtrailers.com") ||
		!strings.Contains(detail2.Diagnostic, "media=avbase") {
		t.Fatalf("cached detail cover=%q images=%v trailer=%q diag=%q",
			cover, detail2.Images, detail2.TrailerURL,
			detail2.Diagnostic)
	}
}

// MGS 系：JavTrailers 404 跌 MGS 查鏈，封面 image.mgstage。
func TestJavBusFix23DetailMgsTrailer(t *testing.T) {
	host := &javbusFix23Host{}
	provider := javbusFix23Provider(t, host)
	detail, _, err := provider.Detail(
		context.Background(), "ABW-001|v:vidabw")
	if err != nil {
		t.Fatal(err)
	}
	_ = detail
	media := javbusFix23Avmedia(t, provider, "ABW-001")
	if !strings.Contains(media["cover"].(string), "image.mgstage.com") {
		t.Fatalf("backfill cover = %v, want mgstage official",
			media["cover"])
	}
	if !strings.Contains(media["trailerUrl"].(string),
		"sample.mgstage.com") || media["trailerKind"] != "mgs" {
		t.Fatalf("backfill media = %v", media)
	}
}

// avbase 被擋（403 挑戰）：跌返 JavDB 圖，詳情照出、
// 預告探測唔到唔出死掣，唔出錯圖。
func TestJavBusFix23AvbaseBlockedFallsBack(t *testing.T) {
	host := &javbusFix23Host{avBlocked: true}
	provider := javbusFix23Provider(t, host)
	detail, _, err := provider.Detail(
		context.Background(), "MIDV-001|v:vidmidv")
	if err != nil {
		t.Fatal(err)
	}
	cover, _ := detail.Cover.(string)
	if !strings.Contains(cover, "c0.jdbstatic.com") {
		t.Fatalf("cover = %q, want javdb fallback", cover)
	}
	if len(detail.Images) == 0 {
		t.Fatalf("images empty, want javdb stills fallback")
	}
	// 後補被擋：media=fallback，JavTrailers cid 構造
	// 探測照行（midv00001 命中）。
	media := javbusFix23Avmedia(t, provider, "MIDV-001")
	if media["media"] != "fallback" ||
		!strings.Contains(media["trailerUrl"].(string),
			"media.javtrailers.com") {
		t.Fatalf("backfill media = %v", media)
	}
}

// 列表：JavDB 主路照行；avmedia 快取有官網封面就換圖，
// 冇快取唔打 avbase 網絡（唔逐張爆打）。
func TestJavBusFix23CatalogJavdbAndCachedCover(t *testing.T) {
	host := &javbusFix23Host{}
	provider := javbusFix23Provider(t, host)
	cache, _ := json.Marshal(map[string]any{
		"CEN-001": map[string]any{
			"cover": "https://pics.dmm.co.jp/digital/video/" +
				"1cen00001/1cen00001pl.jpg",
			"images": []string{}, "products": []any{},
			"at": time.Now().UnixMilli(),
		},
	})
	host.state["module-javbus-avmedia"] = cache
	// state key 前綴由核心加；provider 建立後再寫要經
	// host.state 同一份 map，JS loadState 即時讀。
	items, _, err := provider.CatalogPage(
		context.Background(), 1, "censored")
	if err != nil || len(items) != 24 {
		t.Fatalf("items=%d err=%v", len(items), err)
	}
	cover, _ := items[0].Cover.(string)
	if !strings.Contains(cover, "1cen00001pl.jpg") {
		t.Fatalf("list cover = %q, want cached official", cover)
	}
	for _, request := range host.requests {
		if strings.Contains(request.URL, "avbase.net") {
			t.Fatalf("catalog should not fetch avbase: %s", request.URL)
		}
	}
}

// 舊 av- 追蹤 id：解碼名對返 JavBus star，作品列表照出。
func TestJavBusFix23LegacyAvFollow(t *testing.T) {
	host := &javbusFix23Host{}
	provider := javbusFix23Provider(t, host)
	// 夢見るぅ base64url
	encoded := "5aSi6KaL44KL44GF"
	items, _, err := provider.CatalogPage(
		context.Background(), 1, "star:av-"+encoded)
	if err != nil || len(items) != 1 || items[0].Remark != "MIDV-001" {
		t.Fatalf("legacy follow works=%v err=%v", items, err)
	}
}

// 升級清除：legacyCachePurgeInit 清目錄快取＋舊模式
// state，只清一次，第二次唔清新快取。
func TestJavBusFix23LegacyCachePurgeOnce(t *testing.T) {
	host := &javbusFix23Host{}
	host.state = map[string][]byte{
		"module-javbus-sourceMode": []byte("avbase"),
	}
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	Replace(module.descriptor(), func(Host) Provider {
		return module.provider(host)
	})
	t.Cleanup(func() { Unregister(javBusSourceID) })
	data := t.TempDir()
	engine := &nativeEngine{
		downloader:       &Downloader{cfg: Config{dataDir: data}},
		directory:        data,
		cacheDirectory:   t.TempDir(),
		catalogs:         map[string][]LibraryDrama{},
		catalogStates:    map[string]nativeCatalogState{},
		categoryOptions:  map[string][]Category{},
		categoryVersions: map[string]string{},
	}
	if _, ok := engine.downloader.provider(javBusSourceID); !ok {
		t.Fatal("javbus provider missing")
	}
	engine.catalogs["javbus|censored"] = []LibraryDrama{
		{Remark: "MIDV-001"},
	}
	engine.catalogs["other|censored"] = []LibraryDrama{
		{Remark: "KEEP-001"},
	}
	if _, err := engine.sourceAccount(context.Background(),
		javBusSourceID, "legacyCachePurgeInit", nil); err != nil {
		t.Fatal(err)
	}
	if len(engine.catalogs["javbus|censored"]) != 0 {
		t.Fatalf("stale catalog not purged: %v", engine.catalogs)
	}
	if len(engine.catalogs["other|censored"]) != 1 {
		t.Fatalf("other source catalog purged: %v", engine.catalogs)
	}
	if string(host.state["module-javbus-sourceMode"]) != "" {
		t.Fatalf("sourceMode state = %q, want cleared",
			host.state["module-javbus-sourceMode"])
	}
	engine.catalogs["javbus|censored"] = []LibraryDrama{
		{Remark: "CEN-001"},
	}
	if _, err := engine.sourceAccount(context.Background(),
		javBusSourceID, "legacyCachePurgeInit", nil); err != nil {
		t.Fatal(err)
	}
	if len(engine.catalogs["javbus|censored"]) != 1 {
		t.Fatalf("second purge cleared fresh catalog: %v",
			engine.catalogs)
	}
}

// ---- 故障注入（第一段閘證據） ----

type javbusFix23FaultHost struct {
	javbusFix23Host
	mode string
}

func (host *javbusFix23FaultHost) Fetch(
	ctx context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	url := request.URL
	switch host.mode {
	case "empty":
		if strings.Contains(url, "avbase.net/works?q=") {
			return HTTPResponse{Status: 200, Body: javbusFix23Page(
				map[string]any{"works": []any{}, "total": 0})}, nil
		}
	case "malformed":
		if strings.Contains(url, "avbase.net") {
			return HTTPResponse{Status: 200,
				Body: []byte("<html>no next data</html>")}, nil
		}
	case "vr":
		if strings.Contains(url, "avbase.net/works?q=ABC-002") {
			return HTTPResponse{Status: 200, Body: javbusFix23Page(
				map[string]any{"works": []any{func() map[string]any {
					work := javbusFix23Work("", "ABC-002",
						"abc00002", "fanza",
						"https://pics.dmm.co.jp/x.jpg")
					work["title"] = "VR専用作品"
					return work
				}()}, "total": 1})}, nil
		}
	case "placeholder":
		if strings.Contains(url, "avbase.net/works?q=MIDV-001") {
			return HTTPResponse{Status: 200, Body: javbusFix23Page(
				map[string]any{"works": []any{javbusFix23Work(
					"moodyz", "MIDV-001", "midv00001", "fanza",
					"https://pics.dmm.co.jp/digital/video/"+
						"midv00001/midv00001pl.jpg")},
					"total": 1})}, nil
		}
		if strings.Contains(url, "avbase.net/works/moodyz:MIDV-001") {
			return HTTPResponse{Status: 200, Body: javbusFix23Page(
				map[string]any{"work": javbusFix23Work(
					"moodyz", "MIDV-001", "midv00001", "fanza",
					"https://pics.dmm.co.jp/digital/video/"+
						"midv00001/midv00001pl.jpg")})}, nil
		}
		if strings.Contains(url, "pics.dmm.co.jp") &&
			request.Method == "HEAD" {
			return HTTPResponse{Status: 200, Header: map[string][]string{
				"Content-Length": {"2732"},
			}}, nil
		}
	case "segment403":
		if strings.Contains(url, "media.javtrailers.com") {
			if strings.Contains(url, "playlist.m3u8") {
				return HTTPResponse{Status: 200, Body: []byte(
					"#EXTM3U\nseg-1.ts\n")}, nil
			}
			return HTTPResponse{Status: 403},
				errors.New("HTTP 403")
		}
		if strings.Contains(url, "sync.happyav.eu.org/avbase/trailer") {
			return HTTPResponse{Status: 200,
				Body: []byte(`{"trailerUrl":""}`)}, nil
		}
	case "proxy":
		if strings.Contains(url, "avbase.net") {
			return HTTPResponse{Status: 403,
				Body: []byte("Just a moment...")}, nil
		}
		if strings.Contains(url, "sync.happyav.eu.org/javdb/account") {
			raw, _ := json.Marshal(map[string]any{
				"ok": true,
				"cover": "https://pics.dmm.co.jp/digital/video/" +
					"midv00001/midv00001pl.jpg",
				"images": []string{
					"https://pics.dmm.co.jp/digital/video/" +
						"midv00001/midv00001jp-1.jpg"},
				"trailerUrl":  "",
				"trailerKind": "none",
				"media":       "avbase",
			})
			return HTTPResponse{Status: 200, Body: raw}, nil
		}
	}
	return host.javbusFix23Host.Fetch(ctx, request)
}

func javbusFix23FaultProvider(
	t *testing.T, mode string,
) (Provider, *javbusFix23FaultHost) {
	t.Helper()
	host := &javbusFix23FaultHost{mode: mode}
	host.state = map[string][]byte{}
	token, _ := json.Marshal(map[string]string{
		"token": "test-token", "serverUrl": "https://sync.happyav.eu.org",
	})
	host.state["module-javbus-api"] = token
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	return module.provider(host), host
}

// avbase 空結果／格式變：後補回 fallback，唔 crash、唔錯圖。
func TestJavBusFix23FaultEmptyAndMalformed(t *testing.T) {
	for _, mode := range []string{"empty", "malformed"} {
		provider, _ := javbusFix23FaultProvider(t, mode)
		media := javbusFix23Avmedia(t, provider, "MIDV-001")
		if media["media"] != "fallback" || media["cover"] != "" {
			t.Fatalf("%s media = %v", mode, media)
		}
	}
}

// 分割版/VR 精確番號都唔用：唔出錯圖。
func TestJavBusFix23FaultVrFiltered(t *testing.T) {
	provider, _ := javbusFix23FaultProvider(t, "vr")
	media := javbusFix23Avmedia(t, provider, "ABC-002")
	if media["cover"] != "" || media["media"] != "fallback" {
		t.Fatalf("vr media = %v", media)
	}
}

// DMM placeholder 細圖當冇圖。
func TestJavBusFix23FaultPlaceholderCover(t *testing.T) {
	provider, _ := javbusFix23FaultProvider(t, "placeholder")
	media := javbusFix23Avmedia(t, provider, "MIDV-001")
	if media["cover"] != "" {
		t.Fatalf("placeholder cover = %v", media["cover"])
	}
}

// playlist 200 但 segment 403：唔出死掣。
func TestJavBusFix23FaultTrailerSegment403(t *testing.T) {
	provider, _ := javbusFix23FaultProvider(t, "segment403")
	media := javbusFix23Avmedia(t, provider, "MIDV-001")
	if media["trailerUrl"] != "" {
		t.Fatalf("trailer = %v, want empty", media["trailerUrl"])
	}
}

// App 直連 avbase 403：經中間層代查攞到官網圖。
func TestJavBusFix23FaultProxyFallback(t *testing.T) {
	provider, _ := javbusFix23FaultProvider(t, "proxy")
	media := javbusFix23Avmedia(t, provider, "MIDV-001")
	if media["media"] != "avbase-proxy" ||
		!strings.Contains(media["cover"].(string), "midv00001pl.jpg") {
		t.Fatalf("proxy media = %v", media)
	}
}

// avmedia 快取損壞：詳情照出，唔 crash。
func TestJavBusFix23FaultCorruptCache(t *testing.T) {
	host := &javbusFix23Host{}
	provider := javbusFix23Provider(t, host)
	host.state["module-javbus-avmedia"] = []byte("{not json")
	detail, _, err := provider.Detail(
		context.Background(), "MIDV-001|v:vidmidv")
	if err != nil || detail.Title == "" {
		t.Fatalf("detail = %+v err=%v", detail, err)
	}
	media := javbusFix23Avmedia(t, provider, "MIDV-001")
	if media["media"] != "avbase" {
		t.Fatalf("media after corrupt cache = %v", media)
	}
}
