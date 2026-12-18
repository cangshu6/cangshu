package core

import (
	"context"
	"strings"
	"testing"
	"testing/fstest"
)

// 線上倉庫只經同步伺服器派：核心 moduleStore 淨俾內置清單＋
// 通用 warning，唔試公開鏡像，warning 唔帶 URL／帳號。
func TestModuleStoreBundledOnlyGenericWarning(t *testing.T) {
	previous := bundledModules
	bundledModules = fstest.MapFS{}
	t.Cleanup(func() { bundledModules = previous })

	engine := &nativeEngine{}
	store, err := engine.moduleStore(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	warning, _ := store["warning"].(string)
	if warning != moduleStoreIndexWarning {
		t.Fatalf("warning = %q", warning)
	}
	for _, leak := range []string{"http", "github", "jsdelivr", "gh-proxy", "ghfast", "/"} {
		if strings.Contains(warning, leak) {
			t.Fatalf("warning leaks %q: %q", leak, warning)
		}
	}
}

// 非內置 indexed 下載喺核心冇公開路徑：回通用文案，唔串鏡像錯誤。
func TestIndexedModulePackageNonBundledGenericError(t *testing.T) {
	engine := &nativeEngine{}
	_, err := engine.indexedModulePackage(context.Background(), "some-module", false)
	if err == nil || err.Error() != moduleStoreIndexWarning {
		t.Fatalf("err = %v", err)
	}
}

func TestParseModuleIndexFormatError(t *testing.T) {
	if _, err := parseModuleIndex([]byte(`{"format": 2, "modules": []}`)); err == nil || !strings.Contains(err.Error(), "更新应用") {
		t.Fatalf("format error = %v", err)
	}
	if _, err := parseModuleIndex([]byte(`not json`)); err == nil {
		t.Fatal("bad json accepted")
	}
}
