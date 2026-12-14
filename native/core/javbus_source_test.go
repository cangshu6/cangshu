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
