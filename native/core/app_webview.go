package core

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

var (
	webViewBridgeMu            sync.RWMutex
	webViewBridgePort          int
	webViewBridgeHosts         = map[string]bool{}
	webViewBridgeSuffixes      = map[string]bool{}
	webViewBridgeFetchHosts    = map[string]bool{}
	webViewBridgeFetchSuffixes = map[string]bool{}
	webViewBridgeCookies       = map[string]string{}
	webViewBridgeAgents        = map[string]string{}
	// host／suffix → 登記佢嘅 source：橋接撞挑戰註銷時要通知 Dart
	// 清走該 source 嘅登記記錄，唔通知嘅話 Dart 以為仲登記緊，
	// ensureVerified 唔會恢復，攞頁一直跌直連撞牆。
	webViewBridgeSources = map[string]string{}
	webViewLocalClient   = &http.Client{Timeout: 60 * time.Second}
)

func appendBridgeTarget(hosts *[]string, suffixes *[]string, raw string) {
	s := strings.ToLower(strings.TrimSpace(raw))
	if s == "" {
		return
	}
	if strings.HasPrefix(s, "*.") || strings.HasPrefix(s, ".") {
		suffix := "." + strings.TrimLeft(s, "*.")
		if len(suffix) > 1 && !strings.ContainsAny(suffix, "/:") {
			*suffixes = append(*suffixes, suffix)
		}
		return
	}
	if h := normalizeBridgeHost(s); h != "" && h != "movie.douban.com" {
		*hosts = append(*hosts, h)
	}
}

func (engine *nativeEngine) setWebViewBridge(port int, rawHost, source, cookie, userAgent string) map[string]any {
	hosts := make([]string, 0, 8)
	suffixes := make([]string, 0, 4)
	// Fetch routing (Downloader.Fetch → WebView bridge) is restricted to
	// the primary verified hosts only: the host the user actually
	// verified plus the descriptor's BaseURL/Aliases. Descriptor Hosts /
	// HostSuffixes (CDN and embed hosts from the module manifest) stay
	// in the cookie/UA registries but must NOT route fetches through
	// the bridge — rendered embed pages can self-destruct (top-level
	// checks wiping the body), breaking token extraction.
	fetchHosts := make([]string, 0, 4)
	fetchSuffixes := make([]string, 0, 2)
	appendBridgeTarget(&hosts, &suffixes, rawHost)
	appendBridgeTarget(&fetchHosts, &fetchSuffixes, rawHost)
	if source != "" {
		if desc, ok := registeredDescriptor(canonicalProviderSource(source)); ok {
			appendBridgeTarget(&hosts, &suffixes, desc.BaseURL)
			appendBridgeTarget(&fetchHosts, &fetchSuffixes, desc.BaseURL)
			for _, alias := range desc.Aliases {
				appendBridgeTarget(&hosts, &suffixes, alias)
				appendBridgeTarget(&fetchHosts, &fetchSuffixes, alias)
			}
			for _, host := range desc.Hosts {
				appendBridgeTarget(&hosts, &suffixes, host)
			}
			for _, suffix := range desc.HostSuffixes {
				appendBridgeTarget(&hosts, &suffixes, suffix)
			}
		}
		if engine.downloader != nil {
			if base := engine.downloader.providerBaseURL(source); base != "" {
				appendBridgeTarget(&hosts, &suffixes, base)
			}
		}
	}

	cookie = strings.TrimSpace(cookie)
	userAgent = strings.TrimSpace(userAgent)

	webViewBridgeMu.Lock()
	if port > 0 {
		webViewBridgePort = port
	}
	for _, h := range hosts {
		webViewBridgeHosts[h] = true
		if source != "" {
			webViewBridgeSources[h] = source
		}
		if cookie != "" {
			webViewBridgeCookies[h] = cookie
		}
		if userAgent != "" {
			webViewBridgeAgents[h] = userAgent
		}
	}
	for _, suffix := range suffixes {
		webViewBridgeSuffixes[suffix] = true
		if source != "" {
			webViewBridgeSources[suffix] = source
		}
		if cookie != "" {
			webViewBridgeCookies[suffix] = cookie
		}
		if userAgent != "" {
			webViewBridgeAgents[suffix] = userAgent
		}
	}
	for _, h := range fetchHosts {
		webViewBridgeFetchHosts[h] = true
	}
	for _, suffix := range fetchSuffixes {
		webViewBridgeFetchSuffixes[suffix] = true
	}
	webViewBridgeMu.Unlock()

	if engine.downloader != nil && engine.downloader.limiter != nil {
		engine.downloader.limiter.mu.Lock()
		for _, h := range hosts {
			delete(engine.downloader.limiter.backoffs, h)
			delete(engine.downloader.limiter.backgroundBackoffs, h)
		}
		for h := range engine.downloader.limiter.backoffs {
			for _, suffix := range suffixes {
				if strings.HasSuffix(h, suffix) {
					delete(engine.downloader.limiter.backoffs, h)
				}
			}
		}
		for h := range engine.downloader.limiter.backgroundBackoffs {
			for _, suffix := range suffixes {
				if strings.HasSuffix(h, suffix) {
					delete(engine.downloader.limiter.backgroundBackoffs, h)
				}
			}
		}
		engine.downloader.limiter.mu.Unlock()
	}
	return map[string]any{"ok": true, "hosts": hosts, "suffixes": suffixes}
}

