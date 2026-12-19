package core

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func catalogLimitItems(prefix string, count int) []LibraryDrama {
	items := make([]LibraryDrama, count)
	for i := range items {
		items[i] = LibraryDrama{
			ID:          prefix + "-" + strings.Repeat("i", i+1),
			Title:       prefix,
			Description: strings.Repeat("x", 1<<20),
		}
	}
	return items
}

func TestCatalogCachePrunesOldestToFitLimit(t *testing.T) {
	cache := t.TempDir()
	now := time.Now()
	engine := &nativeEngine{
		directory:      t.TempDir(),
		cacheDirectory: cache,
		catalogs: map[string][]LibraryDrama{
			"old": catalogLimitItems("old", 20),
			"mid": catalogLimitItems("mid", 20),
			"new": {{ID: "new-1", Title: "new"}},
		},
		catalogStates: map[string]nativeCatalogState{
			"old": {UpdatedAt: now.Add(-2 * time.Hour), Page: 3, HasMore: true},
			"mid": {UpdatedAt: now.Add(-time.Hour), Page: 3, HasMore: true},
			"new": {UpdatedAt: now, Page: 1, HasMore: true},
		},
	}
	if err := engine.writeCatalogDiskLocked(); err != nil {
		t.Fatalf("writeCatalogDiskLocked() = %v, want prune instead of limit error", err)
	}
	info, err := os.Stat(filepath.Join(cache, "catalogs.json"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() > nativeCatalogMaxBytes {
		t.Fatalf("catalogs.json = %d bytes, want <= %d", info.Size(), nativeCatalogMaxBytes)
	}
	if len(engine.catalogs["new"]) != 1 {
		t.Fatalf("newest catalog pruned: %v", engine.catalogs["new"])
	}
	if len(engine.catalogs["old"]) != 0 {
		t.Fatalf("oldest catalog kept %d items, want pruned first", len(engine.catalogs["old"]))
	}
	if _, ok := engine.catalogStates["old"]; ok {
		t.Fatal("pruned catalog state kept")
	}
}

func TestCatalogCacheTrimsSingleOversizedCatalog(t *testing.T) {
	cache := t.TempDir()
	engine := &nativeEngine{
		directory:      t.TempDir(),
		cacheDirectory: cache,
		catalogs: map[string][]LibraryDrama{
			"only": catalogLimitItems("only", 40),
		},
		catalogStates: map[string]nativeCatalogState{
			"only": {UpdatedAt: time.Now(), Page: 9, HasMore: true},
		},
	}
	if err := engine.writeCatalogDiskLocked(); err != nil {
		t.Fatalf("writeCatalogDiskLocked() = %v, want tail trim instead of limit error", err)
	}
	info, err := os.Stat(filepath.Join(cache, "catalogs.json"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() > nativeCatalogMaxBytes {
		t.Fatalf("catalogs.json = %d bytes, want <= %d", info.Size(), nativeCatalogMaxBytes)
	}
	items := engine.catalogs["only"]
	if len(items) == 0 || len(items) >= 40 {
		t.Fatalf("kept %d items, want a trimmed non-empty head", len(items))
	}
	if items[0].ID != "only-i" {
		t.Fatalf("head changed to %q, want first item kept", items[0].ID)
	}
}

func TestCatalogSaveFailureDoesNotBlockLoading(t *testing.T) {
	// cacheDirectory 指向一個檔案，寫盤必失敗，模擬磁碟滿／權限問題。
	blocker := filepath.Join(t.TempDir(), "not-a-dir")
	if err := os.WriteFile(blocker, []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{
		directory:      t.TempDir(),
		cacheDirectory: blocker,
		catalogs:       map[string][]LibraryDrama{},
		catalogStates:  map[string]nativeCatalogState{},
		downloader:     &Downloader{},
	}
	result := nativeCatalogResult{
		Items:   []LibraryDrama{{ID: "a-1", Title: "A"}},
		Page:    1,
		HasMore: true,
	}
	if err := engine.saveCatalogCache("a", &result); err == nil {
		t.Fatal("saveCatalogCache() = nil, want save error recorded")
	}
	if result.Warning != "" || !result.HasMore {
		t.Fatalf("save failure poisoned result: warning=%q hasMore=%v", result.Warning, result.HasMore)
	}
	cached := engine.nativeCached("a")
	if len(cached.Items) != 1 || cached.Warning != "" || cached.Fresh {
		t.Fatalf("cached = %+v, want items kept, no warning, not fresh", cached)
	}
}

func TestCatalogCacheOversizedLegacyFileSelfHeals(t *testing.T) {
	cache := t.TempDir()
	now := time.Now()
	disk := nativeCatalogDisk{
		Version: 3,
		Catalogs: map[string][]LibraryDrama{
			"old": catalogLimitItems("old", 40),
			"new": {{ID: "new-1", Title: "new"}},
		},
		States: map[string]nativeCatalogState{
			"old": {UpdatedAt: now.Add(-time.Hour), Page: 9, HasMore: true},
			"new": {UpdatedAt: now, Page: 1, HasMore: true},
		},
	}
	body, err := json.Marshal(disk)
	if err != nil || len(body) <= nativeCatalogMaxBytes {
		t.Fatalf("fixture = %d bytes, %v; want oversized", len(body), err)
	}
	if err := os.WriteFile(filepath.Join(cache, "catalogs.json"), body, 0600); err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{
		directory:      t.TempDir(),
		cacheDirectory: cache,
		catalogs:       map[string][]LibraryDrama{},
		catalogStates:  map[string]nativeCatalogState{},
		downloader:     &Downloader{providers: map[string]Provider{}},
	}
	engine.loadCatalogCache()
	if len(engine.catalogs["new"]) != 1 {
		t.Fatal("oversized legacy cache discarded instead of loaded")
	}
	if err := engine.writeCatalogDiskLocked(); err != nil {
		t.Fatalf("writeCatalogDiskLocked() = %v, want self-heal prune", err)
	}
	info, err := os.Stat(filepath.Join(cache, "catalogs.json"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() > nativeCatalogMaxBytes {
		t.Fatalf("catalogs.json = %d bytes, want <= %d", info.Size(), nativeCatalogMaxBytes)
	}
}
