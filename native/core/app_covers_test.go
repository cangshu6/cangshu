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

func TestCoverHostRoutesPersist(t *testing.T) {
	dir := t.TempDir()
	cache := newNativeCoverCache(dir, nil)
	cache.setCoverHostFingerprint("cdn.example", true)
	reloaded := newNativeCoverCache(dir, nil)
	if !reloaded.coverHostNeedsFingerprint("cdn.example") {
		t.Fatal("fingerprint host must survive reload")
	}
	reloaded.setCoverHostFingerprint("cdn.example", false)
	again := newNativeCoverCache(dir, nil)
	if again.coverHostNeedsFingerprint("cdn.example") {
		t.Fatal("forgotten fingerprint host must stay forgotten")
	}
}

func TestCoverProbeSingleFlight(t *testing.T) {
	cache := &nativeCoverCache{}
	leader, _ := cache.beginCoverProbe("cdn.example")
	if !leader {
		t.Fatal("first cover must lead the probe")
	}
	follower, done := cache.beginCoverProbe("cdn.example")
	if follower {
		t.Fatal("concurrent cover must follow, not probe")
	}
	select {
	case <-done:
		t.Fatal("probe must not be done before finish")
	default:
	}
	cache.finishCoverProbe("cdn.example")
	select {
	case <-done:
	default:
		t.Fatal("finish must release followers")
	}
	leader, _ = cache.beginCoverProbe("cdn.example")
	if !leader {
		t.Fatal("host must be probeable again after finish")
	}
	cache.finishCoverProbe("cdn.example")
}

func TestCoverFastFailContext(t *testing.T) {
	request := httptest.NewRequest(http.MethodGet, "https://cdn.example/cover.bnc", nil)
	if coverFastFail(request) {
		t.Fatal("plain request must not fast-fail")
	}
	ctx := context.WithValue(request.Context(), nativeCoverFastFailKey{}, true)
	if !coverFastFail(request.WithContext(ctx)) {
		t.Fatal("marked cover attempt must fast-fail")
	}
}
