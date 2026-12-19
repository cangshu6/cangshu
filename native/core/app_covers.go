package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const nativeCoverMaxBytes = 20 << 20
const nativeCoverCacheBytes = 256 << 20
const nativeCoverCacheEntries = 2000
const nativeCoverTTL = 30 * 24 * time.Hour

type nativeCoverEntry struct {
	size      int64
	updatedAt time.Time
	usedAt    time.Time
}

type nativeCoverCall struct {
	done chan struct{}
	path string
	err  error
}

type nativeCoverCache struct {
	directory   string
	downloader  *Downloader
	mu          sync.Mutex
	entries     map[string]nativeCoverEntry
	pending     map[string]*nativeCoverCall
	slots       chan struct{}
	repairSlots chan struct{}
	repairs     map[string]*nativeCoverRepair
	// fingerprintHosts remembers cover CDN hosts that only answered
	// through the browser-fingerprint transport this session, so a
	// grid of covers from the same host does not repeat the failing
	// plain routes for every image.
	fingerprintHosts map[string]bool
	// normalHosts remembers hosts that answered on a plain route
	// this session, so they skip probe coordination. Session-only:
	// a CDN can start rejecting plain routes at any time, and the
	// full route sequence below re-probes on failure anyway.
	normalHosts map[string]bool
	// probes single-flights route discovery per unknown host: the
	// first cover from a host probes the routes while concurrent
	// covers from the same host wait for the verdict instead of
	// each repeating the failing routes.
	probes map[string]chan struct{}
	size   int64
	limit  int64
}

func newNativeCoverCache(directory string, downloader *Downloader) *nativeCoverCache {
	cache := &nativeCoverCache{
		directory: filepath.Join(directory, "covers-v1"), downloader: downloader,
		entries: map[string]nativeCoverEntry{}, pending: map[string]*nativeCoverCall{},
		slots: make(chan struct{}, 8), limit: nativeCoverCacheBytes,
		repairSlots: make(chan struct{}, 1), repairs: map[string]*nativeCoverRepair{},
		fingerprintHosts: map[string]bool{}, normalHosts: map[string]bool{},
		probes: map[string]chan struct{}{},
	}
	cache.loadCoverHostRoutes()
	cache.loadDmmTemplates()
	files, _ := os.ReadDir(cache.directory)
	for _, file := range files {
		if strings.HasPrefix(file.Name(), ".decode-") && !file.IsDir() {
			if info, err := file.Info(); err == nil && time.Since(info.ModTime()) > time.Hour {
				_ = os.Remove(filepath.Join(cache.directory, file.Name()))
			}
		}
		key, valid := strings.CutSuffix(file.Name(), ".img")
		if !valid || len(key) != 64 || file.IsDir() {
			continue
		}
		if _, err := hex.DecodeString(key); err != nil {
			continue
		}
		info, err := file.Info()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > nativeCoverMaxBytes {
			continue
		}
		cache.entries[key] = nativeCoverEntry{size: info.Size(), updatedAt: info.ModTime(), usedAt: info.ModTime()}
		cache.size += info.Size()
	}
	cache.prune("")
	return cache
}

func nativeCoverReferer(downloader *Downloader, source, address string) string {
	if canonicalProviderSource(source) == "tmdb" {
		return "https://www.themoviedb.org/"
	}
	if p, ok := downloader.provider(source); ok {
		if referer, ok := providerAs[CoverRefererProvider](p); ok {
			return referer.CoverReferer(address)
		}
	}
	// 日本AV 源有兩個站：JavDB 封面 CDN（c0.jdbstatic.com）唔查
	// Referer，但 JavBus 封面（www.javbus.com/pics/...）只認
	// Referer https://www.javbus.com/（實測帶 javdb.com 或唔帶
	// 都 403）。源 BaseURL 係 javdb.com，預設 Referer 會令所有
	// JavBus 後備封面（無碼列表/詳情/女優頭像）全滅，所以按
	// 封面 host 揀 Referer。
	if isJavBusSource(source) {
		if parsed, err := url.Parse(address); err == nil {
			host := strings.ToLower(parsed.Hostname())
			switch {
			case host == "javbus.com" || strings.HasSuffix(host, ".javbus.com"):
				return "https://www.javbus.com/"
			case strings.HasSuffix(host, ".dmm.co.jp"):
				return "https://www.dmm.co.jp/"
			case strings.HasSuffix(host, "caribbeancom.com"):
				return "https://www.caribbeancom.com/"
			case strings.HasSuffix(host, "1pondo.tv"):
				return "https://www.1pondo.tv/"
			case strings.HasSuffix(host, "10musume.com"):
				return "https://www.10musume.com/"
			case strings.HasSuffix(host, "pacopacomama.com"):
				return "https://www.pacopacomama.com/"
			case strings.HasSuffix(host, "mgstage.com"):
				return "https://www.mgstage.com/"
			case strings.HasSuffix(host, "avbase.net"):
				return "https://www.avbase.net/"
			}
		}
		return "https://javdb.com/"
	}
	return downloader.providerBaseURL(source) + "/"
}

