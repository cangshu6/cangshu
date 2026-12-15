package core

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// JavBus 日本AV 內建源：註冊、tabOnly 標記、origin builtin、
// 唔入 modules()、唔落盤；categories/resolveMedia 唔使網絡。
func TestJavBusSourceRegistration(t *testing.T) {
	data := t.TempDir()
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: data}}, directory: data}
	t.Cleanup(func() { Unregister(javBusSourceID) })

	engine.registerJavBusSource()
	if !nativeSourceAvailable(javBusSourceID) || !isJavBusSource(" JavBus ") {
		t.Fatal("javbus source was not registered")
	}
	descriptor, ok := registeredDescriptor(javBusSourceID)
	if !ok {
		t.Fatal("javbus descriptor missing")
	}
	if descriptor.Name != "日本AV" || !descriptor.Adult || !descriptor.TabOnly ||
		!descriptor.MetadataOnly ||
		descriptor.BaseURL != "https://javdb.com" || descriptor.CoverAlign != "right" ||
		!descriptor.AllowEmptyCatalog || !descriptor.NoDownload {
		t.Fatalf("descriptor = %+v", descriptor)
	}
	hosts := strings.Join(descriptor.Hosts, ",")
	if hosts != "javbus.com,www.javbus.com,javdb.com,javdb581.com,javdb582.com,c0.jdbstatic.com,www.avbase.net,avbase.net,pics.dmm.co.jp,awsimgsrc.dmm.co.jp,api.video.dmm.co.jp,image.mgstage.com,media.javtrailers.com,sample.mgstage.com,cc3001.dmm.co.jp,tencc3001.dmm.co.jp,www.caribbeancom.com,smovie.caribbeancom.com,www.1pondo.tv,smovie.1pondo.tv,www.10musume.com,smovie.10musume.com,www.pacopacomama.com,smovie.pacopacomama.com,fc2db.net,img.fc2db.net,sample.heyzo.com,my.cdn.tokyo-hot.com,sample.heydouga.com,adult.contents.fc2.com,sync.happyav.eu.org" {
		t.Fatalf("hosts = %q", hosts)
	}
	// source list：tabOnly json 標記 + origin builtin + search/metadata。
	var info *nativeSourceInfo
	list := engine.sourceList()
	for i := range list {
		if list[i].ID == javBusSourceID {
			info = &list[i]
		}
	}
	if info == nil {
		t.Fatal("javbus missing from source list")
	}
	if !info.TabOnly || info.Origin != moduleOriginBuiltin || !info.Adult ||
		!info.Search || !info.Metadata || info.Download || info.MacCms {
		t.Fatalf("source info = %+v", *info)
	}
	if descriptor.ValidCategory == nil || !descriptor.ValidCategory("censored") ||
		!descriptor.ValidCategory("genre:1") || !descriptor.ValidCategory("uncensored-genre:gre022") ||
		!descriptor.ValidCategory("searchstar:三上悠亜") || descriptor.ValidCategory("bogus:1") {
		t.Fatal("validCategory does not follow the javbus contract")
	}
	raw, err := json.Marshal(info)
	if err != nil || !strings.Contains(string(raw), `"tabOnly":true`) {
		t.Fatalf("tabOnly json = %s, %v", raw, err)
	}

	// 唔落盤、唔入 modules()（模組頁唔出現）。
	if _, err := os.Stat(filepath.Join(data, moduleDirectory, javBusSourceID)); !os.IsNotExist(err) {
		t.Fatalf("javbus source was written as a module: %v", err)
	}
	modules, err := engine.modules()
	if err != nil {
		t.Fatal(err)
	}
	for _, module := range modules {
		if module.ID == javBusSourceID {
			t.Fatal("javbus appeared in modules()")
		}
	}

	provider, ok := engine.downloader.provider(javBusSourceID)
	if !ok {
		t.Fatal("javbus provider missing")
	}
	categories, err := provider.Categories(context.Background(), false)
	if err != nil {
		t.Fatal(err)
	}
	want := []Category{
		{ID: "censored", Name: "有碼"},
		{ID: "uncensored", Name: "無碼"},
		{ID: "fc2", Name: "FC2"},
		{ID: "actresses", Name: "女優"},
		{ID: "actresses-uncensored", Name: "無碼女優"},
		{ID: "rank:daily", Name: "排行榜"},
	}
	if len(categories) != len(want) {
		t.Fatalf("categories = %+v", categories)
	}
	for i := range want {
		if categories[i] != want[i] {
			t.Fatalf("categories[%d] = %+v, want %+v", i, categories[i], want[i])
		}
	}
	if _, err := provider.ResolveMedia(context.Background(), Task{}); err == nil ||
		!strings.Contains(err.Error(), "不提供播放") {
		t.Fatalf("resolveMedia error = %v", err)
	}

	// 重複註冊冪等（setModuleKey 重載後再行一次）。
	engine.registerJavBusSource()
	if !nativeSourceAvailable(javBusSourceID) {
		t.Fatal("javbus source lost after re-register")
	}
}

