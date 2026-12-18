package core

import (
	"context"
	"strings"
	"testing"
)

func TestCompareNativeAppVersions(t *testing.T) {
	cases := []struct {
		a, b string
		want int
		ok   bool
	}{
		{"v2.0.3", "2.0.2+223", 1, true},
		{"2.0.3+224", "v2.0.3", 1, true},
		{"2.0.3+225", "2.0.3+224", 1, true},
		{"2.0.3+224", "2.0.3+224", 0, true},
		{"v2.0.2", "2.0.3+224", -1, true},
		{"2.1.0", "2.0.9+999", 1, true},
		{"bad", "2.0.3", 0, false},
		{"2.0", "2.0.3", 0, false},
		{"2.0.3+", "2.0.3", 0, false},
		{"", "2.0.3", 0, false},
	}
	for _, tc := range cases {
		got, ok := compareNativeAppVersions(tc.a, tc.b)
		if ok != tc.ok || (ok && got != tc.want) {
			t.Fatalf("compare(%q,%q) = %d,%v want %d,%v",
				tc.a, tc.b, got, ok, tc.want, tc.ok)
		}
	}
}

// 退役入口：唔上網、錯誤唔帶地址。
func TestCheckUpdateRetired(t *testing.T) {
	engine := &nativeEngine{}
	_, err := engine.checkUpdate(context.Background(), "2.0.3+224")
	if err == nil {
		t.Fatal("expected error")
	}
	for _, leak := range []string{"github", "http", "releases"} {
		if strings.Contains(err.Error(), leak) {
			t.Fatalf("update error leaks %q: %q", leak, err)
		}
	}
}