// javbusCoverFallback：JavBus 大圖下載失敗時嘅後備縮圖 URL
// （同一張圖細版）；唔符合形態回空。有碼係
// /pics/cover/<id>_b.jpg -> /pics/thumb/<id>.jpg；無碼 id
// 空間唔同，係 /imgs/cover/<id>_b.jpg ->
// /imgs/thumbs/<id>.jpg（實測 2026-12-15 帶 Referer
// https://www.javbus.com/ 兩者都 200，960x540／180x240，
// 同詳情 bigImage 對得上），唔可以跨去 /pics/（嗰邊係另一
// 部作品）。
func javbusCoverFallback(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "javbus.com" && !strings.HasSuffix(host, ".javbus.com") {
		return ""
	}
	if !strings.HasSuffix(parsed.Path, "_b.jpg") {
		return ""
	}
	for _, pair := range [][2]string{
		{"/pics/cover/", "/pics/thumb/"},
		{"/imgs/cover/", "/imgs/thumbs/"},
	} {
		if !strings.HasPrefix(parsed.Path, pair[0]) {
			continue
		}
		id := strings.TrimSuffix(strings.TrimPrefix(parsed.Path, pair[0]), "_b.jpg")
		if id == "" || strings.Contains(id, "/") {
			return ""
		}
		parsed.Path = pair[1] + id + ".jpg"
		parsed.RawQuery = ""
		return parsed.String()
	}
	return ""
}

// ---- fix11 官網封面（DMM pl.jpg，無水印） ----
// cid 候選 template 同 JS 劇照嗰邊一致（javbus/main.js
// DMM_CID_TEMPLATES）：番號 -> cid 構造，逐個下載 pl.jpg
// 驗大小（pics.dmm 對不存在嘅圖回 200＋2732 bytes
// placeholder，>10000 先算真封面）。prefix 命中 template
// 記入記憶體，之後同前綴第一候選即中，列表唔使逐張查
// 詳情頁。實測 2026-12-15 有碼頭版 40 部命中 35 部
// （87.5%），連 SDHS-061/SSIS-497/ABW-001/MVG-184 共
// 44 部命中 39 部；唔中跌返 JavDB 圖，唔出錯圖。
// fix12 排序按命中率：1 前綴（START/SDHS 等）同無前綴
// （SSIS 等）最常見，118 三位係部分舊番；其餘罕見
// template 排後。探測係串行 HEAD，排前啲少打幾次。
var dmmCidTemplates = []struct {
	prefix string
	pad    int
}{
	{"1", 5}, {"", 5}, {"118", 3}, {"55", 5}, {"300", 5},
	{"13", 5}, {"84", 5}, {"107", 5}, {"433", 5},
	{"", 3}, {"1", 3}, {"118", 5},
}

// 已知片商 prefix 嘅 cid template（index 入
// dmmCidTemplates）：S1 系無前綴、Prestige 系 118
// 五位（ABW-001 cid=118abw00001 實測）。估錯唔出錯圖——直 GET 唔中會跌返探測其餘
// 候選；估啱就一 request 攞到封面，唔使 HEAD 探測
// 爆打 DMM（爆打觸發封鎖係列表成版 placeholder
// 嘅機制，2026-12-15 實測）。
var dmmStaticPrefixTemplate = map[string]int{
	"ssis": 1, "sone": 1, "ofje": 1, "ssni": 1,
	"abw": 11, "abf": 11, "abs": 11, "abp": 11, "mvg": 1,
}

var javbusCodePattern = regexp.MustCompile(`^([A-Za-z]+)-?(\d+)([A-Za-z]*)$`)

var dmmPrefixTemplateMu sync.Mutex
var dmmPrefixTemplate = map[string]int{}

func dmmCoverCandidates(code string) []string {
	match := javbusCodePattern.FindStringSubmatch(strings.TrimSpace(code))
	if match == nil {
		return nil
	}
	prefix := strings.ToLower(match[1])
	num, err := strconv.Atoi(match[2])
	if err != nil {
		return nil
	}
	suffix := strings.ToLower(match[3])
	order := make([]int, len(dmmCidTemplates))
	for i := range order {
		order[i] = i
	}
	dmmPrefixTemplateMu.Lock()
	learned, ok := dmmPrefixTemplate[prefix]
	dmmPrefixTemplateMu.Unlock()
	if !ok {
		learned, ok = dmmStaticPrefixTemplate[prefix]
	}
	if ok {
		reordered := []int{learned}
		for _, index := range order {
			if index != learned {
				reordered = append(reordered, index)
			}
		}
		order = reordered
	}
	seen := map[string]bool{}
	var candidates []string
	for _, index := range order {
		template := dmmCidTemplates[index]
		digits := strconv.Itoa(num)
		for len(digits) < template.pad {
			digits = "0" + digits
		}
		cid := template.prefix + prefix + digits + suffix
		if !seen[cid] {
			seen[cid] = true
			candidates = append(candidates, cid)
		}
	}
	return candidates
}

func rememberDmmTemplate(code, cid string) {
	match := javbusCodePattern.FindStringSubmatch(strings.TrimSpace(code))
	if match == nil {
		return
	}
	prefix := strings.ToLower(match[1])
	num, _ := strconv.Atoi(match[2])
	suffix := strings.ToLower(match[3])
	for index, template := range dmmCidTemplates {
		digits := strconv.Itoa(num)
		for len(digits) < template.pad {
			digits = "0" + digits
		}
		if template.prefix+prefix+digits+suffix == cid {
			dmmPrefixTemplateMu.Lock()
			dmmPrefixTemplate[prefix] = index
			dmmPrefixTemplateMu.Unlock()
			return
		}
	}
}