func bridgeMatchesPattern(host, pattern string) bool {
	p := strings.ToLower(strings.TrimSpace(pattern))
	if p == "" {
		return false
	}
	if strings.HasPrefix(p, "*.") || strings.HasPrefix(p, ".") {
		return strings.HasSuffix(host, "."+strings.TrimLeft(p, "*."))
	}
	return host == normalizeBridgeHost(p)
}

func firstChallengeURL(candidates []string) string {
	for _, h := range candidates {
		s := strings.TrimSpace(h)
		if s == "" || strings.HasPrefix(s, "*.") || strings.HasPrefix(s, ".") {
			continue
		}
		if strings.Contains(s, "://") {
			return s
		}
		return "https://" + s
	}
	return ""
}

func (engine *nativeEngine) sourceChallengeURL(source string) string {
	id := canonicalProviderSource(source)
	// 模組申報咗 verifyUrl 時優先用申報值，冇先用 BaseURL 推斷。
	if desc, ok := registeredDescriptor(id); ok && strings.TrimSpace(desc.VerifyURL) != "" {
		return strings.TrimSpace(desc.VerifyURL)
	}
	base := ""
	if engine.downloader != nil {
		base = strings.TrimSpace(engine.downloader.providerBaseURL(id))
	}
	desc, hasDesc := registeredDescriptor(id)
	if base == "" && hasDesc {
		base = strings.TrimSpace(desc.BaseURL)
	}
	if hasDesc && (len(desc.Hosts) > 0 || len(desc.Aliases) > 0) {
		baseHost := normalizeBridgeHost(base)
		matched := false
		if baseHost != "" {
			for _, item := range desc.Aliases {
				if bridgeMatchesPattern(baseHost, item) {
					matched = true
					break
				}
			}
			if !matched {
				for _, item := range desc.Hosts {
					if bridgeMatchesPattern(baseHost, item) {
						matched = true
						break
					}
				}
			}
		}
		if !matched {
			if u := firstChallengeURL(desc.Aliases); u != "" {
				return u
			}
			if u := firstChallengeURL(desc.Hosts); u != "" {
				return u
			}
		}
	}
	if base != "" {
		return base
	}
	if hasDesc {
		if u := firstChallengeURL(desc.Aliases); u != "" {
			return u
		}
		if u := firstChallengeURL(desc.Hosts); u != "" {
			return u
		}
	}
	return ""
}

func normalizeBridgeHost(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	if strings.Contains(s, "://") {
		if u, err := url.Parse(s); err == nil {
			return strings.ToLower(u.Hostname())
		}
	}
	if host, _, ok := strings.Cut(s, ":"); ok {
		s = host
	}
	return strings.ToLower(strings.TrimSpace(s))
}

func isWebViewBridgeHost(rawURL string) (int, string, bool) {
	u, err := url.Parse(rawURL)
	if err != nil {
		return 0, "", false
	}
	host := strings.ToLower(u.Hostname())
	if host == "" {
		return 0, "", false
	}
	webViewBridgeMu.RLock()
	port := webViewBridgePort
	ok := port > 0 && webViewBridgeHosts[host]
	if !ok && port > 0 {
		for suffix := range webViewBridgeSuffixes {
			if strings.HasSuffix(host, suffix) {
				ok = true
				break
			}
		}
	}
	webViewBridgeMu.RUnlock()
	return port, host, ok
}

