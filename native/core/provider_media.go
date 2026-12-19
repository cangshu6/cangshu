package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type ProviderMedia struct {
	Credentials *MediaCredentials
	URL         string
	Referer     string
	Duration    time.Duration
	Playlist    string
	HLSKey      []byte
	CENCKey     []byte
	Quality     int
	Label       string
	Variants    []ProviderMedia
	// Subtitles 由模組在 resolveMedia 回傳（外掛字幕契約，見
	// jsMedia）：每條 {label, url}，只接受 .srt／.ass；app 喺
	// 解析播放嗰陣下載成本地檔（帶模組媒體授權），播放器經
	// SubtitleTrack.uri 載入。未申報時為空，行為不變。
	Subtitles []MediaSubtitle
}

// MediaSubtitle 係一條外掛字幕：label 係顯示名（例如「中文」），
// url 係字幕檔地址（http/https，唔可以帶 userinfo 憑證——
// 授權由模組 mediaAuthorization 提供，唔寫入 URL）。
type MediaSubtitle struct {
	Label string `json:"label"`
	URL   string `json:"url"`
}

func (d *Downloader) providerBaseURL(source string) string {
	source = canonicalProviderSource(source)
	if descriptor, ok := registeredDescriptor(source); ok {
		if p, ok := d.provider(source); ok {
			if sited, ok := providerAs[Sited](p); ok {
				return strings.TrimRight(sited.BaseURL(), "/")
			}
		}
		return strings.TrimRight(descriptor.BaseURL, "/")
	}
	return "https://d2pypzndaqisk.cloudfront.net"
}

func ProviderSourceForURL(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if id, ok := registeredSource(host); ok {
		return id
	}
	return ""
}

func (d *Downloader) providerURLCandidates(ctx context.Context, raw string) []string {
	source := ProviderSourceForURL(raw)
	if descriptor, registered := registeredDescriptor(source); source == "" || registered && descriptor.NoHostRotation {
		return []string{raw}
	}
	parsed, _ := url.Parse(raw)
	d.providerMu.Lock()
	preferred := d.providerHosts[source]
	d.providerMu.Unlock()
	var candidates []string
	seen := map[string]bool{}
	add := func(candidate string) {
		if candidate != "" && !seen[candidate] {
			seen[candidate] = true
			candidates = append(candidates, candidate)
		}
	}
	add(RehostProviderURL(parsed, preferred))
	configured := d.providerBaseURL(source)
	add(RehostProviderURL(parsed, configured))
	if ProviderSourceForURL(configured) == "" {
		return candidates
	}
	rotated := []string{raw}
	if mirrors, ok := ctx.Value(providerTextMirrorsKey{}).([]string); ok {
		rotated = mirrors
	} else if p, ok := d.provider(source); ok {
		if rotator, ok := providerAs[URLRotator](p); ok {
			rotated = rotator.URLCandidates(raw)
		}
	}
	for _, candidate := range rotated {
		add(candidate)
	}
	return candidates
}

// BrowserVerifyPrefix 标记「需要先用浏览器完成验证」的分集地址。
//
// 站源把 videoUrl 写成 browser://<短链地址> 时，应用先用隐藏浏览器走完
// Cloudflare 挑战，把落地地址写回 pageUrl，再调用 resolveMedia 取直链。
const BrowserVerifyPrefix = "browser://"

// BrowserVerifyError 表示这一集需要先在浏览器里完成验证。
// 应用据此启动隐藏浏览器，而不是当成普通失败。
type BrowserVerifyError struct {
	// Address 是 browser:// 后面的短链地址。
	Address string
}

func (err BrowserVerifyError) Error() string {
	return "这一集需要在应用内浏览器完成验证后才能播放"
}

// browserVerifyAddress 判断分集地址是不是 browser:// 短链，返回后面的地址。
func browserVerifyAddress(videoURL string) (string, bool) {
	trimmed := strings.TrimSpace(videoURL)
	if !strings.HasPrefix(trimmed, BrowserVerifyPrefix) {
		return "", false
	}
	address := strings.TrimSpace(strings.TrimPrefix(trimmed, BrowserVerifyPrefix))
	return address, address != ""
}