// metadataOnlyDetailProvider 係 detail 冇分集嘅假 provider，
// 用嚟驗 nativeDetail 嘅空分集守衛分流。
type metadataOnlyDetailProvider struct {
	descriptor SourceDescriptor
}

func (p metadataOnlyDetailProvider) Descriptor() SourceDescriptor { return p.descriptor }
func (p metadataOnlyDetailProvider) Categories(context.Context, bool) ([]Category, error) {
	return nil, nil
}
func (p metadataOnlyDetailProvider) CatalogPage(context.Context, int, string) ([]Drama, bool, error) {
	return nil, false, nil
}
func (p metadataOnlyDetailProvider) Detail(_ context.Context, sourceID string) (Drama, []Chapter, error) {
	return Drama{ID: ProviderDramaID(p.descriptor.ID, sourceID), Title: "TIKB-231"}, nil, nil
}
func (p metadataOnlyDetailProvider) ResolveMedia(context.Context, Task) (ProviderMedia, error) {
	return ProviderMedia{}, nil
}

// JavBus 詳情永遠冇分集（只做資料）：nativeDetail 唔可以因
// chapters 為空回「该剧暂时没有可播放的分集」——嗰個係列表入到、
// 詳情永遠載入失敗嘅根因。一般播放源空分集照舊擋。
func TestNativeDetailMetadataOnlyEmptyChapters(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}}
	for _, tc := range []struct {
		id           string
		metadataOnly bool
		wantErr      bool
	}{
		{"javbus-detail-test", true, false},
		{"playback-detail-test", false, true},
	} {
		descriptor := SourceDescriptor{ID: tc.id, Name: tc.id, MetadataOnly: tc.metadataOnly}
		Replace(descriptor, func(Host) Provider {
			return metadataOnlyDetailProvider{descriptor: descriptor}
		})
		t.Cleanup(func() { Unregister(tc.id) })
		result, err := engine.nativeDetail(context.Background(), LibraryDrama{
			ID: ProviderDramaID(tc.id, "TIKB-231"), Source: tc.id, SourceID: "TIKB-231",
		})
		if tc.wantErr {
			if err == nil || !strings.Contains(err.Error(), "没有可播放的分集") {
				t.Fatalf("%s: err = %v, want empty-chapters guard", tc.id, err)
			}
			continue
		}
		if err != nil {
			t.Fatalf("%s: nativeDetail err = %v", tc.id, err)
		}
		payload, ok := result.(map[string]any)
		if !ok {
			t.Fatalf("%s: result = %T", tc.id, result)
		}
		chapters, ok := payload["chapters"].([]Chapter)
		if !ok || chapters == nil || len(chapters) != 0 {
			t.Fatalf("%s: chapters = %#v, want empty non-nil slice", tc.id, payload["chapters"])
		}
	}
}

// javbusListHost 回固定列表 HTML，驗 parseMovieList 封面改寫。
type javbusListHost struct {
	moduleTestHost
	body string
}

func (host *javbusListHost) Fetch(_ context.Context, _ HTTPRequest) (HTTPResponse, error) {
	return HTTPResponse{Status: 200, Body: []byte(host.body)}, nil
}

