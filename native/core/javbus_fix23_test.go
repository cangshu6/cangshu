package core

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

// fix23：來源切換（avbase／JavDB）後目錄快取跨模式污染。
// fix22 真機實證：開過 JavDB 頁再切返 avbase，畫面仍出
// JavDB 內容。根因係 Go 目錄快取 key 只分站源＋分類、
// 唔分模式，nativeCatalog 第一頁 fresh 命中直接回舊模式
// 列表；fix22 測試只驗 provider/JS 層，冇行 engine 快取
// 路徑所以捉唔到。呢度全部經 engine nativeCatalog／
// sourceAccount／nativeCategories 真路徑驗，唔淨驗 JS。

func javbusFix23Engine(t *testing.T, mode string) (*nativeEngine, *javbusFix22Host) {
	t.Helper()
	host := &javbusFix22Host{}
	host.state = map[string][]byte{
		"module-javbus-sourceMode": []byte(mode),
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
		downloader:      &Downloader{cfg: Config{dataDir: data}},
		directory:       data,
		cacheDirectory:  t.TempDir(),
		catalogs:        map[string][]LibraryDrama{},
		catalogStates:   map[string]nativeCatalogState{},
		categoryOptions: map[string][]Category{},
		categoryVersions: map[string]string{},
	}
	// 真 app 入 tab 先經 sourceAccount 查狀態，provider
	// 已建立（validCategory 靠 active provider）；測試照做。
	if _, ok := engine.downloader.provider(javBusSourceID); !ok {
		t.Fatal("javbus provider missing")
	}
	return engine, host
}

func javbusFix23Catalog(t *testing.T, engine *nativeEngine, category string) nativeCatalogResult {
	t.Helper()
	result, err := engine.nativeCatalog(context.Background(), nativeInput{
		Source: javBusSourceID, Category: category, Page: 1,
	})
	if err != nil {
		t.Fatal(err)
	}
	return result
}

func javbusFix23Switch(t *testing.T, engine *nativeEngine, mode string) {
	t.Helper()
	payload, _ := json.Marshal(map[string]string{"mode": mode})
	if _, err := engine.sourceAccount(context.Background(),
		javBusSourceID, "setSourceMode", payload); err != nil {
		t.Fatal(err)
	}
}

func javbusFix23Remarks(result nativeCatalogResult) string {
	remarks := make([]string, 0, len(result.Items))
	for _, item := range result.Items {
		remarks = append(remarks, item.Remark)
	}
	return strings.Join(remarks, ",")
}

// JavDB 模式載入 censored 入快取 → 切 avbase → 再載入
// censored 第一頁，唔可以回 JavDB 快取條目。
func TestJavBusFix23SwitchJavdbToAvbaseNoStaleCatalog(t *testing.T) {
	engine, _ := javbusFix23Engine(t, "javdb")
	first := javbusFix23Catalog(t, engine, "censored")
	if len(first.Items) != 24 || !strings.Contains(
		javbusFix23Remarks(first), "CEN-001") {
		t.Fatalf("javdb page = %d items %q",
			len(first.Items), javbusFix23Remarks(first))
	}
	javbusFix23Switch(t, engine, "avbase")
	second := javbusFix23Catalog(t, engine, "censored")
	remarks := javbusFix23Remarks(second)
	if strings.Contains(remarks, "CEN-") ||
		!strings.Contains(remarks, "MIDV-001") ||
		!strings.Contains(remarks, "LUXU-1514") {
		t.Fatalf("avbase page after switch = %d items %q, "+
			"want avbase items only", len(second.Items), remarks)
	}
}

// 反方向：avbase 載入入快取 → 切 JavDB → 唔可以回
// avbase 快取條目。
func TestJavBusFix23SwitchAvbaseToJavdbNoStaleCatalog(t *testing.T) {
	engine, _ := javbusFix23Engine(t, "avbase")
	first := javbusFix23Catalog(t, engine, "censored")
	if !strings.Contains(javbusFix23Remarks(first), "MIDV-001") {
		t.Fatalf("avbase page = %q", javbusFix23Remarks(first))
	}
	javbusFix23Switch(t, engine, "javdb")
	second := javbusFix23Catalog(t, engine, "censored")
	remarks := javbusFix23Remarks(second)
	if len(second.Items) != 24 ||
		strings.Contains(remarks, "MIDV-001") ||
		strings.Contains(remarks, "LUXU-1514") ||
		!strings.Contains(remarks, "CEN-001") {
		t.Fatalf("javdb page after switch = %d items %q, "+
			"want javdb items only", len(second.Items), remarks)
	}
}

// categories() 內容跟模式走（avbase 只有番號／女優），
// nativeCategories 快取唔可以跨模式回舊分類。
func TestJavBusFix23SwitchCategoriesFollowMode(t *testing.T) {
	engine, _ := javbusFix23Engine(t, "javdb")
	categories, err := engine.nativeCategories(
		context.Background(), javBusSourceID, false)
	if err != nil {
		t.Fatal(err)
	}
	if len(categories) < 3 {
		t.Fatalf("javdb categories = %+v", categories)
	}
	javbusFix23Switch(t, engine, "avbase")
	categories, err = engine.nativeCategories(
		context.Background(), javBusSourceID, false)
	if err != nil {
		t.Fatal(err)
	}
	if len(categories) != 2 || categories[0].ID != "censored" ||
		categories[1].ID != "actresses" {
		t.Fatalf("avbase categories after switch = %+v", categories)
	}
	javbusFix23Switch(t, engine, "javdb")
	categories, err = engine.nativeCategories(
		context.Background(), javBusSourceID, false)
	if err != nil {
		t.Fatal(err)
	}
	if len(categories) < 3 {
		t.Fatalf("javdb categories after switch back = %+v", categories)
	}
}

// 切換只清日本AV自己嘅快取，其他站源目錄唔受影響
// （首次入 tab 寫預設 avbase 都行 setSourceMode）。
func TestJavBusFix23SwitchKeepsOtherSourceCache(t *testing.T) {
	engine, _ := javbusFix23Engine(t, "javdb")
	engine.catalogs["othersource|censored"] = []LibraryDrama{
		{ID: "othersource:ABC-001", Source: "othersource"},
	}
	engine.catalogStates["othersource|censored"] = nativeCatalogState{
		Page: 1, HasMore: true, UpdatedAt: time.Now(),
	}
	// 其他日本AV分類快取（女優／排行榜／tag／女優作品／
	// 篩選後綴）同屬 javbus| 前綴，切換要一併清走。
	for _, key := range []string{
		"javbus|actresses", "javbus|rank:daily",
		"javbus|genre:1", "javbus|star:abc",
		"javbus|censored|f:sort=date", "javbus",
	} {
		engine.catalogs[key] = []LibraryDrama{{ID: "javbus:X-001"}}
		engine.catalogStates[key] = nativeCatalogState{
			Page: 1, HasMore: true, UpdatedAt: time.Now(),
		}
	}
	_ = javbusFix23Catalog(t, engine, "censored")
	javbusFix23Switch(t, engine, "avbase")
	for key := range engine.catalogs {
		if key == "javbus" || strings.HasPrefix(key, "javbus|") {
			t.Fatalf("javbus catalog cache %q not cleared", key)
		}
	}
	if len(engine.catalogs["othersource|censored"]) != 1 {
		t.Fatalf("other source cache cleared: %+v", engine.catalogs)
	}
	if _, ok := engine.catalogs["javbus|censored"]; ok {
		t.Fatalf("javbus catalog cache not cleared: %+v",
			engine.catalogs["javbus|censored"])
	}
}