// ---- fix12 官網探測節流 ----
// fix11 真機實證：逐個候選全圖下載（placeholder 都跟
// redirect 下載）＋未知 host 路由重試（10s×3＋指紋），
// DMM 慢／唔通嗰陣一張封面燒晒 25 秒預算，連後備
// JavDB 圖都未開始就 placeholder，列表成版冇封面；
// 劇照 JS 串行 HEAD 6 秒×10 同樣燒爆。fix12 改：
// 候選只做 HEAD（唔跟 redirect，302 即 placeholder
// 唔中），單次 2 秒、總預算 3.5 秒；第一個探測就
// 網絡失敗即判定 DMM 唔通，記低 5 分鐘全 app 跳過
// 官網、直接跌返 JavDB/JavBus 圖，唔逐張封面重試
// 燒時間。命中先下載真圖（單次嘗試，唔行路由重試）。
// 全域同時最多 6 個 DMM 探測，避免列表爆打觸發限流。
var dmmProbeSlots = make(chan struct{}, 6)

var dmmDownMu sync.Mutex
var dmmDownUntil time.Time

func dmmOfficialDown() bool {
	dmmDownMu.Lock()
	defer dmmDownMu.Unlock()
	return time.Now().Before(dmmDownUntil)
}

func markDmmDown() { markDmmDownFor(5 * time.Minute) }

func markDmmDownFor(duration time.Duration) {
	dmmDownMu.Lock()
	if until := time.Now().Add(duration); until.After(dmmDownUntil) {
		dmmDownUntil = until
	}
	dmmDownMu.Unlock()
}

func markDmmUp() {
	dmmDownMu.Lock()
	dmmDownUntil = time.Time{}
	dmmDownMu.Unlock()
}

// headOfficialImage HEAD 一張官網圖：回 (命中, 有回應)。
// 有回應=false 即網絡失敗／逾時，呼叫方應即刻放棄
// 其餘候選。302（now_printing placeholder）唔跟、
// 當唔中但 host 通。
func (cache *nativeCoverCache) headOfficialImage(ctx context.Context, address string) (bool, bool) {
	select {
	case dmmProbeSlots <- struct{}{}:
		defer func() { <-dmmProbeSlots }()
	case <-ctx.Done():
		return false, false
	}
	probeCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(
		context.WithValue(probeCtx, nativeCoverNetworkKey{}, true),
		http.MethodHead, address, nil)
	if err != nil {
		return false, false
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", "https://www.dmm.co.jp/")
	client := *cache.downloader.client
	client.CheckRedirect = func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}
	response, err := client.Do(request)
	if err != nil {
		return false, false
	}
	defer response.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 4096))
	if response.StatusCode == http.StatusForbidden ||
		response.StatusCode == http.StatusTooManyRequests {
		// DMM 限流／封鎖：即刻長冷卻，唔好繼續打。
		markDmmDownFor(15 * time.Minute)
		return false, false
	}
	if response.StatusCode == http.StatusOK && response.ContentLength > 10000 {
		return true, true
	}
	return false, true
}

// probeDmmCid 每批 3 個候選平行 HEAD（learned
// template 喺第一批），總預算 5 秒。串行逐個探喺慢
// 網絡（單 request 2 秒）下預算內只試到 1-2 個候選，
// 命中率跌；全候選一齊爆打又驚觸發限流，分批係
// 中間路。回 cid（""=冇命中）。
func (cache *nativeCoverCache) probeDmmCid(ctx context.Context, code, suffix string, candidates []string) string {
	if dmmOfficialDown() {
		return ""
	}
	if len(candidates) == 0 {
		return ""
	}
	budgetCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	type probeResult struct {
		cid       string
		hit       bool
		responded bool
	}
	for start := 0; start < len(candidates); start += 3 {
		if budgetCtx.Err() != nil {
			return ""
		}
		end := min(start+3, len(candidates))
		results := make(chan probeResult, end-start)
		for _, cid := range candidates[start:end] {
			go func(cid string) {
				address := "https://pics.dmm.co.jp/digital/video/" + cid + "/" + cid + suffix
				hit, responded := cache.headOfficialImage(budgetCtx, address)
				results <- probeResult{cid: cid, hit: hit, responded: responded}
			}(cid)
		}
		anyResponded := false
		for range end - start {
			result := <-results
			if result.hit {
				markDmmUp()
				rememberDmmTemplate(code, result.cid)
				cache.saveDmmTemplates()
				return result.cid
			}
			if result.responded {
				anyResponded = true
			}
		}
		if !anyResponded {
			// 成批網絡失敗／逾時：DMM 唔通，記低冷卻，
			// 之後封面直接行後備圖，唔逐張燒時間。
			if ctx.Err() == nil {
				markDmmDown()
			}
			return ""
		}
	}
	return ""
}

// downloadOfficialImage 直 GET 一張官網圖（唔跟
// redirect：真圖 200、placeholder 302 去
// now_printing）。回 (data, 有回應)：有回應但唔中
// （302/404/細圖）呼叫方可以試其餘候選；網絡失敗／
// 403／429 即冷卻跌返後備。單次 8 秒，唔行
// downloadRoutes 嗰套重試（列表封面等唔起）。
func (cache *nativeCoverCache) downloadOfficialImage(ctx context.Context, address string) ([]byte, bool) {
	select {
	case dmmProbeSlots <- struct{}{}:
		defer func() { <-dmmProbeSlots }()
	case <-ctx.Done():
		return nil, false
	}
	downloadCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(
		context.WithValue(downloadCtx, nativeCoverNetworkKey{}, true),
		http.MethodGet, address, nil)
	if err != nil {
		return nil, false
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", "https://www.dmm.co.jp/")
	request.Header.Set("Accept", "image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5")
	client := *cache.downloader.client
	client.CheckRedirect = func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}
	response, err := client.Do(request)
	if err != nil {
		if ctx.Err() == nil {
			markDmmDown()
		}
		return nil, false
	}
	defer response.Body.Close()
	if response.StatusCode == http.StatusForbidden ||
		response.StatusCode == http.StatusTooManyRequests {
		markDmmDownFor(15 * time.Minute)
		return nil, false
	}
	if response.StatusCode != http.StatusOK {
		return nil, true
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, nativeCoverMaxBytes+1))
	if err != nil || len(data) > nativeCoverMaxBytes {
		return nil, true
	}
	var valid bool
	data, valid = decodeDownloadedImage(data, nil)
	if len(data) <= 10000 || !valid {
		return nil, true
	}
	markDmmUp()
	return data, true
}