func (d *Downloader) resolveProviderMedia(ctx context.Context, task Task) (ProviderMedia, error) {
	chapter := task.Chapter
	chapter.Source = canonicalProviderSource(chapter.Source)
	if chapter.Source == "" {
		chapter.Source = SourceFromDramaID(task.DramaID)
	}
	// 分集地址带 browser:// 前缀时，先让应用去走浏览器验证。
	// 落地地址会被写回 pageUrl，此时 videoUrl 已清空，才继续正常解析。
	if address, needed := browserVerifyAddress(chapter.VideoURL); needed {
		return ProviderMedia{}, BrowserVerifyError{Address: address}
	}
	p, ok := d.provider(chapter.Source)
	if !ok {
		return ProviderMedia{}, fmt.Errorf("unsupported provider source: %s", chapter.Source)
	}
	return p.ResolveMedia(ctx, task)
}

func (d *Downloader) finishProviderMedia(ctx context.Context, media ProviderMedia, source string) (ProviderMedia, error) {
	if !IsProviderHTTPMediaURL(media.URL) {
		return ProviderMedia{}, fmt.Errorf("%s 未返回有效播放地址，请刷新章节或确认站点访问权限", source)
	}
	parsed, _ := url.Parse(media.URL)
	if strings.HasSuffix(strings.ToLower(parsed.Path), ".m3u8") {
		playlist, finalURL, err := d.fetchMediaPlaylist(ctx, media.URL, media.Referer)
		if err != nil {
			return ProviderMedia{}, fmt.Errorf("获取播放列表失败: %w", err)
		}
		if !strings.HasPrefix(strings.TrimSpace(strings.TrimPrefix(playlist, "\ufeff")), "#EXTM3U") {
			return ProviderMedia{}, fmt.Errorf("站点未返回有效 M3U8，可能需要登录或链接已失效")
		}
		media.URL = finalURL
		// 直播媒體播放列表不能快照（見 prepareWebProviderMedia）。
		if !isLiveMediaPlaylist(playlist) {
			if duration := M3u8Duration(playlist); duration > 0 {
				media.Duration = duration
			}
			media.Playlist = playlist
		}
	}
	return media, nil
}

// 慢抓頁診斷（+211）：單次直連請求超過 3 秒就寫入 app.log
// （event=slow_provider_fetch），連同耗時、狀態碼、CF-Ray。
// 計嘅係 DNS＋連接＋TLS＋TTFB 總和——抓頁經 tls-client 傳輸，
// 唔行 net/http 標準 dialer，httptrace 攞唔到 DNS／connect／
// TLS 嘅 phase 細分，總耗時已足夠分辨「12 秒 timeout＋重試」
// 定係其他環節慢。只係 log，唔改重試／超時／回傳行為。
const slowProviderFetchThreshold = 3 * time.Second

func (d *Downloader) recordSlowProviderFetch(
	rawURL, candidate, method string,
	attempt, attempts int,
	timeout, elapsed time.Duration,
	resp *http.Response, err error,
) {
	host, path := "", ""
	if parsed, parseErr := url.Parse(candidate); parseErr == nil && parsed != nil {
		host, path = parsed.Host, parsed.Path
	}
	status, cfRay := 0, ""
	if resp != nil {
		status = resp.StatusCode
		cfRay = resp.Header.Get("CF-Ray")
	}
	outcome := fmt.Sprintf("status=%d", status)
	if err != nil {
		outcome = "error: " + err.Error()
	}
	d.recordDiagnostic(diagnosticEvent{
		Level:      "warning",
		Event:      "slow_provider_fetch",
		Source:     ProviderSourceForURL(rawURL),
		Host:       host,
		HTTPStatus: status,
		CFRay:      cfRay,
		DurationMs: elapsed.Milliseconds(),
		Message: fmt.Sprintf(
			"attempt %d/%d %s %s%s took %.1fs (timeout %.0fs): %s",
			attempt, attempts, method, host, path,
			elapsed.Seconds(), timeout.Seconds(), outcome,
		),
	})
}

