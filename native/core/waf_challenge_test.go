package core

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// SafeLine 真站挑戰頁標記形狀（2026-12-18 czzy.top 實測結構，
// cookie 值唔入 fixture）。
const safeLineChallengeBody = `<html><head><link rel="icon" href="/.safeline/static/favicon.png">` +
	`<title id="slg-title"></title><script src="https://waf-ce.chaitin.cn/release/js/fp.js"></script>` +
	`</head><body>{"name_en":"SafeLine","product":"长亭"}</body></html>`

func TestCatalogResponseBlockReasonWAF(t *testing.T) {
	cases := []struct {
		name    string
		status  int
		header  http.Header
		body    string
		blocked bool
	}{
		{"468 with marker", 468, http.Header{}, safeLineChallengeBody, true},
		{"468 bare", 468, http.Header{}, "", true},
		{"468 json body", 468, http.Header{}, `{"code":468}`, true},
		{"403 safeline body", 403, http.Header{}, safeLineChallengeBody, true},
		{"503 safeline body", 503, http.Header{}, safeLineChallengeBody, true},
		{"403 sl-session header", 403, http.Header{"Set-Cookie": {"sl-session=abc; Path=/; Max-Age=86400; HttpOnly"}}, "<html>blocked</html>", true},
		{"200 normal page with sl script", 200, http.Header{}, `<html><script src="https://waf-ce.chaitin.cn/release/js/fp.js"></script>real content</html>`, false},
		{"200 normal page", 200, http.Header{}, "<html>real content</html>", false},
		{"403 plain forbidden", 403, http.Header{}, "<html>forbidden</html>", false},
		{"404 safeline mention", 404, http.Header{}, safeLineChallengeBody, false},
		{"cf challenge regression", 403, http.Header{"Cf-Mitigated": {"challenge"}}, "<title>Just a moment...</title> cloudflare _cf_chl_opt", true},
		{"cf blocked regression", 403, http.Header{}, "cloudflare sorry, you have been blocked", true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			resp := &http.Response{StatusCode: tc.status, Header: tc.header}
			reason := catalogResponseBlockReason(resp, []byte(tc.body))
			if tc.blocked && reason == "" {
				t.Fatalf("expected block reason, got empty")
			}
			if !tc.blocked && reason != "" {
				t.Fatalf("expected no block reason, got %q", reason)
			}
			if tc.blocked && tc.status == 468 && !strings.Contains(reason, wafChallengeMarker) {
				t.Fatalf("468 reason missing marker: %q", reason)
			}
		})
	}
}

func TestLimiterObserveSafeLineBackoff(t *testing.T) {
	limiter := newRequestLimiter(4, 0)
	req, _ := http.NewRequest(http.MethodGet, "https://example.com/", nil)
	limiter.observe(req, &http.Response{StatusCode: 468, Header: http.Header{}})
	limiter.mu.Lock()
	backoff := limiter.backoffs["example.com"]
	limiter.mu.Unlock()
	if backoff == nil || backoff.status != 468 {
		t.Fatalf("468 should enter backoff, got %+v", backoff)
	}

	limiter2 := newRequestLimiter(4, 0)
	limiter2.observe(req, &http.Response{
		StatusCode: 403,
		Header:     http.Header{"Set-Cookie": {"sl-session=abc; Path=/"}},
	})
	limiter2.mu.Lock()
	backoff2 := limiter2.backoffs["example.com"]
	streak := limiter2.forbiddenStreaks["example.com"]
	limiter2.mu.Unlock()
	if backoff2 == nil {
		t.Fatal("403 + SafeLine header marker should enter backoff")
	}
	if streak != 0 {
		t.Fatalf("challenged 403 should not count forbidden streak, got %d", streak)
	}
}

func TestModuleSessionCookie(t *testing.T) {
	cases := []struct {
		cookie  string
		session bool
	}{
		{"", false},
		{"sl-challenge-jwt=abc", false},
		{"sl-challenge-jwt=abc; sl-session=def", false},
		{"cf_clearance=abc; __cf_bm=def", false},
		{"cdndefend_js_cookie=abc", false},
		{"sl-challenge-jwt=", false},
		{"session=abc", true},
		{"sl-challenge-jwt=abc; session=def", true},
		{"cf_clearance=abc; uid=123", true},
		{"xsl-challenge-jwt=abc", true},
	}
	for _, tc := range cases {
		header := map[string]string{}
		if tc.cookie != "" {
			header["Cookie"] = tc.cookie
		}
		if got := moduleSessionCookie(header); got != tc.session {
			t.Errorf("cookie %q: session=%v want %v", tc.cookie, got, tc.session)
		}
	}
}

