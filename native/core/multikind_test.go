package core

import "testing"

func TestNormalizeContentKind(t *testing.T) {
	for raw, want := range map[string]string{
		"video": "video", " comic ": "comic", "IMAGE": "image",
		"novel": "novel", "bogus": "", "": "",
	} {
		if got := NormalizeContentKind(raw); got != want {
			t.Fatalf("NormalizeContentKind(%q)=%q want %q", raw, got, want)
		}
	}
	cats := normalizeCategories([]Category{{ID: "c", Kind: "Comic"}, {ID: "x", Kind: "nope"}})
	if cats[0].Kind != "comic" || cats[1].Kind != "" {
		t.Fatalf("categories kind not normalized: %+v", cats)
	}
}

func TestNativeNormalizeItemKind(t *testing.T) {
	comic := NativeNormalize(Drama{ID: "s:1", Source: "s", Kind: "image"})
	if comic.Kind != "image" || !comic.Comic || comic.Novel {
		t.Fatalf("image kind: %+v", comic)
	}
	novel := NativeNormalize(Drama{ID: "s:2", Source: "s", Kind: "novel"})
	if novel.Kind != "novel" || !novel.Novel || novel.Comic {
		t.Fatalf("novel kind: %+v", novel)
	}
	legacy := NativeNormalize(Drama{ID: "s:3", Source: "s"})
	if legacy.Kind != "" || legacy.Comic || legacy.Novel {
		t.Fatalf("legacy: %+v", legacy)
	}
}