func (d *Downloader) fetchProviderRequest(ctx context.Context, rawURL, referer string, payload []byte) (string, error) {
	// 命中 WebView 验证桥接的域名时，改走应用内浏览器取页面：Cloudflare 挑战
	// 只有真实浏览器内核能过，普通 HTTP 请求会一直拿到 Just a moment 页面。
	if payload == nil {
		if html, finalURL, handled, err := webViewBridgeFetch(ctx, rawURL); handled {
			if err == nil {
				if responses, ok := ctx.Value(playbackResponseURLsKey{}).(*playbackResponseURLs); ok && responses != nil {
					responses.values.Store(rawURL, finalURL)
				}
			}
			return html, err
		}
	}
	retries := d.cfg.Retries
	if retries <= 0 {
		retries = 3
	}
	if referer == "" {
		referer = rawURL
	}
	candidates := d.providerURLCandidates(ctx, rawURL)
	var lastErr error
	tried := 0
	for _, candidate := range candidates {
		if err := ctx.Err(); err != nil {
			return "", err
		}
		attempts := retries
		if len(candidates) > 1 {
			attempts = 1
		}
		for attempt := 1; attempt <= attempts; attempt++ {
			tried++
			if attempt > 1 {
				select {
				case <-time.After(time.Duration(attempt) * time.Second):
				case <-ctx.Done():
					return "", ctx.Err()
				}
			}
			timeout := ProviderTimeout
			if len(candidates) > 1 {
				timeout = 5 * time.Second
			}
			method, requestBody := http.MethodGet, io.Reader(nil)
			if payload != nil {
				method, requestBody = http.MethodPost, bytes.NewReader(payload)
			}
			attemptStart := time.Now()
			req, err := http.NewRequestWithContext(ctx, method, candidate, requestBody)
			if err != nil {
				return "", err
			}
			if payload != nil {
				req.Header.Set("Content-Type", "application/json")
				req.Header.Set("Accept", "application/json")
			}
			bridgeCookie, bridgeUA := webViewBridgeHeaders(candidate)
			req.Header.Set("User-Agent", UserAgent)
			if agent, ok := ctx.Value(providerTextUserAgentKey{}).(string); ok && agent != "" {
				req.Header.Set("User-Agent", agent)
			} else if bridgeUA != "" {
				req.Header.Set("User-Agent", bridgeUA)
			}
			if ProviderSourceForURL(rawURL) != "" {
				req.Header.Set("Referer", providerRefererForURL(candidate, referer))
			} else {
				req.Header.Set("Referer", referer)
			}
			req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
			if cookie, ok := ctx.Value(providerTextCookieKey{}).(string); ok && cookie != "" {
				req.Header.Set("Cookie", cookie)
			} else if bridgeCookie != "" {
				req.Header.Set("Cookie", bridgeCookie)
			}
			if noCache, _ := ctx.Value(providerTextNoCacheKey{}).(bool); noCache {
				req.Header.Set("Cache-Control", "no-cache")
			}
			resp, err := d.doCatalogRequestWithTimeout(req, timeout)
			requestElapsed := time.Since(attemptStart)
			if requestElapsed > slowProviderFetchThreshold {
				d.recordSlowProviderFetch(
					rawURL, candidate, method, attempt, attempts, timeout,
					requestElapsed, resp, err,
				)
			}
			if err != nil {
				lastErr = err
				var backoff *RequestBackoff
				if errors.As(err, &backoff) {
					break
				}
				continue
			}
			body, readErr := io.ReadAll(io.LimitReader(resp.Body, ProviderMaxBodyBytes+1))
			closeErr := resp.Body.Close()
			if readErr != nil {
				lastErr = readErr
				continue
			}
			if closeErr != nil {
				lastErr = closeErr
				continue
			}
			if len(body) > ProviderMaxBodyBytes {
				lastErr = fmt.Errorf("response exceeds %d bytes", ProviderMaxBodyBytes)
				continue
			}
			if resp.StatusCode < 200 || resp.StatusCode >= 300 || catalogResponseBlockReason(resp, body) != "" {
				lastErr = d.catalogResponseError(req, resp, body)
				if catalogResponseBlockReason(resp, body) != "" || resp.StatusCode >= 400 && resp.StatusCode < 500 && resp.StatusCode != 408 {
					break
				}
				continue
			}
			if source := ProviderSourceForURL(rawURL); source != "" {
				effectiveURL := req.URL
				if resp.Request != nil {
					effectiveURL = resp.Request.URL
				}
				d.providerMu.Lock()
				d.providerHosts[source] = effectiveURL.Scheme + "://" + effectiveURL.Host
				d.providerMu.Unlock()
			}
			rememberPlaybackResponseURL(ctx, rawURL, resp)
			return string(body), nil
		}
	}
	if len(candidates) > 1 && lastErr != nil {
		name := "站源"
		if descriptor, ok := registeredDescriptor(ProviderSourceForURL(rawURL)); ok && descriptor.Name != "" {
			name = descriptor.Name
		}
		return "", fmt.Errorf("%s请求失败：已尝试 %d 个域名，最后错误：%w", name, tried, lastErr)
	}
	return "", lastErr
}