// 淨 clearance header 行橋接、含 session cookie 直連（保 91porn）。
func TestDownloaderFetchCookieRouting(t *testing.T) {
	var bridgeHits, directHits int
	direct := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		directHits++
		_, _ = w.Write([]byte("direct"))
	}))
	defer direct.Close()
	setupBridgeTestServerForHost(t, "127.0.0.1", func(w http.ResponseWriter, r *http.Request) {
		bridgeHits++
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ok": true, "status": 200, "html": "bridge", "url": direct.URL + "/",
		})
	})
	downloader := &Downloader{client: http.DefaultClient}

	resp, err := downloader.Fetch(context.Background(), HTTPRequest{
		Label:  "test",
		Method: http.MethodGet,
		URL:    direct.URL + "/",
		Header: map[string]string{"Cookie": "sl-challenge-jwt=abc; sl-session=def"},
	})
	if err != nil {
		t.Fatal(err)
	}
	if string(resp.Body) != "bridge" || bridgeHits != 1 || directHits != 0 {
		t.Fatalf("clearance-only should go bridge: body=%s bridge=%d direct=%d", resp.Body, bridgeHits, directHits)
	}

	resp, err = downloader.Fetch(context.Background(), HTTPRequest{
		Label:  "test",
		Method: http.MethodGet,
		URL:    direct.URL + "/",
		Header: map[string]string{"Cookie": "sl-challenge-jwt=abc; session=xyz"},
	})
	if err != nil {
		t.Fatal(err)
	}
	if string(resp.Body) != "direct" || bridgeHits != 1 || directHits != 1 {
		t.Fatalf("session cookie should go direct: body=%s bridge=%d direct=%d", resp.Body, bridgeHits, directHits)
	}
}

// SafeLine 挑戰經橋接回嚟：註銷 hosts + fetchHosts，通知 Dart。
func TestBridgeChallengeSafeLineDeregistersAndNotifies(t *testing.T) {
	notified := make(chan map[string]any, 1)
	setupBridgeTestServer(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/deregister" {
			data, _ := io.ReadAll(r.Body)
			var payload map[string]any
			_ = json.Unmarshal(data, &payload)
			notified <- payload
			_ = json.NewEncoder(w).Encode(map[string]any{"ok": true})
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(webViewBridgeResponsePayload{
			OK:     true,
			Status: 403,
			Body:   base64.StdEncoding.EncodeToString([]byte(safeLineChallengeBody)),
			URL:    "https://example.com/",
		})
	})
	_, _, _, _, handled, err := webViewBridgeRequest(
		context.Background(), http.MethodPost, "https://example.com/ajax", nil, []byte("x=1"), false,
	)
	if !handled || err == nil || !strings.Contains(err.Error(), wafChallengeMarker) {
		t.Fatalf("handled=%v err=%v", handled, err)
	}
	if _, _, ok := isWebViewBridgeHost("https://example.com/"); ok {
		t.Fatal("host should be deregistered after SafeLine challenge")
	}
	if _, _, ok := isWebViewBridgeFetchHost("https://example.com/"); ok {
		t.Fatal("fetch host should be deregistered after SafeLine challenge")
	}
	select {
	case payload := <-notified:
		sources, _ := payload["sources"].([]any)
		if len(sources) != 1 || sources[0] != "testsource" {
			t.Fatalf("notify payload=%v", payload)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("Dart deregister notification not received")
	}
}

// 468 裸碼經橋接 POST 回嚟都當挑戰註銷；200 正常頁帶 sl script 唔誤判。
func TestBridgeChallengeStatusJudgement(t *testing.T) {
	setupBridgeTestServer(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(webViewBridgeResponsePayload{
			OK: true, Status: 200,
			Body: base64.StdEncoding.EncodeToString([]byte(`<html><script src="https://waf-ce.chaitin.cn/fp.js"></script>ok</html>`)),
			URL:  "https://example.com/",
		})
	})
	status, _, _, _, handled, err := webViewBridgeRequest(
		context.Background(), http.MethodPost, "https://example.com/ajax", nil, []byte("x=1"), false,
	)
	if !handled || err != nil || status != 200 {
		t.Fatalf("200 with sl script: handled=%v status=%d err=%v", handled, status, err)
	}
	if _, _, ok := isWebViewBridgeHost("https://example.com/"); !ok {
		t.Fatal("host should stay registered after normal 200 page")
	}
	if !bridgeChallenge("example.com", "", 468, "https://example.com/") {
		t.Fatal("468 bare should be challenge")
	}
	if _, _, ok := isWebViewBridgeFetchHost("https://example.com/"); ok {
		t.Fatal("fetch host should be deregistered after 468")
	}
}
