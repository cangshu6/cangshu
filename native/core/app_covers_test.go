package core

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestCoverFingerprintContextMatchesBrowserTransport(t *testing.T) {
	transport := &huangguoBrowserTransport{
		baseURL: func(string) string { return "" },
	}
	request := httptest.NewRequest(http.MethodGet, "https://ma2d65374.jsdets.cn/cover.bnc", nil)
	if transport.matches(request) {
		t.Fatal("undeclared cover CDN host must not use fingerprint by default")
	}
	ctx := context.WithValue(request.Context(), nativeCoverFingerprintKey{}, true)
	if !transport.matches(request.WithContext(ctx)) {
		t.Fatal("cover fingerprint retry must use browser transport")
	}
	post := httptest.NewRequest(http.MethodPost, "https://ma2d65374.jsdets.cn/cover.bnc", nil)
	if transport.matches(post.WithContext(ctx)) {
		t.Fatal("fingerprint cover route must stay GET/HEAD only")
	}
}

func TestCoverFingerprintHostMemo(t *testing.T) {
	cache := &nativeCoverCache{}
	if cache.coverHostNeedsFingerprint("cdn.example") {
		t.Fatal("unknown host must not need fingerprint")
	}
	cache.setCoverHostFingerprint("cdn.example", true)
	if !cache.coverHostNeedsFingerprint("cdn.example") {
		t.Fatal("remembered host must need fingerprint")
	}
	cache.setCoverHostFingerprint("cdn.example", false)
	if cache.coverHostNeedsFingerprint("cdn.example") {
		t.Fatal("forgotten host must not need fingerprint")
	}
}