func RehostProviderURL(u *url.URL, mirror string) string {
	mu, err := url.Parse(mirror)
	if err != nil || mu.Host == "" {
		return ""
	}
	copyURL := *u
	copyURL.Scheme = mu.Scheme
	copyURL.Host = mu.Host
	return copyURL.String()
}

func providerRefererForURL(candidate, fallback string) string {
	target, err := url.Parse(candidate)
	previous, previousErr := url.Parse(fallback)
	if err != nil || target.Host == "" || previousErr != nil || previous.Host == "" {
		return fallback
	}
	if source := ProviderSourceForURL(fallback); source != "" && (source == ProviderSourceForURL(candidate) || ProviderSourceForURL(candidate) == "") {
		previous.Scheme, previous.Host = target.Scheme, target.Host
	}
	previous.Fragment = ""
	return previous.String()
}

func (d *Downloader) GetHuangguoChapters(ctx context.Context, source, sourceID string) (string, []Chapter, error) {
	p, ok := d.provider(source)
	if !ok {
		return "", nil, fmt.Errorf("unsupported provider source: %s", source)
	}
	drama, chapters, err := p.Detail(ctx, sourceID)
	return drama.DisplayTitle(), chapters, err
}

// repairJavBusCover：無碼封面 /imgs/thumbs|cover/<id> 嘅 id
// 空間同有碼 /pics/ 唔同（實測無碼 121026_001 id 22xy 嘅
// /pics/cover/22xy_b.jpg 係另一部有碼作品），絕對唔可以
// 跨命名空間改寫。fix13 前呢度將所有 /imgs/ URL 清走
// （舊判斷 /imgs/ 回 404，其實係冇帶 Referer 回 403；
// 2026-12-15 實測帶 Referer https://www.javbus.com/
// /imgs/cover、/imgs/bigsample 全部 200）——無碼詳情
// 劇照 cover 正係 /imgs/bigsample/<id>_b_<n>.jpg，俾
// repairCover 清空後成版 placeholder（用戶真機截圖），
// 無碼列表封面 /imgs/cover 一樣中招。/imgs/ 原樣保留，
// Referer 由 nativeCoverReferer 按 host 帶。有碼縮圖
// 改大圖同 JS 一致。
func repairJavBusCover(cover string) string {
	if index := strings.Index(cover, "/pics/thumb/"); index >= 0 &&
		strings.Contains(cover[:index], "javbus.com") &&
		strings.HasSuffix(strings.SplitN(cover, "?", 2)[0], ".jpg") {
		head, tail := cover[:index], cover[index+len("/pics/thumb/"):]
		id, query, _ := strings.Cut(tail, "?")
		cover = head + "/pics/cover/" + strings.TrimSuffix(id, ".jpg") + "_b.jpg"
		if query != "" {
			cover += "?" + query
		}
	}
	return cover
}

