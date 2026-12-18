package core

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"testing"
)

func setupBridgeTestServer(t *testing.T, handler http.HandlerFunc) {
	setupBridgeTestServerForHost(t, "example.com", handler)
}

func setupBridgeTestServerForHost(t *testing.T, host string, handler http.HandlerFunc) {
	t.Helper()
	server := httptest.NewServer(handler)
	t.Cleanup(server.Close)
	parsed, err := url.Parse(server.URL)
	if err != nil {
		t.Fatal(err)
	}
	port, err := strconv.Atoi(parsed.Port())
	if err != nil {
		t.Fatal(err)
	}
	webViewBridgeMu.Lock()
	oldPort := webViewBridgePort
	oldHosts := webViewBridgeHosts
	oldFetchHosts := webViewBridgeFetchHosts
	oldCookies := webViewBridgeCookies
	oldAgents := webViewBridgeAgents
	oldSuffixes := webViewBridgeSuffixes
	oldFetchSuffixes := webViewBridgeFetchSuffixes
	oldSources := webViewBridgeSources
	webViewBridgePort = port
	webViewBridgeHosts = map[string]bool{host: true}
	webViewBridgeFetchHosts = map[string]bool{host: true}
	webViewBridgeCookies = map[string]string{}
	webViewBridgeAgents = map[string]string{}
	webViewBridgeSuffixes = map[string]bool{}
	webViewBridgeFetchSuffixes = map[string]bool{}
	webViewBridgeSources = map[string]string{host: "testsource"}
	webViewBridgeMu.Unlock()
	t.Cleanup(func() {
		webViewBridgeMu.Lock()
		webViewBridgePort = oldPort
		webViewBridgeHosts = oldHosts
		webViewBridgeFetchHosts = oldFetchHosts
		webViewBridgeCookies = oldCookies
		webViewBridgeAgents = oldAgents
		webViewBridgeSuffixes = oldSuffixes
		webViewBridgeFetchSuffixes = oldFetchSuffixes
		webViewBridgeSources = oldSources
		webViewBridgeMu.Unlock()
	})
}

func TestWebViewBridgeRequestPost(t *testing.T) {
	var got webViewBridgeRequestPayload
	setupBridgeTestServer(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/fetch" {
			t.Errorf("unexpected loopback request %s %s", r.Method, r.URL.Path)
		}
		data, _ := io.ReadAll(r.Body)
		if err := json.Unmarshal(data, &got); err != nil {
			t.Errorf("decode payload: %v", err)
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(webViewBridgeResponsePayload{
			OK:      true,
			Status:  201,
			Headers: map[string]string{"Content-Type": "application/json"},
			Body:    base64.StdEncoding.EncodeToString([]byte(`{"status":1}`)),
			URL:     "https://example.com/ajax/favorite_album",
		})
	})

	status, header, body, finalURL, handled, err := webViewBridgeRequest(
		context.Background(), http.MethodPost, "https://example.com/ajax/favorite_album",
		map[string]string{"Content-Type": "application/x-www-form-urlencoded"},
		[]byte("album_id=123&fid=0"), false,
	)
	if err != nil || !handled {
		t.Fatalf("handled=%v err=%v", handled, err)
	}
	if status != 201 || string(body) != `{"status":1}` || finalURL != "https://example.com/ajax/favorite_album" {
		t.Fatalf("status=%d body=%s url=%s", status, body, finalURL)
	}
	if header.Get("Content-Type") != "application/json" {
		t.Fatalf("header=%v", header)
	}
	if got.Method != http.MethodPost || got.URL != "https://example.com/ajax/favorite_album" || got.FollowRedirects {
		t.Fatalf("payload=%+v", got)
	}
	decoded, _ := base64.StdEncoding.DecodeString(got.Body)
	if string(decoded) != "album_id=123&fid=0" {
		t.Fatalf("request body=%s", decoded)
	}
}

func TestDownloaderFetchPostThroughBridge(t *testing.T) {
	setupBridgeTestServer(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(webViewBridgeResponsePayload{
			OK:     true,
			Status: 200,
			Body:   base64.StdEncoding.EncodeToString([]byte(`{"status":1}`)),
			URL:    "https://example.com/ajax/favorite_album",
		})
	})
	downloader := &Downloader{}
	response, err := downloader.Fetch(context.Background(), HTTPRequest{
		Label:  "test",
		Method: http.MethodPost,
		URL:    "https://example.com/ajax/favorite_album",
		Body:   []byte("album_id=123"),
	})
	if err != nil {
		t.Fatal(err)
	}
	if response.Status != 200 || string(response.Body) != `{"status":1}` {
		t.Fatalf("response=%+v", response)
	}
}

func TestWebViewBridgeRequestChallengeDeregisters(t *testing.T) {
	setupBridgeTestServer(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(webViewBridgeResponsePayload{
			OK:     true,
			Status: 403,
			Body:   base64.StdEncoding.EncodeToString([]byte("<title>Just a moment...</title> cloudflare _cf_chl_opt")),
			URL:    "https://example.com/ajax/favorite_album",
		})
	})
	_, _, _, _, handled, err := webViewBridgeRequest(
		context.Background(), http.MethodPost, "https://example.com/ajax/favorite_album", nil, []byte("x=1"), false,
	)
	if !handled || err == nil || !strings.Contains(err.Error(), "完成人机验证") {
		t.Fatalf("handled=%v err=%v", handled, err)
	}
	if _, _, ok := isWebViewBridgeHost("https://example.com/"); ok {
		t.Fatal("host should be deregistered after challenge")
	}
}

func TestWebViewBridgeRequestUnregisteredHost(t *testing.T) {
	setupBridgeTestServer(t, func(w http.ResponseWriter, r *http.Request) {
		t.Error("loopback should not be called for unregistered host")
	})
	_, _, _, _, handled, err := webViewBridgeRequest(
		context.Background(), http.MethodPost, "https://other.example.net/ajax", nil, []byte("x=1"), false,
	)
	if handled || err != nil {
		t.Fatalf("handled=%v err=%v", handled, err)
	}
}