// isWebViewBridgeFetchHost mirrors isWebViewBridgeHost but only matches
// the primary verified hosts (rawHost + descriptor BaseURL/Aliases).
// Downloader.Fetch uses it to decide whether a GET may be routed
// through the WebView bridge; descriptor CDN/embed hosts deliberately
// do not match here.
func isWebViewBridgeFetchHost(rawURL string) (int, string, bool) {
	u, err := url.Parse(rawURL)
	if err != nil {
		return 0, "", false
	}
	host := strings.ToLower(u.Hostname())
	if host == "" {
		return 0, "", false
	}
	webViewBridgeMu.RLock()
	port := webViewBridgePort
	ok := port > 0 && webViewBridgeFetchHosts[host]
	if !ok && port > 0 {
		for suffix := range webViewBridgeFetchSuffixes {
			if strings.HasSuffix(host, suffix) {
				ok = true
				break
			}
		}
	}
	webViewBridgeMu.RUnlock()
	return port, host, ok
}

func webViewBridgeHeaders(rawURL string) (cookie, userAgent string) {
	u, err := url.Parse(rawURL)
	if err != nil {
		return "", ""
	}
	host := strings.ToLower(u.Hostname())
	if host == "" {
		return "", ""
	}
	webViewBridgeMu.RLock()
	defer webViewBridgeMu.RUnlock()
	cookie = webViewBridgeCookies[host]
	userAgent = webViewBridgeAgents[host]
	if cookie == "" || userAgent == "" {
		for suffix := range webViewBridgeSuffixes {
			if strings.HasSuffix(host, suffix) {
				if cookie == "" {
					cookie = webViewBridgeCookies[suffix]
				}
				if userAgent == "" {
					userAgent = webViewBridgeAgents[suffix]
				}
			}
		}
	}
	return cookie, userAgent
}

func webViewBridgeFetch(ctx context.Context, rawURL string) (string, string, bool, error) {
	port, host, ok := isWebViewBridgeHost(rawURL)
	if !ok {
		return "", "", false, nil
	}
	endpoint := fmt.Sprintf("http://127.0.0.1:%d/fetch?url=%s", port, url.QueryEscape(rawURL))
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return "", "", true, err
	}
	resp, err := webViewLocalClient.Do(req)
	if err != nil {
		return "", "", true, err
	}
	defer resp.Body.Close()
	bodyBytes, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return "", "", true, err
	}
	var payload struct {
		OK     bool   `json:"ok"`
		Status int    `json:"status"`
		HTML   string `json:"html"`
		URL    string `json:"url"`
		Error  string `json:"error"`
	}
	if err := json.Unmarshal(bodyBytes, &payload); err != nil {
		return "", "", true, err
	}
	if !payload.OK {
		if payload.Error != "" {
			return "", "", true, errors.New(payload.Error)
		}
		return "", "", true, errors.New("WebView 请求失败")
	}
	if bridgeChallenge(host, payload.HTML, payload.Status, payload.URL) {
		return "", "", true, errors.New("该站已开启人机验证，请点击「完成人机验证」通过后再试 (" + wafChallengeMarker + ")")
	}
	finalURL := payload.URL
	if finalURL == "" {
		finalURL = rawURL
	}
	return payload.HTML, finalURL, true, nil
}

// bridgeChallenge 判断桥接抓回来的页面是不是 WAF 挑战页（登记的
// clearance 已失效）：Cloudflare 标记、SafeLine 标记（配合状态码；
// GET 抓页状态未知时为 0，渲染后正文带标记即算）、468 裸码，或
// 最终地址落在 SafeLine 挑战基建域名。是挑战就注销该 host 的
// 全部桥接登记（含 fetch 路由表）并通知 Dart 清走 source 登记，
// 之后 ensureVerified 先會重新恢復／驗證，唔會一直以為仲登記緊。
func bridgeChallenge(host, body string, status int, finalURL string) bool {
	lower := strings.ToLower(body)
	cloudflare := strings.Contains(lower, "_cf_chl_opt") ||
		(strings.Contains(lower, "<title>just a moment") && strings.Contains(lower, "cloudflare"))
	safeLine := status == 468 ||
		(safeLineBodyMarker(lower) &&
			(status == 0 || status == http.StatusForbidden || status == http.StatusServiceUnavailable))
	if finalHost := normalizeBridgeHost(finalURL); finalHost == "challenge.rivers.chaitin.cn" {
		safeLine = true
	}
	if !cloudflare && !safeLine {
		return false
	}
	webViewBridgeMu.Lock()
	port := webViewBridgePort
	sources := map[string]bool{}
	if source := webViewBridgeSources[host]; source != "" {
		sources[source] = true
	}
	delete(webViewBridgeHosts, host)
	delete(webViewBridgeFetchHosts, host)
	delete(webViewBridgeCookies, host)
	delete(webViewBridgeAgents, host)
	delete(webViewBridgeSources, host)
	for suffix := range webViewBridgeSuffixes {
		if strings.HasSuffix(host, suffix) {
			if source := webViewBridgeSources[suffix]; source != "" {
				sources[source] = true
			}
			delete(webViewBridgeSuffixes, suffix)
			delete(webViewBridgeCookies, suffix)
			delete(webViewBridgeAgents, suffix)
			delete(webViewBridgeSources, suffix)
		}
	}
	for suffix := range webViewBridgeFetchSuffixes {
		if strings.HasSuffix(host, suffix) {
			delete(webViewBridgeFetchSuffixes, suffix)
		}
	}
	webViewBridgeMu.Unlock()
	if port > 0 && len(sources) > 0 {
		list := make([]string, 0, len(sources))
		for source := range sources {
			list = append(list, source)
		}
		go notifyBridgeDeregistered(port, host, list)
	}
	return true
}