func (d *Downloader) repairCover(drama LibraryDrama) string {
	if isJavBusSource(drama.Source) {
		drama.Cover = repairJavBusCover(drama.Cover)
	}
	if d == nil {
		return drama.Cover
	}
	for _, source := range []string{drama.Source, SourceFromDramaID(drama.ID)} {
		if p, ok := d.provider(source); ok {
			if repairer, ok := providerAs[CoverRepairer](p); ok {
				return repairer.RepairCover(drama)
			}
		}
	}
	return drama.Cover
}

func (d *Downloader) mediaAuthorizer(address *url.URL) MediaAuthorizer {
	for _, descriptor := range registeredDescriptors() {
		if p, ok := d.provider(descriptor.ID); ok {
			if authorizer, ok := providerAs[MediaAuthorizer](p); ok && authorizer.AuthorizesMedia(address) {
				return authorizer
			}
		}
	}
	return nil
}

// attachMediaAuthorization：URL 屬於申報 mediaAuth 的模組時，
// 向模組攞授權頭並附加到請求（同播放路徑一樣做法）；無授權
// 模組時回 nil，不改請求。回傳 authorizer、授權頭名同已發送
// 嘅值，供
// 401/403 時 reject 後重取憑證再試。憑證唔會寫入 URL
// （ValidNativeCoverURL 本來就拒絕帶 userinfo 的地址）。
func (d *Downloader) attachMediaAuthorization(request *http.Request, referer string) (MediaAuthorizer, string, string, error) {
	authorizer := d.mediaAuthorizer(request.URL)
	if authorizer == nil {
		return nil, "", "", nil
	}
	header, value, err := authorizer.MediaAuthorization(request.Context(), request.URL, referer)
	if err != nil {
		return nil, "", "", err
	}
	request.Header.Set(header, value)
	return authorizer, header, value, nil
}

// redirectAuthGuard 守住模組授權頭唔跟 redirect 去第三方：
// 授權只對原請求 host（連 port）有效，跨 host 或者 https
// 降級 http 時剝走授權頭同常見敏感頭（Authorization、
// Cookie、Www-Authenticate、X-Preview-Token）。Go 標準庫
// 只會喺跨 hostname 時剝 Authorization／Cookie，自訂頭名
// （例如 X-Token）同同 hostname 唔同 port 都會照帶，唔可以
// 靠佢。redirect 返原 host 時補返授權頭（中途剝走咗，標準
// 庫唔會自己加返）；401/403 重取憑證後更新 header／value，
// 第二次請求嘅 redirect 跟新憑證。Referer 唔喺剝走之列：
// 圖床防盜鏈靠佢，caller 照舊喺 guard 之後 set。
type redirectAuthGuard struct {
	origin *url.URL
	header string
	value  string
}

func newRedirectAuthGuard(origin *url.URL, header, value string) *redirectAuthGuard {
	return &redirectAuthGuard{origin: origin, header: header, value: value}
}

func (guard *redirectAuthGuard) apply(request *http.Request) {
	if guard == nil || guard.origin == nil || request == nil || request.URL == nil {
		return
	}
	sameHost := strings.EqualFold(request.URL.Host, guard.origin.Host)
	downgrade := strings.EqualFold(guard.origin.Scheme, "https") &&
		!strings.EqualFold(request.URL.Scheme, "https")
	if sameHost && !downgrade {
		if guard.header != "" && request.Header.Get(guard.header) == "" {
			request.Header.Set(guard.header, guard.value)
		}
		return
	}
	for _, name := range []string{"Authorization", "Cookie", "Www-Authenticate", "X-Preview-Token", guard.header} {
		if name != "" {
			request.Header.Del(name)
		}
	}
}

