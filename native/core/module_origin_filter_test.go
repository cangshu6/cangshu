package core

import (
	"os"
	"path/filepath"
	"testing"
)

func TestModuleFiltersAllowedByOrigin(t *testing.T) {
	dir := t.TempDir()
	d := &Downloader{cfg: Config{dataDir: dir}}
	write := func(id, origin string) {
		t.Helper()
		folder := filepath.Join(d.moduleRoot(), id)
		if err := os.MkdirAll(folder, 0o700); err != nil {
			t.Fatal(err)
		}
		if origin != "" {
			if err := os.WriteFile(filepath.Join(folder, moduleOriginFile), []byte(origin), 0o600); err != nil {
				t.Fatal(err)
			}
		}
	}
	write("store-mod", moduleOriginStore)
	write("local-mod", moduleOriginLocal)
	write("no-origin-mod", "")
	write("bad-origin-mod", "whatever")
	if !d.moduleFiltersAllowed("store-mod") {
		t.Error("store origin must allow filters")
	}
	for _, id := range []string{"local-mod", "no-origin-mod", "bad-origin-mod", "missing-mod"} {
		if d.moduleFiltersAllowed(id) {
			t.Errorf("%s must not allow filters", id)
		}
	}
}