// notifyBridgeDeregistered 通知 Dart 侧桥接回环服务：呢個 host 嘅
// 登記已因挑戰註銷，清走對應 source 嘅已登記記錄。通知失敗唔
// 阻攞頁流程（錯誤本身已帶 WAF_CHALLENGE 標記，自愈入口會兜）。
func notifyBridgeDeregistered(port int, host string, sources []string) {
	payload, err := json.Marshal(map[string]any{"host": host, "sources": sources})
	if err != nil {
		return
	}
	endpoint := fmt.Sprintf("http://127.0.0.1:%d/deregister", port)
	req, err := http.NewRequest(http.MethodPost, endpoint, bytes.NewReader(payload))
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", "application/json")
	client := &http.Client{Timeout: 3 * time.Second}
	resp, err := client.Do(req)
	if err == nil {
		resp.Body.Close()
	}
}

type webViewBridgeRequestPayload struct {
	URL             string            `json:"url"`
	Method          string            `json:"method"`
	Headers         map[string]string `json:"headers"`
	Body            string            `json:"body"`
	FollowRedirects bool              `json:"followRedirects"`
}

type webViewBridgeResponsePayload struct {
	OK      bool              `json:"ok"`
	Status  int               `json:"status"`
	Headers map[string]string `json:"headers"`
	Body    string            `json:"body"`
	URL     string            `json:"url"`
	Error   string            `json:"error"`
}

func webViewBridgeRequest(ctx context.Context, method, rawURL string, header map[string]string, body []byte, followRedirects bool) (int, http.Header, []byte, string, bool, error) {
	port, host, ok := isWebViewBridgeHost(rawURL)
	if !ok {
		return 0, nil, nil, "", false, nil
	}
	encoded, err := json.Marshal(webViewBridgeRequestPayload{
		URL:             rawURL,
		Method:          method,
		Headers:         header,
		Body:            base64.StdEncoding.EncodeToString(body),
		FollowRedirects: followRedirects,
	})
	if err != nil {
		return 0, nil, nil, "", true, err
	}
	endpoint := fmt.Sprintf("http://127.0.0.1:%d/fetch", port)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(encoded))
	if err != nil {
		return 0, nil, nil, "", true, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := webViewLocalClient.Do(req)
	if err != nil {
		return 0, nil, nil, "", true, err
	}
	defer resp.Body.Close()
	bodyBytes, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return 0, nil, nil, "", true, err
	}
	var payload webViewBridgeResponsePayload
	if err := json.Unmarshal(bodyBytes, &payload); err != nil {
		return 0, nil, nil, "", true, err
	}
	if !payload.OK {
		if payload.Error != "" {
			return 0, nil, nil, "", true, errors.New(payload.Error)
		}
		return 0, nil, nil, "", true, errors.New("WebView 请求失败")
	}
	respBody, err := base64.StdEncoding.DecodeString(payload.Body)
	if err != nil {
		return 0, nil, nil, "", true, err
	}
	if bridgeChallenge(host, string(respBody), payload.Status, payload.URL) {
		return 0, nil, nil, "", true, errors.New("该站已开启人机验证，请点击「完成人机验证」通过后再试 (" + wafChallengeMarker + ")")
	}
	respHeader := http.Header{}
	for name, value := range payload.Headers {
		respHeader.Set(name, value)
	}
	finalURL := payload.URL
	if finalURL == "" {
		finalURL = rawURL
	}
	return payload.Status, respHeader, respBody, finalURL, true, nil
}