// downloadAuthorizedFile：以模組媒體授權下載一個檔案（外掛字幕／
// EPUB 等），寫入 cacheDir 內以 URL 雜湊命名嘅快取檔；已下載過
// 直接回傳舊檔。只接受 allowedExts 內嘅副檔名（細楷比對）、單檔
// 唔超過 maxBytes、目錄總量唔超過 dirCap（超出刪最舊嘅檔）。
// 公開 URL（無授權模組）行為不變；401/403 時按播放路徑做法
// reject 後重取憑證再試一次。呼叫方傳入嘅 client 決定單次請求
// 逾時（字幕用共用 client，EPUB 用 90 秒 comicClient）。
func (d *Downloader) downloadAuthorizedFile(ctx context.Context, rawURL, referer, cacheDir string, allowedExts map[string]bool, maxBytes, dirCap int64, client *http.Client) (string, error) {
	address, err := url.Parse(rawURL)
	if err != nil || !ValidNativeCoverURL(address) {
		return "", errors.New("文件地址无效")
	}
	ext := strings.ToLower(filepath.Ext(address.Path))
	if ext == "" || !allowedExts[ext] {
		return "", fmt.Errorf("不支持的文件格式：%s", ext)
	}
	if client == nil {
		client = d.client
	}
	if err := os.MkdirAll(cacheDir, 0700); err != nil {
		return "", err
	}
	digest := sha256.Sum256([]byte(rawURL))
	path := filepath.Join(cacheDir, hex.EncodeToString(digest[:])+ext)
	if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() > 0 && info.Size() <= maxBytes {
		return path, nil
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return "", err
	}
	request.Header.Set("User-Agent", UserAgent)
	if strings.TrimSpace(referer) != "" {
		request.Header.Set("Referer", referer)
	}
	authorizer, authHeader, authValue, err := d.attachMediaAuthorization(request, referer)
	if err != nil {
		return "", fmt.Errorf("获取文件凭证失败: %w", err)
	}
	guard := newRedirectAuthGuard(request.URL, authHeader, authValue)
	downloaded := *client
	downloaded.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !ValidNativeCoverURL(request.URL) {
			return errors.New("文件重定向地址无效")
		}
		guard.apply(request)
		if strings.TrimSpace(referer) != "" {
			request.Header.Set("Referer", referer)
		}
		return nil
	}
	response, err := downloaded.Do(request)
	if err != nil {
		return "", err
	}
	if authorizer != nil && (response.StatusCode == http.StatusUnauthorized || response.StatusCode == http.StatusForbidden) {
		_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 64<<10))
		response.Body.Close()
		authorizer.RejectMediaAuthorization(request.URL, authValue)
		_, guard.header, guard.value, err = d.attachMediaAuthorization(request, referer)
		if err != nil {
			return "", fmt.Errorf("获取文件凭证失败: %w", err)
		}
		response, err = downloaded.Do(request)
		if err != nil {
			return "", err
		}
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return "", fmt.Errorf("文件请求失败：HTTP %d", response.StatusCode)
	}
	if response.ContentLength > maxBytes {
		return "", errors.New("文件过大")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, maxBytes+1))
	if err != nil {
		return "", err
	}
	if int64(len(data)) > maxBytes {
		return "", errors.New("文件过大")
	}
	if err := writeNativeCacheFile(path, data); err != nil {
		return "", err
	}
	pruneNativeCacheDir(cacheDir, dirCap)
	return path, nil
}

// pruneNativeCacheDir：目錄總量超出上限時由最舊開始刪，直到
// 唔超為止（字幕／EPUB 等下載快取共用）。
func pruneNativeCacheDir(directory string, cap int64) {
	entries, err := os.ReadDir(directory)
	if err != nil {
		return
	}
	type fileInfo struct {
		path string
		size int64
		mod  time.Time
	}
	files := make([]fileInfo, 0, len(entries))
	var total int64
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		info, err := entry.Info()
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		files = append(files, fileInfo{path: filepath.Join(directory, entry.Name()), size: info.Size(), mod: info.ModTime()})
		total += info.Size()
	}
	if total <= cap {
		return
	}
	sort.Slice(files, func(i, j int) bool { return files[i].mod.Before(files[j].mod) })
	for _, file := range files {
		if total <= cap {
			break
		}
		if err := os.Remove(file.path); err == nil {
			total -= file.size
		}
	}
}
