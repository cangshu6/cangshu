package core

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

// fix22：日本AV 改 avbase 版試用，JavDB 版保留可切回。
// 本 test 用 mock __NEXT_DATA__（欄位形態跟 2026-11-04
// 真實擷取 schema：works/total/page、work.prefix/work_id/
// products/actors、talent.actors/meta.basic_info）驗：
// 列表清洗（VR/合集/BEST 剔、素人數字前綴清洗）、分頁、
// 番號搜尋、詳情（官網封面劇照、tag 中文對照＋非內容
// 排除＋對唔到保留日文、cast 可撳、JavTrailers 預告片
// 探測）、MGS sync 查鏈、女優搜尋別名對照／詳情／作品
// 分頁、切回 JavDB 後舊路照行。
type javbusFix22Host struct {
	moduleTestHost
}

func javbusFix22Page(props map[string]any) []byte {
	raw, _ := json.Marshal(map[string]any{
		"props": map[string]any{"pageProps": props},
	})
	return []byte(`<html><head><script id="__NEXT_DATA__" ` +
		`type="application/json">` + string(raw) +
		`</script></head><body></body></html>`)
}

func javbusFix22Work(prefix, workID, title string) map[string]any {
	return map[string]any{
		"id": 1, "prefix": prefix, "work_id": workID, "title": title,
		"min_date": "Fri Nov 12 2021 09:00:00 GMT+0900 (Japan Standard Time)",
		"actors": []any{map[string]any{
			"id": 11, "name": "夢見るぅ",
			"image_url": "https://pics.dmm.co.jp/mono/actjpgs/y.jpg",
		}},
		"products": []any{map[string]any{
			"id": 21, "product_id": "midv00001", "source": "fanza",
			"title": title,
			"image_url": "https://awsimgsrc.dmm.co.jp/pics_dig/" +
				"digital/video/midv00001/midv00001pl.jpg",
			"date": "Fri Nov 12 2021 10:00:00 GMT+0900",
			"maker":  map[string]any{"name": "ムーディーズ"},
			"label":  map[string]any{"name": "MOODYZ DIVA"},
			"series": map[string]any{"name": "シリーズ"},
			"sample_image_urls": []any{
				map[string]any{
					"s": "https://pics.dmm.co.jp/digital/video/" +
						"midv00001/midv00001-1.jpg",
					"l": "https://pics.dmm.co.jp/digital/video/" +
						"midv00001/midv00001jp-1.jpg",
				},
			},
			"iteminfo": map[string]any{
				"director": "監督", "volume": "156",
			},
		}},
	}
}