// prefix template 學習持久化：重開 app 後同前綴第一
// 候選即中，列表唔使每張重新探測。存 template 值
// （prefix+pad）唔存 index，排序改動唔會錯位。
type dmmTemplateFile struct {
	Templates map[string]string `json:"templates"`
}

func (cache *nativeCoverCache) dmmTemplatesPath() string {
	if cache.directory == "" {
		return ""
	}
	return filepath.Join(cache.directory, "dmm-templates.json")
}

func (cache *nativeCoverCache) loadDmmTemplates() {
	path := cache.dmmTemplatesPath()
	if path == "" {
		return
	}
	body, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var file dmmTemplateFile
	if json.Unmarshal(body, &file) != nil {
		return
	}
	dmmPrefixTemplateMu.Lock()
	defer dmmPrefixTemplateMu.Unlock()
	for prefix, value := range file.Templates {
		if len(prefix) > 16 || len(dmmPrefixTemplate) >= 1024 {
			continue
		}
		for index, template := range dmmCidTemplates {
			if template.prefix+":"+strconv.Itoa(template.pad) == value {
				dmmPrefixTemplate[prefix] = index
				break
			}
		}
	}
}

func (cache *nativeCoverCache) saveDmmTemplates() {
	path := cache.dmmTemplatesPath()
	if path == "" {
		return
	}
	dmmPrefixTemplateMu.Lock()
	file := dmmTemplateFile{Templates: map[string]string{}}
	for prefix, index := range dmmPrefixTemplate {
		if index >= 0 && index < len(dmmCidTemplates) {
			template := dmmCidTemplates[index]
			file.Templates[prefix] = template.prefix + ":" + strconv.Itoa(template.pad)
		}
	}
	dmmPrefixTemplateMu.Unlock()
	body, err := json.Marshal(file)
	if err != nil {
		return
	}
	_ = writeNativeCacheFile(path, body)
}

var javbusStillPattern = regexp.MustCompile(`:still:(\d+)$`)