// 列表 thumb（147×200）要改寫做 /pics/cover/<code>_b.jpg 大圖，
// 唔符合 thumb 形態嘅原樣保留；搜尋／女優作品／tag 列表共用
// parseMovieList，呢度以 catalogPage 一併覆蓋。
func TestJavBusListCoverLarge(t *testing.T) {
	html := `<div id="waterfall">` +
		`<a class="movie-box" href="https://www.javbus.com/ABC-123">` +
		`<img src="https://www.javbus.com/pics/thumb/abc123.jpg" title="t1">` +
		`<date>ABC-123</date><date>2026-01-01</date></a>` +
		`<a class="movie-box" href="https://www.javbus.com/DEF-456">` +
		`<img src="/pics/thumb/def456.jpg?v=2" title="t2">` +
		`<date>DEF-456</date><date>2026-01-02</date></a>` +
		`<a class="movie-box" href="https://www.javbus.com/GHI-789">` +
		`<img src="https://www.javbus.com/pics/cover/ghi789_b.jpg" title="t3">` +
		`<date>GHI-789</date><date>2026-01-03</date></a>` +
		`<a class="movie-box" href="https://www.javbus.com/JKL-012">` +
		`<img src="https://cdn.example.invalid/other/jkl012.png" title="t4">` +
		`<date>JKL-012</date><date>2026-01-04</date></a></div>`
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	items, _, err := module.provider(&javbusListHost{body: html}).
		CatalogPage(context.Background(), 1, "censored")
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"https://www.javbus.com/pics/cover/abc123_b.jpg",
		"https://www.javbus.com/pics/cover/def456_b.jpg?v=2",
		"https://www.javbus.com/pics/cover/ghi789_b.jpg",
		"https://cdn.example.invalid/other/jkl012.png",
	}
	if len(items) != len(want) {
		t.Fatalf("items = %d, want %d (%+v)", len(items), len(want), items)
	}
	for i := range want {
		if items[i].Cover != want[i] {
			t.Errorf("items[%d].Cover = %q, want %q", i, items[i].Cover, want[i])
		}
	}
}

// javbusFlakyHost 前兩次回 503（站方限流），第三次回列表，
// 驗退避重試；之後同頁再攞應行快取唔再打站。
type javbusFlakyHost struct {
	moduleTestHost
	calls int
	body  string
}

func (host *javbusFlakyHost) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	if strings.Contains(request.URL, "javdb") {
		// JavDB 回空列表，跌返 JavBus 後備路。
		return HTTPResponse{Status: 200, Body: []byte("<html></html>")}, nil
	}
	host.calls++
	if host.calls <= 2 {
		return HTTPResponse{Status: 503, Body: []byte("busy")}, errors.New("HTTP 503")
	}
	return HTTPResponse{Status: 200, Body: []byte(host.body)}, nil
}

func TestJavBusRateLimitRetryAndCache(t *testing.T) {
	html := `<div id="waterfall"><a class="movie-box" href="https://www.javbus.com/ABC-123">` +
		`<img src="https://www.javbus.com/pics/thumb/abc123.jpg" title="t1">` +
		`<date>ABC-123</date><date>2026-01-01</date></a></div>`
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	host := &javbusFlakyHost{body: html}
	provider := module.provider(host)
	items, _, err := provider.CatalogPage(context.Background(), 1, "censored")
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 1 || host.calls != 3 {
		t.Fatalf("items=%d calls=%d, want 1 item after 2x503+retry", len(items), host.calls)
	}
	items, _, err = provider.CatalogPage(context.Background(), 1, "censored")
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 1 || host.calls != 3 {
		t.Fatalf("cached: items=%d calls=%d, want cache hit no extra fetch", len(items), host.calls)
	}
}

// javdbHost 按 URL 回 JavDB fixture，驗主源列表/詳情/女優解析，
// 磁力連結唔入結果。
type javdbHost struct{ moduleTestHost }