func (host *javbusFix22Host) Fetch(
	_ context.Context, request HTTPRequest,
) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	url := request.URL
	switch {
	case strings.Contains(url, "media.javtrailers.com"):
		if strings.Contains(url, "/midv00001/playlist.m3u8") {
			return HTTPResponse{Status: 206,
				Body: []byte("#EXTM3U\n")}, nil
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
	case strings.Contains(url, "avbase.net/works/recent"):
		works := []any{
			javbusFix22Work("moodyz", "MIDV-001", "通常作品"),
			javbusFix22Work("", "ABC-002", "VR専用作品"),
			javbusFix22Work("", "ABC-003", "女優ベスト総集編"),
			javbusFix22Work("", "259LUXU-1514", "素人作品"),
		}
		return HTTPResponse{Status: 200, Body: javbusFix22Page(
			map[string]any{"works": works, "page": 1})}, nil
	case strings.Contains(url, "avbase.net/works?q=IPZZ-048"):
		return HTTPResponse{Status: 200, Body: javbusFix22Page(
			map[string]any{
				"works": []any{javbusFix22Work("", "IPZZ-048", "検索作品")},
				"total": 1, "page": 1,
			})}, nil
	case strings.Contains(url, "avbase.net/works/moodyz:MIDV-001"):
		work := javbusFix22Work("moodyz", "MIDV-001", "通常作品")
		work["genres"] = []any{
			map[string]any{"id": 101, "name": "中出し"},
			map[string]any{"id": 102, "name": "単体作品"},
			map[string]any{"id": 103, "name": "4K撮影"},
			map[string]any{"id": 104, "name": "未知ジャンル"},
		}
		work["casts"] = []any{map[string]any{
			"actor": map[string]any{
				"id": 11, "name": "夢見るぅ",
				"image_url": "https://pics.dmm.co.jp/mono/actjpgs/y.jpg",
			},
		}}
		return HTTPResponse{Status: 200, Body: javbusFix22Page(
			map[string]any{"work": work})}, nil
	case strings.Contains(url, "avbase.net/works?q=ABW-001"):
		return HTTPResponse{Status: 200, Body: javbusFix22Page(
			map[string]any{
				"works": []any{javbusFix22Work("", "ABW-001", "MGS作品")},
				"total": 1, "page": 1,
			})}, nil
	case strings.Contains(url, "avbase.net/works/ABW-001"):
		work := javbusFix22Work("", "ABW-001", "MGS作品")
		work["products"] = []any{map[string]any{
			"id": 31, "product_id": "ABW-001", "source": "mgstage",
			"title": "MGS作品",
			"image_url": "https://image.mgstage.com/images/" +
				"prestige/abw/001/pb_e_abw-001.jpg",
			"maker": map[string]any{"name": "プレステージ"},
			"iteminfo": map[string]any{"volume": "120"},
		}}
		return HTTPResponse{Status: 200, Body: javbusFix22Page(
			map[string]any{"work": work})}, nil
	case strings.Contains(url, "avbase.net/talents/"):
		works := make([]any, 0, 30)
		for i := 0; i < 30; i++ {
			works = append(works, javbusFix22Work("", "MIDV-001", "作品"))
		}
		return HTTPResponse{Status: 200, Body: javbusFix22Page(
			map[string]any{
				"talent": map[string]any{
					"id": 39042,
					"actors": []any{
						map[string]any{"id": 11, "name": "夢見るぅ"},
						map[string]any{"id": 12, "name": "旧名"},
					},
					"primary": map[string]any{"name": "夢見るぅ"},
					"meta": map[string]any{
						"basic_info": map[string]any{
							"birthday": "2000-01-02", "height": "160",
							"bust": "88", "cup": "F", "waist": "58",
							"hip": "86", "blood_type": "A",
							"prefectures": "東京都", "hobby": "映画",
						},
					},
				},
				"works": works, "total": 45, "page": 1,
			})}, nil
	case strings.Contains(url, "javdb.com/censored"):
		return HTTPResponse{Status: 200, Body: []byte(
			javbusFix21List("cen", 1, 24))}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func javbusFix22Provider(t *testing.T, host *javbusFix22Host) Provider {
	t.Helper()
	if host.state == nil {
		host.state = map[string][]byte{}
	}
	host.state["module-javbus-sourceMode"] = []byte("avbase")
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

func TestJavBusFix22AvbaseCatalogCleaning(t *testing.T) {
	host := &javbusFix22Host{}
	provider := javbusFix22Provider(t, host)
	items, hasMore, err := provider.CatalogPage(
		context.Background(), 1, "censored")
	if err != nil {
		t.Fatal(err)
	}
	// VR／BEST 剔走，素人數字前綴清洗做 LUXU-1514。
	if len(items) != 2 || hasMore {
		t.Fatalf("items=%d hasMore=%v", len(items), hasMore)
	}
	if items[0].Remark != "MIDV-001" ||
		items[0].SourceID != "MIDV-001|av:moodyz:MIDV-001" {
		t.Fatalf("item0 = %+v", items[0])
	}
	if items[1].Remark != "LUXU-1514" {
		t.Fatalf("cleaned remark = %q", items[1].Remark)
	}
	if items[0].OnlineDate != "2021-11-12" {
		t.Fatalf("date = %q", items[0].OnlineDate)
	}
}

func TestJavBusFix22AvbaseSearchAndDetail(t *testing.T) {
	host := &javbusFix22Host{}
	provider := javbusFix22Provider(t, host)
	searcher, ok := providerAs[Searcher](provider)
	if !ok {
		t.Fatal("provider has no search")
	}
	items, _, err := searcher.Search(context.Background(), 1, "IPZZ-048")
	if err != nil || len(items) != 1 || items[0].Remark != "IPZZ-048" {
		t.Fatalf("search items=%v err=%v", items, err)
	}
	detail, _, err := provider.Detail(
		context.Background(), "MIDV-001|av:moodyz:MIDV-001")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(detail.TrailerURL, "media.javtrailers.com") {
		t.Fatalf("trailer = %q", detail.TrailerURL)
	}
	if len(detail.Images) != 1 ||
		!strings.Contains(detail.Images[0], "midv00001jp-1.jpg") {
		t.Fatalf("images = %v", detail.Images)
	}
	joined := strings.Join(detail.Tags, "\n")
	// 中出し -> 中出（App 詞彙）；単体作品／4K撮影排除；
	// 對唔到保留日文原文。
	if !strings.Contains(joined, "|中出") ||
		strings.Contains(joined, "単体作品") ||
		strings.Contains(joined, "4K撮影") ||
		!strings.Contains(joined, "未知ジャンル") {
		t.Fatalf("tags = %v", detail.Tags)
	}
	if !strings.Contains(detail.Diagnostic, "mode=avbase") ||
		!strings.Contains(detail.Diagnostic, "trailer=javtrailers") {
		t.Fatalf("diagnostic = %q", detail.Diagnostic)
	}
	if len(detail.Cast) != 1 ||
		!strings.HasPrefix(detail.Cast[0].Actor, "av-") {
		t.Fatalf("cast = %+v", detail.Cast)
	}
}

func TestJavBusFix22AvbaseMgsTrailer(t *testing.T) {
	host := &javbusFix22Host{}
	provider := javbusFix22Provider(t, host)
	detail, _, err := provider.Detail(context.Background(), "ABW-001")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(detail.TrailerURL, "sample.mgstage.com") ||
		!strings.Contains(detail.Diagnostic, "trailer=mgs") {
		t.Fatalf("trailer=%q diagnostic=%q",
			detail.TrailerURL, detail.Diagnostic)
	}
}

func TestJavBusFix22AvbaseActress(t *testing.T) {
	host := &javbusFix22Host{}
	provider := javbusFix22Provider(t, host)
	// 別名搜尋：女優頁 actors[] 對照先出，標題用正名。
	items, _, err := provider.CatalogPage(
		context.Background(), 1, "searchstar:旧名")
	if err != nil || len(items) != 1 || items[0].Title != "夢見るぅ" {
		t.Fatalf("searchstar items=%v err=%v", items, err)
	}
	detail, _, err := provider.Detail(
		context.Background(), items[0].SourceID)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"別名", "旧名", "2000-01-02", "160cm", "B88", "作品總數",
	} {
		if !strings.Contains(detail.Desc, want) {
			t.Fatalf("actress desc %q missing %q", detail.Desc, want)
		}
	}
	// 女優作品分頁：total=45，滿頁 30 -> hasMore。
	starCategory := "star:" +
		strings.TrimPrefix(items[0].SourceID, "actress:")
	works, hasMore, err := provider.CatalogPage(
		context.Background(), 1, starCategory)
	if err != nil || len(works) == 0 || !hasMore {
		t.Fatalf("works=%d hasMore=%v err=%v", len(works), hasMore, err)
	}
}

func TestJavBusFix22SwitchBackToJavdb(t *testing.T) {
	host := &javbusFix22Host{}
	provider := javbusFix22Provider(t, host)
	account, ok := provider.(AccountProvider)
	if !ok {
		t.Fatal("provider has no account")
	}
	result, err := account.Account(context.Background(),
		"setSourceMode", json.RawMessage(`{"mode":"javdb"}`))
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(result)
	if !strings.Contains(string(raw), `"sourceMode":"javdb"`) {
		t.Fatalf("account result = %s", raw)
	}
	if string(host.state["module-javbus-sourceMode"]) != "javdb" {
		t.Fatalf("persisted mode = %q",
			host.state["module-javbus-sourceMode"])
	}
	// 切回後有碼列表行 JavDB 舊路（mock javdb.com/censored）。
	items, _, err := provider.CatalogPage(
		context.Background(), 1, "censored")
	if err != nil || len(items) != 24 {
		t.Fatalf("javdb items=%d err=%v", len(items), err)
	}
}