// downloadOfficialCover 有碼封面同劇照官網優先：原圖
// host 係 JavDB/JavBus 先換 DMM。劇照（id 帶
// :still:<index>）按 index 換 jp-<index+1>——JS 詳情
// 探測失敗跌返 JavDB 水印劇照嗰陣，封面層再俾一次
// 機會（HEAD 預算短、host 唔通即跳過）。無碼日期型
// 番號同番號唔同製作商係唔同作品，唔估；女優頭像
// sourceId 唔係番號格式，自然跳過。
func (cache *nativeCoverCache) downloadOfficialCover(ctx context.Context, drama LibraryDrama) ([]byte, error) {
	if !isJavBusSource(canonicalProviderSource(drama.Source)) &&
		!isJavBusSource(SourceFromDramaID(drama.ID)) {
		return nil, errors.New("not javbus")
	}
	parsed, err := url.Parse(drama.Cover)
	if err != nil {
		return nil, err
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "c0.jdbstatic.com" && host != "javbus.com" &&
		!strings.HasSuffix(host, ".javbus.com") &&
		!strings.HasSuffix(host, ".jdbstatic.com") {
		return nil, errors.New("already official or unknown host")
	}
	code := strings.Split(drama.SourceID, "|")[0]
	if javbusCodePattern.FindStringSubmatch(code) == nil {
		code = drama.Remark
	}
	if javbusCodePattern.FindStringSubmatch(code) == nil {
		code = drama.Badge
	}
	suffix := "pl.jpg"
	if still := javbusStillPattern.FindStringSubmatch(drama.ID); still != nil {
		index, err := strconv.Atoi(still[1])
		if err != nil || index < 0 || index >= 40 {
			return nil, errors.New("still index")
		}
		suffix = "jp-" + strconv.Itoa(index+1) + ".jpg"
	}
	if dmmOfficialDown() {
		return nil, errors.New("official host cooling down")
	}
	candidates := dmmCoverCandidates(code)
	if len(candidates) == 0 {
		return nil, errors.New("no code")
	}
	// 第一候選（learned／靜態片商 template／最常見
	// 1 前綴）直接 GET：命中就一 request 完成，列表
	// 唔使逐張 HEAD 探測爆打 DMM。
	first := candidates[0]
	address := "https://pics.dmm.co.jp/digital/video/" + first + "/" + first + suffix
	if data, responded := cache.downloadOfficialImage(ctx, address); data != nil {
		rememberDmmTemplate(code, first)
		cache.saveDmmTemplates()
		return data, nil
	} else if !responded {
		return nil, errors.New("official host unreachable")
	}
	cid := cache.probeDmmCid(ctx, code, suffix, candidates[1:])
	if cid == "" {
		return nil, errors.New("official image not found")
	}
	address = "https://pics.dmm.co.jp/digital/video/" + cid + "/" + cid + suffix
	data, _ := cache.downloadOfficialImage(ctx, address)
	if data == nil {
		return nil, errors.New("official image download failed")
	}
	return data, nil
}

func ValidNativeCoverURL(address *url.URL) bool {
	return address != nil && (address.Scheme == "https" || address.Scheme == "http") && address.Hostname() != "" && address.User == nil
}

func (cache *nativeCoverCache) loadAddress(ctx context.Context, drama LibraryDrama, force bool) (string, error) {
	drama.Cover = cache.downloader.repairCover(drama)
	address, err := url.Parse(drama.Cover)
	if err != nil || !ValidNativeCoverURL(address) {
		return "", errors.New("海报地址无效")
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	referer := nativeCoverReferer(cache.downloader, source, drama.Cover)
	// javbus 封面快取 key 加版本：fix8 前無水印升級有機會將
	// 另一部圖寫入原封面 URL 嘅快取（TTL 30 日），bump 後舊
	// 毒快取變孤兒、重新攞圖，其餘來源 key 不變。
	keyVersion := ""
	if isJavBusSource(source) {
		// v7：fix23 封面／劇照改 avbase 官網無水印圖；
		// 舊 JavDB 水印快取作廢重新攞圖。
		keyVersion = "\x00javbus-cover-v7"
	}
	digest := sha256.Sum256([]byte(source + "\x00" + drama.Cover + "\x00" + referer + keyVersion + imageDecryptCacheTagForRules(imageDecryptsForSource(source))))
	key := hex.EncodeToString(digest[:])
	path := filepath.Join(cache.directory, key+".img")
	cache.mu.Lock()
	fallback := ""
	if entry, found := cache.entries[key]; found {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() == entry.size {
			entry.usedAt = time.Now()
			cache.entries[key] = entry
			age := time.Since(entry.updatedAt)
			if !force && age >= 0 && age < nativeCoverTTL {
				cache.mu.Unlock()
				return path, nil
			}
			if !force {
				fallback = path
			}
		} else {
			delete(cache.entries, key)
			cache.size -= entry.size
		}
	}
	call := cache.pending[key]
	if call == nil {
		if len(cache.pending) >= 256 {
			cache.mu.Unlock()
			return "", errors.New("海报正在加载，请稍后重试")
		}
		call = &nativeCoverCall{done: make(chan struct{})}
		cache.pending[key] = call
		go cache.fetch(key, drama, referer, fallback, call)
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		return "", ctx.Err()
	case <-call.done:
		return call.path, call.err
	}
}

func (cache *nativeCoverCache) fetch(key string, drama LibraryDrama, referer, fallback string, call *nativeCoverCall) {
	var data []byte
	var err error
	// Queueing for a slot must not eat the download budget: a grid
	// of covers can wait behind earlier images, and the 25s limit
	// only starts once this cover actually begins downloading.
	queueCtx, cancelQueue := context.WithTimeout(context.Background(), 90*time.Second)
	select {
	case cache.slots <- struct{}{}:
		cancelQueue()
		ctx, cancel := context.WithTimeout(withProxySource(context.Background(), drama.Source), 25*time.Second)
		// fix11 官網封面：有碼按番號構造 DMM pl.jpg 直鏈直接
		// 下載驗證（唔查詳情頁、唔 block 列表；封面本身係
		// 背景 8 路平行載入，候選命中即用，placeholder 得
		// 2732 bytes 驗大小剔走）。之前無水印查詢慢係逐張
		// fetch JavBus 詳情頁；今次係構造直鏈＋prefix
		// template 學習快取，多數第一候選即中。官網冇先
		// 跌返 JavDB/JavBus 原封面。
		if official, officialErr := cache.downloadOfficialCover(ctx, drama); officialErr == nil {
			data, err = official, nil
		} else {
			// 模組申報 imageDecrypt 傳入下載路，downloadOnce
			// 驗證檔頭之前解密；未申報原圖照舊。
			decrypt := imageDecryptForSourceURL(canonicalProviderSource(drama.Source), drama.Cover)
			data, err = cache.download(ctx, drama.Cover, referer, decrypt)
		}
		if err != nil {
			// 大圖失敗自動跌返原縮圖，唔好成張 placeholder。
			if fallbackURL := javbusCoverFallback(drama.Cover); fallbackURL != "" {
				decrypt := imageDecryptForSourceURL(canonicalProviderSource(drama.Source), fallbackURL)
				if thumb, thumbErr := cache.download(ctx, fallbackURL, referer, decrypt); thumbErr == nil {
					data, err = thumb, nil
				}
			}
		}
		cancel()
		<-cache.slots
	case <-queueCtx.Done():
		cancelQueue()
		err = queueCtx.Err()
	}
	path := filepath.Join(cache.directory, key+".img")
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if err == nil {
		err = writeNativeCacheFile(path, data)
		if err == nil {
			cache.size -= cache.entries[key].size
			now := time.Now()
			cache.entries[key] = nativeCoverEntry{size: int64(len(data)), updatedAt: now, usedAt: now}
			cache.size += int64(len(data))
			cache.prune(key)
			call.path = path
		}
	}
	if err != nil && fallback != "" {
		if _, statErr := os.Stat(fallback); statErr == nil {
			call.path, err = fallback, nil
		}
	}
	call.err = err
	delete(cache.pending, key)
	close(call.done)
	if err != nil {
		cache.downloader.recordDiagnostic(diagnosticEvent{Event: "cover_failed", Source: drama.Source, DramaID: drama.ID, Message: err.Error()})
	}
}

func (cache *nativeCoverCache) download(ctx context.Context, address, referer string, decrypt *ImageDecrypt) ([]byte, error) {
	host := ""
	if parsed, parseErr := url.Parse(address); parseErr == nil {
		host = strings.ToLower(parsed.Host)
	}
	for {
		if host == "" || cache.coverHostNormal(host) {
			return cache.downloadRoutes(ctx, address, referer, host, decrypt)
		}
		if cache.coverHostNeedsFingerprint(host) {
			if data, fpErr := cache.downloadFingerprint(ctx, address, referer, decrypt); fpErr == nil {
				return data, nil
			}
			// Fingerprint route stopped working for this host:
			// forget it (persisted) and re-probe the plain routes.
			cache.setCoverHostFingerprint(host, false)
			continue
		}
		leader, done := cache.beginCoverProbe(host)
		if leader {
			data, err := cache.downloadRoutes(ctx, address, referer, host, decrypt)
			cache.finishCoverProbe(host)
			return data, err
		}
		// Another cover from this host is probing the routes;
		// wait for its verdict, then take the proven route
		// directly instead of repeating the failing attempts.
		select {
		case <-done:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
}

// downloadRoutes runs the full route sequence for one cover and
// records which route worked for the host.
func (cache *nativeCoverCache) downloadRoutes(ctx context.Context, address, referer, host string, decrypt *ImageDecrypt) ([]byte, error) {
	// Plain attempts get a short budget and fast-fail on HTTP 400
	// (no alternate-DNS sweep): a host rejecting Go's TLS
	// fingerprint answers 400 on every plain address, and sweeping
	// them only delays the fingerprint route that works.
	fastCtx := context.WithValue(ctx, nativeCoverFastFailKey{}, true)
	attempt := func(browserHeaders bool) ([]byte, error) {
		attemptCtx, cancel := context.WithTimeout(fastCtx, 10*time.Second)
		defer cancel()
		return cache.downloadOnce(attemptCtx, address, referer, browserHeaders, decrypt)
	}
	data, err := attempt(true)
	if err == nil {
		cache.setCoverHostNormal(host)
		return data, nil
	}
	// Some CDNs (e.g. uploads.mangadex.org) answer browser-like
	// requests with an edge challenge (302 to a challenge page, or
	// 403 when Sec-Fetch metadata is present) while serving plain
	// clients normally. Retry once without the browser fingerprint
	// before giving up.
	if plain, plainErr := attempt(false); plainErr == nil {
		cache.setCoverHostNormal(host)
		return plain, nil
	}
	// Some cover CDNs answer Go HTTP/2 / pinned-edge requests with
	// HTTP 400 while plain HTTP/1.1 clients get 200 for the same URL
	// and headers. Last resort: direct HTTP/1.1, no pinned address.
	plainCtx := context.WithValue(ctx, nativeCoverPlainKey{}, true)
	plainAttemptCtx, cancelPlain := context.WithTimeout(plainCtx, 10*time.Second)
	plain, plainErr := cache.downloadOnce(plainAttemptCtx, address, referer, false, decrypt)
	cancelPlain()
	if plainErr == nil {
		cache.setCoverHostNormal(host)
		return plain, nil
	}
	// Last resort: some cover CDNs reject Go's TLS fingerprint with
	// HTTP 400 on every plain route above while browsers get 200.
	// Retry through the Chrome-fingerprint transport; remember the
	// host (persisted) so later covers go straight there, even
	// after an app restart.
	if data, fpErr := cache.downloadFingerprint(ctx, address, referer, decrypt); fpErr == nil {
		if host != "" {
			cache.setCoverHostFingerprint(host, true)
		}
		return data, nil
	}
	return nil, err
}

func (cache *nativeCoverCache) downloadFingerprint(ctx context.Context, address, referer string, decrypt *ImageDecrypt) ([]byte, error) {
	fpCtx := context.WithValue(ctx, nativeCoverFingerprintKey{}, true)
	return cache.downloadOnce(fpCtx, address, referer, true, decrypt)
}

func (cache *nativeCoverCache) coverHostNeedsFingerprint(host string) bool {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	return cache.fingerprintHosts[host]
}

func (cache *nativeCoverCache) setCoverHostFingerprint(host string, needed bool) {
	cache.mu.Lock()
	if cache.fingerprintHosts == nil {
		cache.fingerprintHosts = map[string]bool{}
	}
	changed := cache.fingerprintHosts[host] != needed
	if needed {
		cache.fingerprintHosts[host] = true
		delete(cache.normalHosts, host)
	} else {
		delete(cache.fingerprintHosts, host)
	}
	cache.mu.Unlock()
	if changed {
		cache.saveCoverHostRoutes()
	}
}

func (cache *nativeCoverCache) coverHostNormal(host string) bool {
	if host == "" {
		return false
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	return cache.normalHosts[host]
}

func (cache *nativeCoverCache) setCoverHostNormal(host string) {
	if host == "" {
		return
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if cache.normalHosts == nil {
		cache.normalHosts = map[string]bool{}
	}
	cache.normalHosts[host] = true
}

// beginCoverProbe claims route discovery for an unknown host. The
// leader runs the full route sequence; followers wait on the
// returned channel, closed by finishCoverProbe.
func (cache *nativeCoverCache) beginCoverProbe(host string) (bool, <-chan struct{}) {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if cache.probes == nil {
		cache.probes = map[string]chan struct{}{}
	}
	if done, probing := cache.probes[host]; probing {
		return false, done
	}
	done := make(chan struct{})
	cache.probes[host] = done
	return true, done
}

func (cache *nativeCoverCache) finishCoverProbe(host string) {
	cache.mu.Lock()
	done := cache.probes[host]
	delete(cache.probes, host)
	cache.mu.Unlock()
	if done != nil {
		close(done)
	}
}

// Fingerprint-host memory persists next to the cached covers so a
// host that only answers through the browser-fingerprint transport
// goes straight there after an app restart, instead of every cover
// repeating the failing plain routes once per session.
type nativeCoverHostRoutes struct {
	FingerprintHosts []string `json:"fingerprintHosts"`
}

func (cache *nativeCoverCache) coverHostRoutesPath() string {
	if cache.directory == "" {
		return ""
	}
	return filepath.Join(cache.directory, "host-routes.json")
}

func (cache *nativeCoverCache) loadCoverHostRoutes() {
	path := cache.coverHostRoutesPath()
	if path == "" {
		return
	}
	body, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var routes nativeCoverHostRoutes
	if json.Unmarshal(body, &routes) != nil {
		return
	}
	for _, host := range routes.FingerprintHosts {
		host = strings.ToLower(strings.TrimSpace(host))
		if host == "" || len(host) > 253 || strings.ContainsAny(host, " /\\") {
			continue
		}
		if len(cache.fingerprintHosts) >= 512 {
			break
		}
		cache.fingerprintHosts[host] = true
	}
}

func (cache *nativeCoverCache) saveCoverHostRoutes() {
	path := cache.coverHostRoutesPath()
	if path == "" {
		return
	}
	cache.mu.Lock()
	hosts := make([]string, 0, len(cache.fingerprintHosts))
	for host := range cache.fingerprintHosts {
		hosts = append(hosts, host)
	}
	cache.mu.Unlock()
	sort.Strings(hosts)
	body, err := json.Marshal(nativeCoverHostRoutes{FingerprintHosts: hosts})
	if err != nil {
		return
	}
	_ = writeNativeCacheFile(path, body)
}

func (cache *nativeCoverCache) downloadOnce(ctx context.Context, address, referer string, browserHeaders bool, decrypt *ImageDecrypt) ([]byte, error) {
	request, err := http.NewRequestWithContext(context.WithValue(ctx, nativeCoverNetworkKey{}, true), http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	if browserHeaders {
		request.Header.Set("User-Agent", UserAgent)
		request.Header.Set("Sec-Fetch-Mode", "no-cors")
		request.Header.Set("Sec-Fetch-Dest", "image")
	} else {
		request.Header.Set("User-Agent", "Hopeapp/1.0")
	}
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept", "image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5")
	// 模組媒體授權（同播放路徑一樣）：封面 URL 屬於申報
	// mediaAuth 的模組（如 WebDAV）時帶上授權頭，AList 嗰類
	// 要登入嘅伺服器先攞到海報；公開封面無授權模組，行為不變。
	authorizer, authHeader, authValue, err := cache.downloader.attachMediaAuthorization(request, referer)
	if err != nil {
		return nil, fmt.Errorf("获取海报凭证失败: %w", err)
	}
	// 授權頭唔跟 redirect 去第三方 host（見 redirectAuthGuard）；
	// 呢度覆寫咗 base client 嘅 CheckRedirect，唔加 guard 就連
	// X-Preview-Token 嘅跨 host 剝走都冇埋。
	guard := newRedirectAuthGuard(request.URL, authHeader, authValue)
	client := *cache.downloader.client
	client.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !ValidNativeCoverURL(request.URL) {
			return errors.New("海报重定向地址无效")
		}
		guard.apply(request)
		request.Header.Set("Referer", referer)
		return nil
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, err
	}
	if authorizer != nil && (response.StatusCode == http.StatusUnauthorized || response.StatusCode == http.StatusForbidden) {
		// 憑證過期／被拒：按播放路徑做法 reject 後重取憑證再試一次。
		_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 64<<10))
		response.Body.Close()
		authorizer.RejectMediaAuthorization(request.URL, authValue)
		_, guard.header, guard.value, err = cache.downloader.attachMediaAuthorization(request, referer)
		if err != nil {
			return nil, fmt.Errorf("获取海报凭证失败: %w", err)
		}
		response, err = client.Do(request)
		if err != nil {
			return nil, err
		}
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("海报请求失败：HTTP %d", response.StatusCode)
	}
	if response.ContentLength > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, nativeCoverMaxBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	// 先解密先驗證：加密封面檔頭唔係圖片，驗證行先會
	// 喺解密之前擋走（cover_failed 站源未返回有效海报）。
	var valid bool
	data, valid = decodeDownloadedImage(data, decrypt)
	if !valid {
		return nil, errors.New("站源未返回有效海报")
	}
	return data, nil
}

func mustHexBytes(text string) []byte {
	decoded, err := hex.DecodeString(text)
	if err != nil {
		return nil
	}
	return decoded
}

// Fixed AES keys for encrypted covers, expanded once at package load
// instead of once per cover image (key expansion is the expensive part
// when a grid of encrypted covers loads). cipher.Block is stateless, so
// sharing the blocks across concurrent decode calls is safe; the
// per-call CBC decrypter state is still created fresh each time.
type nativeCoverCBCKey struct {
	block cipher.Block
	iv    []byte
}

var nativeCoverCBCBlocks []nativeCoverCBCKey
var nativeCoverECBBlocks []cipher.Block

func init() {
	for _, pair := range [][2][]byte{
		{[]byte("f5d965df75336270"), []byte("97b60394abc2fbe1")},
		{mustHexBytes("ea19c21e85d768da4165f5964ab886b2"), mustHexBytes("f4d53ecbc273901e0d9cd7848233c702")},
	} {
		if pair[0] == nil || pair[1] == nil {
			continue
		}
		block, err := aes.NewCipher(pair[0])
		if err != nil {
			continue
		}
		nativeCoverCBCBlocks = append(nativeCoverCBCBlocks, nativeCoverCBCKey{block: block, iv: pair[1]})
	}
	for _, key := range [][]byte{[]byte("525202f9149e061d"), []byte("wPK8CxWaOwPuVzgs")} {
		block, err := aes.NewCipher(key)
		if err != nil {
			continue
		}
		nativeCoverECBBlocks = append(nativeCoverECBBlocks, block)
	}
}

// Probe size: the first 16 AES blocks (256 bytes).
const nativeCoverProbeBytes = 256

// nativeCoverProbe reports whether decrypting the first probe bytes of
// encrypted with block yields an image header (CBC with iv, or ECB when
// ecb is true). It returns true when it cannot tell (fewer than one
// block available), so the caller still runs the full decrypt.
// nativeIsCoverImage only reads the header, so a probe miss proves the
// full plaintext cannot be an image either, and a probe hit always runs
// the full decrypt as before -- behavior is unchanged.
func nativeCoverProbe(block cipher.Block, iv, encrypted []byte, ecb bool) bool {
	n := len(encrypted)
	if n > nativeCoverProbeBytes {
		n = nativeCoverProbeBytes
	}
	n -= n % aes.BlockSize
	if n <= 0 {
		return true
	}
	probe := make([]byte, n)
	if ecb {
		for offset := 0; offset < n; offset += aes.BlockSize {
			block.Decrypt(probe[offset:offset+aes.BlockSize], encrypted[offset:offset+aes.BlockSize])
		}
	} else {
		cipher.NewCBCDecrypter(block, iv).CryptBlocks(probe, encrypted[:n])
	}
	return nativeIsCoverImage(probe)
}

func nativeDecodeCover(data []byte) []byte {
	if nativeIsCoverImage(data) {
		return data
	}
	if image, ok := nativeDecodeTextCover(data); ok {
		return image
	}
	encrypted := data
	if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
	}
	if len(encrypted) > 0 {
		// Known site cover schemes: AES-CBC with a fixed key/IV pair
		// (bl911 ASCII pair, liz01 hex pair), then AES-ECB NoPadding
		// with manual PKCS7 strip (.bnc/.ceb covers from the shared
		// short-drama frontend kit, e.g. 汽水/荔枝).
		for _, pair := range nativeCoverCBCBlocks {
			if !nativeCoverProbe(pair.block, pair.iv, encrypted, false) {
				continue
			}
			plain := make([]byte, (len(encrypted)+aes.BlockSize-1)/aes.BlockSize*aes.BlockSize)
			copy(plain, encrypted)
			cipher.NewCBCDecrypter(pair.block, pair.iv).CryptBlocks(plain, plain)
			plain = plain[:len(encrypted)]
			if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
				plain = unpadded
			}
			if nativeIsCoverImage(plain) {
				return plain
			}
		}
		if len(encrypted)%aes.BlockSize == 0 {
			for _, block := range nativeCoverECBBlocks {
				if !nativeCoverProbe(block, nil, encrypted, true) {
					continue
				}
				plain := make([]byte, len(encrypted))
				for offset := 0; offset < len(encrypted); offset += aes.BlockSize {
					block.Decrypt(plain[offset:offset+aes.BlockSize], encrypted[offset:offset+aes.BlockSize])
				}
				if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
					plain = unpadded
				}
				if nativeIsCoverImage(plain) {
					return plain
				}
			}
		}
	}
	plain := append([]byte(nil), data...)
	key := []byte("2019ysapp7527")
	for index := 0; index < min(100, len(plain)); index++ {
		plain[index] ^= key[index%len(key)]
	}
	if nativeIsCoverImage(plain) {
		return plain
	}
	return data
}

func nativeDecodeTextCover(data []byte) ([]byte, bool) {
	if len(data) < 16 {
		return nil, false
	}
	for index, char := range []byte("data:") {
		if data[index]^18 != char {
			return nil, false
		}
	}
	decoded := append([]byte(nil), data...)
	for index := 0; index < min(4096, len(decoded)); index++ {
		decoded[index] ^= 18
	}
	text := string(decoded)
	comma := strings.IndexByte(text, ',')
	if comma < 0 {
		return nil, false
	}
	header := strings.ToLower(text[:comma])
	if !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") {
		return nil, false
	}
	payload := strings.Map(func(char rune) rune {
		switch char {
		case ' ', '\t', '\r', '\n':
			return -1
		}
		return char
	}, text[comma+1:])
	image, err := base64.StdEncoding.DecodeString(payload)
	if err != nil {
		image, err = base64.RawStdEncoding.DecodeString(payload)
	}
	if err != nil || !nativeIsCoverImage(image) {
		return nil, false
	}
	return image, true
}

func nativeIsCoverImage(data []byte) bool {
	if isHEICImage(data) {
		return true
	}
	if bytes.HasPrefix(data, []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}) ||
		bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) || bytes.HasPrefix(data, []byte("GIF87a")) || bytes.HasPrefix(data, []byte("GIF89a")) {
		return true
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return true
	}
	if len(data) >= 16 && string(data[4:8]) == "ftyp" {
		switch string(data[8:12]) {
		case "avif", "avis", "heic", "heix", "hevc", "hevx", "mif1":
			return true
		}
	}
	return false
}

func (cache *nativeCoverCache) prune(keep string) {
	if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
		return
	}
	keys := make([]string, 0, len(cache.entries))
	for key := range cache.entries {
		if key != keep {
			keys = append(keys, key)
		}
	}
	sort.Slice(keys, func(i, j int) bool { return cache.entries[keys[i]].usedAt.Before(cache.entries[keys[j]].usedAt) })
	for _, key := range keys {
		if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
			break
		}
		if err := os.Remove(filepath.Join(cache.directory, key+".img")); err == nil || errors.Is(err, os.ErrNotExist) {
			cache.size -= cache.entries[key].size
			delete(cache.entries, key)
		}
	}
}