func (host *javdbHost) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	switch {
	case strings.Contains(request.URL, "/censored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/v/WzM6g" class="box" title="t"><div class="cover">` +
				`<img src="https://c0.jdbstatic.com/covers/wz/WzM6g.jpg"></div>` +
				`<div class="video-title"><strong>ABW-001</strong> 標題一</div>` +
				`<div class="meta">2020-08-28</div>` +
				`<span class="tag is-success">含磁鏈</span></a>` +
				`<a href="/censored?page=2">2</a>`)}, nil
	case strings.Contains(request.URL, "/search?q=ABW-001"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/v/WzM6g" class="box"><div class="video-title">` +
				`<strong>ABW-001</strong> 標題一</div></a>`)}, nil
	case strings.Contains(request.URL, "/v/WzM6g"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<title> ABW-001 標題一 | JavDB 成人影片數據庫 </title>` +
				`<meta property="og:image" content="https://c0.jdbstatic.com/covers/wz/WzM6g.jpg">` +
				`<div class="panel-block first-block"><strong>番號:</strong>` +
				`<span class="value"><a href="/video_codes/ABW">ABW</a>-001</span></div>` +
				`<div class="panel-block"><strong>日期:</strong><span class="value">2020-08-28</span></div>` +
				`<div class="panel-block"><strong>片商:</strong><span class="value">` +
				`<a href="/makers/6M?f=download">プレステージ</a></span></div>` +
				`<div class="panel-block"><strong>類別:</strong><span class="value">` +
				`<a href="/tags?c5=14">乳交</a></span></div>` +
				`<div class="panel-block"><strong>演員:</strong><span class="value">` +
				`<a class="actor-female" href="/actors/69A0">河合あすな</a></span></div>` +
				`<a href="magnet:?xt=urn:btih:DEADBEEF">磁力</a>`)}, nil
	case strings.Contains(request.URL, "/actors/69A0"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<title> 河合明日菜 | JavDB 成人影片數據庫 </title>` +
				`<img class="avatar" src="https://c0.jdbstatic.com/avatars/69/69A0.jpg">`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func TestJavDBPrimarySource(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	provider := module.provider(&javdbHost{})
	items, hasMore, err := provider.CatalogPage(context.Background(), 1, "censored")
	if err != nil || len(items) != 1 || !hasMore {
		t.Fatalf("catalog items=%+v hasMore=%v err=%v", items, hasMore, err)
	}
	if items[0].SourceID != "ABW-001|v:WzM6g" || items[0].Remark != "ABW-001" ||
		!strings.Contains(items[0].Cover.(string), "c0.jdbstatic.com") {
		t.Fatalf("item = %+v", items[0])
	}
	result, _, err := provider.Detail(context.Background(), "ABW-001")
	if err != nil {
		t.Fatal(err)
	}
	drama := result
	joined := strings.Join(drama.Tags, " ")
	if !strings.Contains(joined, "studio|db-6M|") ||
		!strings.Contains(joined, "genre|db-c5-14_") ||
		strings.Contains(joined+drama.Desc, "magnet") {
		t.Fatalf("tags=%q desc=%q", joined, drama.Desc)
	}
	cast := drama.Cast
	if len(cast) != 1 || cast[0].Actor != "db-69A0" ||
		cast[0].Avatar != "https://c0.jdbstatic.com/avatars/69/69A0.jpg" {
		t.Fatalf("cast = %+v", cast)
	}
	actress, _, err := provider.Detail(context.Background(), "actress:db-69A0")
	if err != nil {
		t.Fatal(err)
	}
	if actress.Title != "河合明日菜" {
		t.Fatalf("actress = %+v", actress)
	}
}

// fix5：無碼封面 /imgs/thumbs + 詳情 /imgs/cover 正規化、
// 女優分頁 /actors/censored、filter category、hasMore 嚴格判斷、
// 封面 Referer 按 host、舊 URL 修復、大圖跌縮圖後備。
type javbusURLHost struct {
	moduleTestHost
	urls []string
}

func (host *javbusURLHost) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.urls = append(host.urls, request.URL)
	switch {
	case strings.Contains(request.URL, "/actors/censored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/actors/Ab1" title="女優一"><figure class="avatar"><img src="https://c0.jdbstatic.com/avatars/ab/Ab1.jpg"></figure><strong>女優一</strong></a>` +
				`<a href="/actors/censored?page=2">2</a>`)}, nil
	case strings.Contains(request.URL, "javdb.com/censored?vft=2") ||
		strings.Contains(request.URL, "/censored?vft=2") ||
		strings.Contains(request.URL, "/censored?vft=1&vst=1") ||
		strings.Contains(request.URL, "/rankings/movies"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/v/ZN3EA" class="box"><div class="cover"><img src="https://c0.jdbstatic.com/covers/zn/ZN3EA.jpg"></div>` +
				`<div class="video-title"><strong>DV-1494</strong> t</div><div class="meta">2026-01-01</div></a>`)}, nil
	case strings.Contains(request.URL, "/v/ZN3EA"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<title> DV-1494 t | JavDB </title>` +
				`<img class="video-cover" src="https://c0.jdbstatic.com/covers/zn/ZN3EA.jpg">` +
				`<div class="panel-block"><strong>番號:</strong><span class="value">DV-1494</span></div>` +
				`<div class="panel-block"><strong>導演:</strong><span class="value"><a href="/directors/gy0y">y.10432</a></span></div>` +
				`<div class="panel-block"><strong>片商:</strong><span class="value"><a href="/makers/q6">SOD Create</a></span></div>` +
				`<a class="preview-video-container" data-auth-open="signin" href="/login">` +
				`<span>預告片</span><img src="https://c0.jdbstatic.com/covers/zn/ZN3EA.jpg" class="video-cover">` +
				`<video src="https://c0.jdbstatic.com/previews/zn/ZN3EA.mp4"></video></a>` +
				`<a class="tile-item" href="https://c0.jdbstatic.com/samples/zn/ZN3EA_l_0.jpg"><img src="https://c0.jdbstatic.com/samples/zn/ZN3EA_s_0.jpg"></a>` +
				`<a class="tile-item" href="https://c0.jdbstatic.com/samples/zn/ZN3EA_l_1.jpg"><img src="https://c0.jdbstatic.com/samples/zn/ZN3EA_s_1.jpg"></a>` +
				`<a class="tile-item" href="https://c0.jdbstatic.com/samples/zn/ZN3EA_l_2.jpg"><img src="https://c0.jdbstatic.com/samples/zn/ZN3EA_s_2.jpg"></a>`)}, nil
	case strings.Contains(request.URL, "/search?q="):
		// tag 列表行搜尋類別名，分頁 href 用 &amp; 分隔
		// （/search?f=all&amp;page=2&amp;q=...，實測格式）。
		return HTTPResponse{Status: 200, Body: []byte(
			`<a href="/v/TagPg1" class="box"><div class="video-title"><strong>TAG-001</strong> t</div><div class="meta">2026-01-01</div></a>` +
				`<a href="/search?f=all&amp;page=2&amp;q=%E5%A4%9AP">2</a>`)}, nil
	case strings.Contains(request.URL, "/uncensored"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<div id="waterfall"><a class="movie-box" href="https://www.javbus.com/121026_001">` +
				`<img src="/imgs/thumbs/22xy.jpg" title="t"><date>121026_001</date><date>2026-12-10</date></a></div>`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func TestJavBusFix5CoversFiltersPaging(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	host := &javbusURLHost{}
	provider := module.provider(host)

	// 無碼封面 /imgs/ id 空間同有碼 /pics/ 撞名（22xy 嘅
	// /pics/cover 係另一部作品），唔可以跨命名空間；fix10
	// 實測帶 Referer /imgs/cover/22xy_b.jpg 200 且同詳情
	// bigImage 對得上，用同命名空間大圖，唔再回空。
	items, _, err := provider.CatalogPage(context.Background(), 1, "uncensored")
	if err != nil || len(items) != 1 {
		t.Fatalf("uncensored items=%+v err=%v urls=%v", items, err, host.urls)
	}
	if got := items[0].Cover.(string); got != "https://www.javbus.com/imgs/cover/22xy_b.jpg" {
		t.Fatalf("uncensored cover = %q", got)
	}

	// 女優列表行 /actors/censored 分頁，hasMore 認 page=2 連結。
	items, hasMore, err := provider.CatalogPage(context.Background(), 1, "actresses")
	if err != nil || len(items) != 1 || !hasMore {
		t.Fatalf("actresses items=%+v hasMore=%v err=%v urls=%v", items, hasMore, err, host.urls)
	}
	if !strings.Contains(host.urls[len(host.urls)-1], "/actors/censored") {
		t.Fatalf("actresses url = %v", host.urls)
	}

	// tag 列表分頁：genre db tag 行搜尋，&amp; 分頁連結要認
	// hasMore，下一頁 URL 帶 page=2（之前只顯示一頁）。
	items, hasMore, err = provider.CatalogPage(context.Background(), 1, "genre:db-c5-24_5aSaUA")
	if err != nil || len(items) != 1 || !hasMore {
		t.Fatalf("tag genre items=%+v hasMore=%v err=%v urls=%v", items, hasMore, err, host.urls)
	}
	if _, _, err := provider.CatalogPage(context.Background(), 2, "genre:db-c5-24_5aSaUA"); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(host.urls[len(host.urls)-1], "page=2") {
		t.Fatalf("tag genre page2 url = %v", host.urls)
	}

	// 發布日期排序：censored|date 行 JavDB vst=1（實測
	// 2026-12-15 /censored?vst=1 係發布日期降序，同預設唔同）。
	if _, _, err := provider.CatalogPage(context.Background(), 1, "censored|date"); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(host.urls[len(host.urls)-1], "vst=1") {
		t.Fatalf("censored|date url = %v", host.urls)
	}

	// filter：含字幕、排行榜日榜單頁 hasMore=false。
	if _, _, err := provider.CatalogPage(context.Background(), 1, "censored|sub"); err != nil {
		t.Fatal(err)
	}
	// 域名輪換分散限流，起點唔固定主域，只驗路徑參數。
	if !strings.Contains(host.urls[len(host.urls)-1], "/censored?vft=2") {
		t.Fatalf("censored|sub url = %v", host.urls)
	}
	_, hasMore, err = provider.CatalogPage(context.Background(), 1, "rank:daily")
	if err != nil || hasMore {
		t.Fatalf("rank hasMore=%v err=%v urls=%v", hasMore, err, host.urls)
	}
	if !strings.Contains(host.urls[len(host.urls)-1], "/rankings/movies?p=daily&t=censored") {
		t.Fatalf("rank url = %v", host.urls)
	}

	// 女優作品點入：sourceId 帶 video id 直接攞詳情，唔靠搜尋；
	// 回傳 sourceId 帶返 vid（fix10 持久化）。
	detail, _, err := provider.Detail(context.Background(), "DV-1494|v:ZN3EA")
	if err != nil || detail.SourceID != "DV-1494|v:ZN3EA" {
		t.Fatalf("detail = %+v err=%v urls=%v", detail, err, host.urls)
	}
	// 劇照跟網頁 tile-item 齊全（_l_0 都係真劇照，唔假設
	// 第一張係預告片）；預告片靠 preview 容器標記分開，
	// 封面縮圖唔入劇照。
	if len(detail.Images) != 3 ||
		detail.Images[0] != "https://c0.jdbstatic.com/samples/zn/ZN3EA_l_0.jpg" ||
		detail.Images[2] != "https://c0.jdbstatic.com/samples/zn/ZN3EA_l_2.jpg" {
		t.Fatalf("detail images = %v", detail.Images)
	}
	// fix23：預告片唔用 JavDB 頁面直鏈，行 JavTrailers/
	// MGS 探測；mock 探測唔到就空、前端唔出死掣。
	if detail.TrailerURL != "" {
		t.Fatalf("detail trailer = %q, want empty", detail.TrailerURL)
	}
	// 導演係內部編號 y.10432：唔顯示嗰行、唔出 tag chip；
	// 片商真名照顯示。其他欄位同類編號漏出同一把關。
	if strings.Contains(detail.Desc, "y.10432") ||
		!strings.Contains(detail.Desc, "SOD Create") {
		t.Fatalf("detail desc = %q", detail.Desc)
	}
	for _, tag := range detail.Tags {
		if strings.Contains(tag, "y.10432") {
			t.Fatalf("detail tags leak director id: %v", detail.Tags)
		}
	}
	if got := NativeNormalize(detail).TrailerURL; got != detail.TrailerURL {
		t.Fatalf("normalized trailer = %q", got)
	}
	for _, u := range host.urls {
		if strings.Contains(u, "/search?q=DV-1494") {
			t.Fatalf("detail should not search when video id known: %v", host.urls)
		}
	}

	// 封面 Referer 按 host；舊 /imgs/ URL 修復；大圖後備縮圖。
	downloader := &Downloader{}
	if got := nativeCoverReferer(downloader, "javbus", "https://www.javbus.com/pics/cover/22xy_b.jpg"); got != "https://www.javbus.com/" {
		t.Fatalf("javbus referer = %q", got)
	}
	if got := nativeCoverReferer(downloader, "javbus", "https://c0.jdbstatic.com/covers/zn/ZN3EA.jpg"); got != "https://javdb.com/" {
		t.Fatalf("javdb referer = %q", got)
	}
	// fix13：無碼 /imgs/ 帶 Referer 實測 200，原樣保留
	// （清走會令無碼劇照／封面成版 placeholder）；唔跨
	// 去 /pics/ 命名空間就唔會出錯圖。
	if got := repairJavBusCover("https://www.javbus.com/imgs/thumbs/22xy.jpg"); got != "https://www.javbus.com/imgs/thumbs/22xy.jpg" {
		t.Fatalf("repair thumbs = %q", got)
	}
	if got := repairJavBusCover("https://www.javbus.com/imgs/cover/22xy_b.jpg"); got != "https://www.javbus.com/imgs/cover/22xy_b.jpg" {
		t.Fatalf("repair cover = %q", got)
	}
	if got := repairJavBusCover("https://www.javbus.com/imgs/bigsample/22xy_b_1.jpg"); got != "https://www.javbus.com/imgs/bigsample/22xy_b_1.jpg" {
		t.Fatalf("repair bigsample = %q", got)
	}
	if got := repairJavBusCover("https://www.javbus.com/pics/thumb/cr2q.jpg"); got != "https://www.javbus.com/pics/cover/cr2q_b.jpg" {
		t.Fatalf("repair pics thumb = %q", got)
	}
	if got := javbusCoverFallback("https://www.javbus.com/pics/cover/22xy_b.jpg"); got != "https://www.javbus.com/pics/thumb/22xy.jpg" {
		t.Fatalf("fallback = %q", got)
	}
	if got := javbusCoverFallback("https://c0.jdbstatic.com/covers/zn/ZN3EA.jpg"); got != "" {
		t.Fatalf("fallback non-javbus = %q", got)
	}
}

// fix7：女優詳情頭像 style background + 全別名 + 作品數、
// loginwall 試鏡像、detail |v: 直達、封面無水印解析、
// nativeDetail 優先 SourceID。
type javbusFix7Host struct {
	moduleTestHost
	urls []string
}

func (host *javbusFix7Host) Fetch(_ context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.urls = append(host.urls, request.URL)
	switch {
	case strings.Contains(request.URL, "javdb.com/actors/Av2e"):
		// 主域名登入牆，鏡像先有內容。
		return HTTPResponse{Status: 200, Body: []byte(
			`<title>登入 | JavDB</title><a onclick="openAuthModal()">登入</a>`)}, nil
	case strings.Contains(request.URL, "javdb581.com/actors/Av2e"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<title> 三上悠亜 | JavDB </title>` +
				`<span class="avatar" style="background-image: url(https://c0.jdbstatic.com/avatars/av/Av2e.jpg)"></span>` +
				`<span class="actor-section-name">三上悠亜, 三上悠亞</span>` +
				`<span class="section-meta">鬼头桃菜</span>` +
				`<span class="section-meta">324 部影片</span>`)}, nil
	case strings.Contains(request.URL, "/v/XemM9e"):
		return HTTPResponse{Status: 200, Body: []byte(
			`<title> TKSK-005 t | JavDB </title>` +
				`<img class="video-cover" src="https://c0.jdbstatic.com/covers/xe/XemM9e.jpg">` +
				`<div class="panel-block"><strong>番號:</strong><span class="value">TKSK-005</span></div>`)}, nil
	}
	return HTTPResponse{Status: 404}, errors.New("HTTP 404")
}

func TestJavBusFix7(t *testing.T) {
	module, err := javBusModule()
	if err != nil {
		t.Fatal(err)
	}
	host := &javbusFix7Host{}
	provider := module.provider(host)

	actress, _, err := provider.Detail(context.Background(), "actress:db-Av2e")
	if err != nil {
		t.Fatalf("actress err=%v urls=%v", err, host.urls)
	}
	if actress.Title != "三上悠亜, 三上悠亞, 鬼头桃菜" {
		t.Fatalf("actress title = %q", actress.Title)
	}
	if cover, _ := actress.Cover.(string); cover != "https://c0.jdbstatic.com/avatars/av/Av2e.jpg" {
		t.Fatalf("actress cover = %q", cover)
	}
	if !strings.Contains(actress.Desc, "324") {
		t.Fatalf("actress desc = %q", actress.Desc)
	}
	// loginwall 試咗鏡像。
	joined := strings.Join(host.urls, " ")
	if !strings.Contains(joined, "javdb581.com/actors/Av2e") {
		t.Fatalf("mirror not tried: %v", host.urls)
	}

	// |v: 直達詳情唔搜尋（TKSK-005）；fix10 起詳情回傳
	// sourceId 帶返 vid 持久化，再入詳情照樣直達。
	host.urls = nil
	detail, _, err := provider.Detail(context.Background(), "TKSK-005|v:XemM9e")
	if err != nil || detail.SourceID != "TKSK-005|v:XemM9e" {
		t.Fatalf("detail = %+v err=%v urls=%v", detail, err, host.urls)
	}
	for _, u := range host.urls {
		if strings.Contains(u, "/search") {
			t.Fatalf("detail should not search: %v", host.urls)
		}
	}

	// categories 冇系列/片商索引。
	categories, err := provider.Categories(context.Background(), false)
	if err != nil {
		t.Fatal(err)
	}
	for _, category := range categories {
		if category.ID == "series-index" || category.ID == "makers-index" {
			t.Fatalf("index category still present: %+v", categories)
		}
	}

	// 相對路徑 /imgs/ 一樣原樣保留（唔跨命名空間）。
	if got := repairJavBusCover("/imgs/thumbs/22xy.jpg"); got != "/imgs/thumbs/22xy.jpg" {
		t.Fatalf("repair relative imgs = %q", got)
	}
}

// nativeDetail 優先用列表項 SourceID（帶 |v:）傳入 provider。
type sourceIDDetailProvider struct {
	descriptor SourceDescriptor
	got        *string
}

func (p sourceIDDetailProvider) Descriptor() SourceDescriptor { return p.descriptor }
func (p sourceIDDetailProvider) Categories(context.Context, bool) ([]Category, error) {
	return nil, nil
}
func (p sourceIDDetailProvider) CatalogPage(context.Context, int, string) ([]Drama, bool, error) {
	return nil, false, nil
}
func (p sourceIDDetailProvider) Detail(_ context.Context, sourceID string) (Drama, []Chapter, error) {
	*p.got = sourceID
	return Drama{
		ID:       ProviderDramaID(p.descriptor.ID, "TKSK-005"),
		SourceID: "TKSK-005",
		Title:    "TKSK-005",
	}, nil, nil
}
func (p sourceIDDetailProvider) ResolveMedia(context.Context, Task) (ProviderMedia, error) {
	return ProviderMedia{}, nil
}

func TestNativeDetailPrefersSourceID(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}}
	got := ""
	descriptor := SourceDescriptor{ID: "javbus-detail-srcid", Name: "x", MetadataOnly: true}
	Replace(descriptor, func(Host) Provider {
		return sourceIDDetailProvider{descriptor: descriptor, got: &got}
	})
	t.Cleanup(func() { Unregister(descriptor.ID) })
	_, err := engine.nativeDetail(context.Background(), LibraryDrama{
		ID:       ProviderDramaID(descriptor.ID, "TKSK-005"),
		Source:   descriptor.ID,
		SourceID: "TKSK-005|v:XemM9e",
	})
	if err != nil {
		t.Fatal(err)
	}
	if got != "TKSK-005|v:XemM9e" {
		t.Fatalf("provider sourceID = %q", got)
	}
}
