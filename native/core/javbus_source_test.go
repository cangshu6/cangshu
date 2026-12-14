package core

import (
	"context"
	"encoding/json"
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
		descriptor.BaseURL != "https://www.javbus.com" || descriptor.CoverAlign != "right" ||
		!descriptor.AllowEmptyCatalog || !descriptor.NoDownload {
		t.Fatalf("descriptor = %+v", descriptor)
	}
	hosts := strings.Join(descriptor.Hosts, ",")
	if hosts != "javbus.com,www.javbus.com" {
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
		{ID: "actresses", Name: "女優"},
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
