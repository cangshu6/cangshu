package core

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

type Config struct {
	dataDir         string
	cacheDir        string
	MaxPagesPerSort int
	PageSize        int
	Retries         int
	InsecureTLS     bool
}

type Downloader struct {
	rankings          rankingCache
	cfg               Config
	client            *http.Client
	comicClient       *http.Client
	reserveMu         sync.Mutex
	reserveNext       uint64
	reservations      map[uint64]func()
	providerMu        sync.Mutex
	providerHosts     map[string]string
	providersMu       sync.Mutex
	providers         map[string]Provider
	providerRevisions map[string]uint64
	moduleSettingsMu  sync.RWMutex
	moduleSettings    map[string]map[string]any
	limiter           *requestLimiter
	proxyRouter       *proxyRouter
	directOnce        sync.Once
	direct            *http.Client
	diagnostics       *diagnosticLog
}

func DefaultConfig() Config { return Config{MaxPagesPerSort: 50, PageSize: 30, Retries: 2} }

type LibraryDrama struct {
	MetadataSchema int      `json:"metadataSchema"`
	ID             string   `json:"id"`
	Source         string   `json:"source"`
	SourceID       string   `json:"sourceId"`
	Title          string   `json:"title"`
	Description    string   `json:"description"`
	Cover          string   `json:"cover"`
	Episodes       int      `json:"episodes"`
	Category       string   `json:"category"`
	VIP            *bool    `json:"vip"`
	Heat           string   `json:"heat,omitempty"`
	Views          string   `json:"views,omitempty"`
	OnlineDate     string   `json:"onlineDate,omitempty"`
	Score          string   `json:"score,omitempty"`
	Tags           []string `json:"tags,omitempty"`
	ReleaseStatus  string   `json:"releaseStatus,omitempty"`
	Badge          string   `json:"badge,omitempty"`
	// Badges 是模組在目錄/搜尋項目上申報的版本標籤（例如中文字幕、
	// 無碼流出），前端在封面左上角以小 pill 顯示；內容完全由模組
	// 決定，核心只做清洗（去空白、去重、上限）。
	Badges []string `json:"badges,omitempty"`
	// Remark 是模組在目錄項目上申報的附加文字（例如女優項目的
	// 「N 條影片 · YYYY 出道」）；前端只在需要時顯示，不影響
	// 既有封面/列表行為。
	Remark string `json:"remark,omitempty"`
	// OpenAsSearch 由模組申報：前端撳入此項目時改開搜尋頁（標題為
	// 搜尋詞），不入詳情頁。用於女優列表等「撳入即搜尋」項目。
	OpenAsSearch bool `json:"openAsSearch,omitempty"`
	// Folder 由模組申報：此項目係文件夾，前端撳入時開文件夾目錄頁
	// （經 catalogPage opts.folder 鑽入），不入詳情頁。NativeNormalize
	// 逐欄抄寫，呢欄漏咗就會成個鑽入失效，唔可以唔抄。
	Folder bool `json:"folder,omitempty"`
	// Kind 逐件內容類型（video/comic/image/novel），前端路由用；
	// video 明示時蓋過站源級 comic/novel。
	Kind string `json:"kind,omitempty"`
	// Comic 由模組申報：此項目係漫畫（單部計，非站源級）。前端
	// 詳情頁開漫畫閱讀器，下載時當漫畫任務。NativeNormalize
	// 逐欄抄寫，MergeNativeDrama 合併時沿用舊值（同 Folder 一樣）。
	Comic bool `json:"comic,omitempty"`
	// Novel 由模組申報：此項目係小說（單部計，非站源級）。前端
	// 詳情頁開小說閱讀器。NativeNormalize 逐欄抄寫，
	// MergeNativeDrama 合併時沿用舊值（同 Comic 一樣）。
	Novel bool `json:"novel,omitempty"`
	// SeriesID/SeriesTitle 由模組申報：同一系列（例如同一部劇嘅
	// 多季）共用同一 SeriesID，前端搜尋結果合併顯示。語意同
	// Drama.SeriesID。
	SeriesID    string `json:"seriesId,omitempty"`
	SeriesTitle string `json:"seriesTitle,omitempty"`
	// Images 是模組 detail() 回傳 drama.images（劇照 URL 列表）：
	// 前端詳情頁封面下橫碌顯示。NativeNormalize 逐欄抄寫，
	// 呢欄漏咗劇照永遠到唔到前端（fix6 只接咗 JS 解析同 UI，
	// Go 中間層冇轉發，真機見唔到劇照就係咁嚟）。
	Images []string `json:"images,omitempty"`
	// TrailerURL 是模組 detail() 回傳 drama.trailerUrl（公開
	// 預告片直鏈）：NativeNormalize 逐欄抄寫，漏咗預告片掣
	// 永遠唔出（同 Images 一樣嘅接線位）。
	TrailerURL string `json:"trailerUrl,omitempty"`
	// Diagnostic 是模組 detail() 回傳 drama.diagnostic（分類
	// token）：NativeNormalize 逐欄抄寫，漏咗診斷顯示永遠
	// 到唔到前端（同 TrailerURL 一樣嘅接線位）。
	Diagnostic string `json:"diagnostic,omitempty"`
	// Peers 为旧版跨源聚合搜索的合并字段（其它站源的同一部剧）。
	// 现跨源结果平铺返回、不再合并，此字段恒空，仅保留兼容旧快照。
	Peers []LibraryDrama `json:"peers,omitempty"`
	// ActorNames 是模組喺目錄／搜尋項目 cast 申報嘅演員名，只供
	// 搜尋關鍵字過濾比對（按演員名搜尋唔好誤殺），唔序列化俾
	// 前端、唔入快取：詳情頁演員顯示行 detail 嘅 cast 通路。
	ActorNames []string `json:"-"`
}

type nativeInput struct {
	SystemProxy     nativeSystemProxy       `json:"systemProxy"`
	Settings        nativeResourceSettings  `json:"settings"`
	JobIDs          []string                `json:"jobIds"`
	PlaybackSession string                  `json:"playbackSession"`
	StartMS         int64                   `json:"startMs"`
	DurationMS      int64                   `json:"durationMs"`
	Board           string                  `json:"board"`
	Entries         []nativeDownloadEpisode `json:"entries"`
	JobID           string                  `json:"jobId"`
	UploadID        string                  `json:"uploadId"`
	Command         string                  `json:"command"`
	Action          string                  `json:"action"`
	Directory       string                  `json:"directory"`
	Cache           string                  `json:"cache"`
	Downloads       string                  `json:"downloads"`
	Source          string                  `json:"source"`
	Page            int                     `json:"page"`
	Query           string                  `json:"query"`
	// TagSearch 是標籤入口搜尋：查詢詞係標籤名，結果係包含該標籤
	// 嘅作品，標題未必含標籤名，唔套關鍵字過濾。
	TagSearch      bool                      `json:"tagSearch"`
	Category       string                    `json:"category"`
	Filters        map[string]string         `json:"filters"`
	Drama          LibraryDrama              `json:"drama"`
	Chapter        Chapter                   `json:"chapter"`
	Index          int                       `json:"index"`
	Quality        int                       `json:"quality"`
	Session        string                    `json:"session"`
	Sequence       int64                     `json:"sequence"`
	Force          bool                      `json:"force"`
	Bundled        bool                      `json:"bundled"`
	Version        string                    `json:"version"`
	Since          string                    `json:"since"`
	Account        json.RawMessage           `json:"account"`
	ModuleSettings map[string]map[string]any `json:"moduleSettings"`
	Kind           string                    `json:"kind"`
	Device         string                    `json:"device"`
	File           string                    `json:"file"`
	URL            string                    `json:"url"`
	Token          string                    `json:"token"`
	// Origin 是 installModule 動作的安裝來源（store/builtin/local），
	// 由 Dart 按安裝路徑傳入，核心寫入模組目錄 sidecar。
	Origin string `json:"origin"`
	// Scope 是子软件命名空间（video/comic/...），模块物理分开存放。
	Scope string `json:"scope"`
	// ModuleKey 是帳號模組密鑰（base64，setModuleKey 動作）：解密
	// 加密派送的限制級模組檔案，空字串清除（登出）。
	ModuleKey string `json:"moduleKey"`
	// AdBlock 控制 m3u8 广告分片过滤。缺省（nil）按开启处理，
	// 与播放设置里的默认值一致。
	AdBlock *bool `json:"adBlock"`
	// Sources 是跨源聚合搜索要查的站源列表；Search 是搜索会话号。
	Sources []string `json:"sources"`
	Search  string   `json:"search"`
	// Bands/Referer 是漫畫頁圖攞圖參數（comicPage 動作）：Bands
	// 大於 1 時核心按橫帶倒序還原，Referer 為攞圖 Referer。
	Bands   int    `json:"bands"`
	Referer string `json:"referer"`
	// MacCmsSources 是伺服器管理嘅 MacCMS 站源清單（macCmsSources
	// 動作）：核心按清單動態註冊站源，唔經模組安裝。
	MacCmsSources []macCmsSourceSpec `json:"macCmsSources"`
}

type nativeCatalogResult struct {
	Items       []LibraryDrama `json:"items"`
	HasMore     bool           `json:"hasMore"`
	Page        int            `json:"page"`
	Warning     string         `json:"warning,omitempty"`
	LocalSearch bool           `json:"localSearch"`
	Fresh       bool           `json:"fresh"`
	saveError   error
}

type nativePlan struct {
	ExpiresAt       int64             `json:"expiresAt,omitempty"`
	PrefetchedBytes int64             `json:"prefetchedBytes,omitempty"`
	DanmakuID       string            `json:"danmakuId,omitempty"`
	Local           bool              `json:"local"`
	URL             string            `json:"url"`
	Headers         map[string]string `json:"headers"`
	Key             string            `json:"decryptionKey,omitempty"`
	Quality         int               `json:"quality"`
	Qualities       []int             `json:"qualities"`
	Label           string            `json:"label,omitempty"`
	QualityLabels   map[int]string    `json:"qualityLabels,omitempty"`
	Session         string            `json:"session,omitempty"`
	RouteIndex      int               `json:"routeIndex"`
	RouteCount      int               `json:"routeCount"`
	// Subtitles 已下載嘅外掛字幕（label＋本地檔路徑）：模組在
	// resolveMedia 申報 subtitles，app 解析播放嗰陣下載；前端
	// 經 SubtitleTrack.uri 載入。未申報時為空。
	Subtitles []nativeSubtitle `json:"subtitles,omitempty"`
	// Verify 非空表示这一集要先用隐藏浏览器完成验证；值是 browser:// 后面的
	// 短链地址。前端拿到后走验证，再把落地地址写回分集重新解析。
	Verify string `json:"verify,omitempty"`
}

type nativeEngine struct {
	settingsMu          sync.Mutex
	settings            nativeResourceSettings
	readMu              sync.Mutex
	reads               map[string]nativeReadRequest
	readCount           int
	work                map[string]bool
	downloads           *nativeDownloads
	downloader          *Downloader
	directory           string
	cacheDirectory      string
	defaultDownloads    string
	mu                  sync.Mutex
	catalogs            map[string][]LibraryDrama
	catalogStates       map[string]nativeCatalogState
	categoryOptions     map[string][]Category
	categoryVersions    map[string]string
	providerStates      map[string]json.RawMessage
	providerStatesSaved []byte
	recommendations     map[string]nativeRecommendationState
	catalogSaveError    error
	covers              *nativeCoverCache
	comics              *nativeComicCache
	subtitles           *nativeSubtitleCache
	stream              *nativeStreamServer
	cast                nativeCast
	playbacks           map[string]nativePlaybackChoice
	playbackMu          sync.Mutex
	playbackSequence    int64
	playbackCancel      context.CancelFunc
	sourceCatalogMu     sync.Mutex
	storeIDsMu          sync.Mutex
	storeIDs            map[string]bool
	storeIDsAt          time.Time
	sourceCatalogs      map[string]chan struct{}
	// 跨源聚合搜索的进行中会话：searchStart 建会话，searchPoll 读快照。
	searchMu sync.Mutex
	searches map[string]*nativeSearchSession
}

var nativeState struct {
	sync.Mutex
	engine *nativeEngine
}

func NativeText(value any) string {
	switch v := value.(type) {
	case string:
		return strings.TrimSpace(v)
	case map[string]any:
		for _, key := range []string{"url", "src", "cover", "image", "pic"} {
			if text := NativeText(v[key]); text != "" {
				return text
			}
		}
	case []any:
		for _, entry := range v {
			if text := NativeText(entry); text != "" {
				return text
			}
		}
	case json.Number:
		return string(v)
	case float64:
		return strconv.Itoa(int(v))
	case int:
		return strconv.Itoa(v)
	}
	return ""
}

func NativeNormalize(drama Drama) LibraryDrama {
	cover := ""
	for _, value := range []any{drama.Cover, drama.CoverURL, drama.CoverURLSnake, drama.Image, drama.ImageURL, drama.ImageURLSnake, drama.Img, drama.Pic, drama.Picture, drama.Poster, drama.Thumb, drama.Thumbnail} {
		candidate := NativeText(value)
		if strings.HasPrefix(candidate, "//") {
			candidate = "https:" + candidate
		}
		if IsProviderHTTPMediaURL(candidate) {
			cover = candidate
			break
		}
	}
	episodes := 0
	for _, value := range []any{drama.TotalEpisode, drama.TotalEpisodeSnake, drama.EpisodeCount, drama.EpisodeCountSnake, drama.ChapterCount, drama.ChapterCountSnake, drama.Total, drama.Episodes} {
		if count, _ := strconv.Atoi(NativeText(value)); count > episodes {
			episodes = count
		}
	}
	source, sourceID, splitOK := SplitProviderDramaID(drama.ID)
	if !splitOK {
		// 未註冊（冷啟動快取還原等）時 SplitProviderDramaID
		// 回空，唔好因此整唔見 sourceId：ID 前綴同申報
		// source 對得上就照拆。
		if prefix, rest, found := strings.Cut(strings.TrimSpace(drama.ID), ":"); found &&
			strings.TrimSpace(rest) != "" &&
			strings.EqualFold(strings.TrimSpace(prefix), strings.TrimSpace(drama.Source)) {
			source, sourceID = strings.TrimSpace(drama.Source), strings.TrimSpace(rest)
		}
	}
	// 模組回傳嘅 sourceId 可能帶詳情直達資訊（日本AV 列表項
	// 「番號|v:<JavDB video id>」）：drama.ID 只有番號，淨係
	// 由 ID 拆 sourceID 會將直達資訊整唔見，詳情被逼靠搜尋
	// 反查番號，搜尋撞登入牆／後備站未有新番號就「找不到这
	// 部作品」（START-690、MVG-184 實證）。sourceId 等於 ID
	// 後段、或係後段加「|」擴充時，保留模組回傳嗰個；唔符合
	// 呢個形態嘅照用 ID 後段，唔改變其他模組既有行為。
	if declared := strings.TrimSpace(drama.SourceID); declared != "" &&
		(declared == sourceID || strings.HasPrefix(declared, sourceID+"|")) {
		sourceID = declared
	}
	return LibraryDrama{MetadataSchema: 1, ID: drama.ID, Source: source, SourceID: sourceID, Title: drama.DisplayTitle(),
		Description: FirstNonEmpty(drama.Desc, drama.Intro), Cover: cover, Episodes: episodes,
		Category: nativeDramaCategory(drama), VIP: drama.VIP,
		Heat: drama.Heat, Views: drama.Views, OnlineDate: ProviderReleaseDate(drama.OnlineDate), Score: NativeDramaScore(drama.Score),
		Tags: append([]string(nil), drama.Tags...), ReleaseStatus: drama.ReleaseStatus, Badge: drama.Badge, Badges: NativeBadges(drama.Badges),
		Remark: drama.Remark, OpenAsSearch: drama.OpenAsSearch,
		Folder: drama.Folder, Kind: NormalizeContentKind(drama.Kind),
		Comic:    drama.Comic || NormalizeContentKind(drama.Kind) == "comic" || NormalizeContentKind(drama.Kind) == "image",
		Novel:    drama.Novel || NormalizeContentKind(drama.Kind) == "novel",
		SeriesID: drama.SeriesID, SeriesTitle: drama.SeriesTitle,
		ActorNames: nativeActorNames(drama.Cast),
		Images:     NativeImages(drama.Images),
		TrailerURL: NativeTrailerURL(drama.TrailerURL),
		Diagnostic: NativeDiagnostic(drama.Diagnostic)}
}

// nativeActorNames 抽 cast 嘅演員名（去空白、去重、上限 30），
// 供搜尋關鍵字過濾用。模組搜尋項目唔帶 cast 就係空，行為照舊。
func nativeActorNames(cast []CastMember) []string {
	var out []string
	seen := map[string]bool{}
	for _, member := range cast {
		name := strings.TrimSpace(member.Name)
		if name == "" || seen[name] {
			continue
		}
		seen[name] = true
		out = append(out, name)
		if len(out) >= 30 {
			break
		}
	}
	return out
}

// NativeBadges 清洗模組申報的版本標籤：去空白、去重、每項上限
// 16 字、總數上限 4。前端顯示時再自行截取頭 2 個。
func NativeBadges(badges []string) []string {
	var out []string
	seen := map[string]bool{}
	for _, badge := range badges {
		badge = strings.TrimSpace(badge)
		if badge == "" || seen[badge] {
			continue
		}
		if runes := []rune(badge); len(runes) > 16 {
			badge = string(runes[:16])
		}
		seen[badge] = true
		out = append(out, badge)
		if len(out) >= 4 {
			break
		}
	}
	return out
}

// NativeImages 清洗模組申報的劇照 URL：只留 http(s)、去重、
// 上限 60 張（一般作品 10–20 張）。
func NativeImages(images []string) []string {
	var out []string
	seen := map[string]bool{}
	for _, image := range images {
		image = strings.TrimSpace(image)
		if strings.HasPrefix(image, "//") {
			image = "https:" + image
		}
		if !IsProviderHTTPMediaURL(image) || seen[image] {
			continue
		}
		seen[image] = true
		out = append(out, image)
		if len(out) >= 60 {
			break
		}
	}
	return out
}

// NativeDiagnostic 清洗模組申報的診斷 token：只留
// [a-z0-9=;._/-] 分類字元、上限 384 字（fix20 逐域名
// 嘗試分類 attempts token 需要，仍然只係分類字元），
// 唔俾模組借診斷欄位夾帶 cookie／帳號資料去前端顯示
// 或同步。
func NativeDiagnostic(raw string) string {
	raw = strings.TrimSpace(raw)
	if len(raw) > 384 {
		raw = raw[:384]
	}
	for _, r := range raw {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' ||
			r == '=' || r == ';' || r == '.' || r == '_' ||
			r == '/' || r == '-') {
			return ""
		}
	}
	return raw
}

// NativeTrailerURL 清洗模組申報的預告片直鏈：只留 http(s)。
func NativeTrailerURL(raw string) string {
	raw = strings.TrimSpace(raw)
	if strings.HasPrefix(raw, "//") {
		raw = "https:" + raw
	}
	if !IsProviderHTTPMediaURL(raw) {
		return ""
	}
	return raw
}

func NativeDramaScore(score string) string {
	score = strings.TrimSpace(strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(score), "评分"), "分"))
	value, err := strconv.ParseFloat(score, 64)
	if err != nil || !(value > 0 && value <= 10) {
		return ""
	}
	return strconv.FormatFloat(value, 'f', 1, 64)
}

func nativeDramaCategory(drama Drama) string {
	category := FirstNonEmpty(drama.CategoryName, drama.CategoryNameSnake, drama.TypeName, drama.TypeNameSnake, drama.SortName, drama.SortNameSnake, drama.Category)
	if category != "" {
		return category
	}
	switch drama.ChannelName {
	case "真人剧", "短剧", "漫剧", "AI 剧", "AI剧", "AI 短剧", "AI 漫剧", "AI 换脸", "AI 魔改":
		return drama.ChannelName
	}
	return ""
}

func newNativeEngine(directory, cache, downloads string) (*nativeEngine, error) {
	if !filepath.IsAbs(directory) {
		return nil, errors.New("应用数据目录无效")
	}
	if !filepath.IsAbs(cache) {
		return nil, errors.New("应用缓存目录无效")
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(cache, 0700); err != nil {
		return nil, err
	}
	moveLegacyNativeCache(directory, cache)
	cfg := DefaultConfig()
	cfg.dataDir = directory
	cfg.cacheDir = cache
	router := &proxyRouter{}
	d := &Downloader{cfg: cfg, providerHosts: map[string]string{}, proxyRouter: router,
		limiter: newRequestLimiter(3, 0), diagnostics: newDiagnosticLog(directory)}
	router.record = d.recordDiagnostic
	router.scopeOf = d.moduleScopeOf
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.TLSClientConfig = &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: bundledRootCAs()}
	transport.MaxIdleConnsPerHost = 8
	transport.ResponseHeaderTimeout = 20 * time.Second
	transport.Proxy = router.proxy
	cdn := newCDNTransport(transport, newDNSResolver(transport))
	redirect := func(request *http.Request, via []*http.Request) error {
		if len(via) >= 10 {
			return errors.New("站源重定向次数过多")
		}
		if len(via) > 0 && !strings.EqualFold(request.URL.Host, via[0].URL.Host) {
			request.Header.Del("X-Preview-Token")
		}
		return nil
	}
	d.client = &http.Client{Transport: newHuangguoBrowserTransport(cdn, d), Timeout: 45 * time.Second,
		CheckRedirect: redirect}
	// Comic page images often come from slow single-origin CDNs, so they
	// get a dedicated client with longer limits than the shared 45s/20s.
	comicTransport := transport.Clone()
	comicTransport.ResponseHeaderTimeout = 30 * time.Second
	comicCDN := newCDNTransport(comicTransport, newDNSResolver(comicTransport))
	d.comicClient = &http.Client{Transport: newHuangguoBrowserTransport(comicCDN, d), Timeout: 90 * time.Second,
		CheckRedirect: redirect}
	engine := &nativeEngine{downloader: d, directory: directory, cacheDirectory: cache, defaultDownloads: nativeDefaultDownloads(directory), catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{}}
	if filepath.IsAbs(downloads) {
		engine.defaultDownloads = filepath.Clean(downloads)
	}
	d.loadModules()
	// 仓鼠：不注册任何内置/服务器源（MacCMS 默认源、日本AV 等
	// 全部停用），没导入就是空。
	engine.loadResourceSettings()
	engine.loadModuleSettings()
	d.loadRankingCache()
	engine.loadCatalogCache()
	engine.covers = newNativeCoverCache(cache, d)
	engine.comics = newNativeComicCache(cache, d)
	engine.subtitles = newNativeSubtitleCache(cache, d)
	engine.downloads = newNativeDownloads(engine)
	return engine, nil
}

func NativeRequest(raw string) (result string) {
	defer func() {
		if recover() != nil {
			result = `{"ok":false,"error":"本地核心处理失败，请重试"}`
		}
	}()
	var input nativeInput
	if len(raw) > 1<<20 || json.Unmarshal([]byte(raw), &input) != nil {
		return `{"ok":false,"error":"请求格式无效"}`
	}
	data, err := nativeDispatch(input)
	envelope := map[string]any{"ok": err == nil}
	if err != nil {
		envelope["error"] = PublicError(err).Error()
		if errors.Is(err, errNativeLocalFile) {
			envelope["code"] = "local_media"
		}
		if errors.Is(err, ErrSourceLogin) {
			envelope["code"] = "source_login"
		}
		if errors.Is(err, ErrLibraryWriteUnsupported) {
			envelope["code"] = "library_write_unsupported"
		}
		var backoff *RequestBackoff
		if errors.As(err, &backoff) {
			envelope["code"] = "source_blocked"
			envelope["retryAt"] = backoff.until
		}
	} else {
		envelope["data"] = data
	}
	body, marshalErr := json.Marshal(envelope)
	if marshalErr != nil {
		return `{"ok":false,"error":"无法读取站源返回的数据"}`
	}
	return string(body)
}

func nativeDispatch(input nativeInput) (any, error) {
	if err := nativeAuthorizeInput(input); err != nil {
		return nil, err
	}
	nativeState.Lock()
	if input.Action == "initialize" {
		if nativeState.engine == nil {
			engine, err := newNativeEngine(input.Directory, input.Cache, input.Downloads)
			if err != nil {
				nativeState.Unlock()
				return nil, err
			}
			nativeState.engine = engine
		}
		engine := nativeState.engine
		nativeState.Unlock()
		return map[string]any{"version": "0.2.17", "standalone": true, "sources": engine.sourceList()}, nil
	}
	engine := nativeState.engine
	nativeState.Unlock()
	if engine == nil {
		return nil, errors.New("应用核心尚未就绪，请重新打开应用")
	}
	duration := 60 * time.Second
	if input.Action == "moveDownloads" || input.Action == "deleteAllData" {
		duration = 10 * time.Minute
	} else if input.Action == "comicPage" {
		duration = 310 * time.Second
	} else if input.Action == "prepareModule" || input.Action == "installModule" || input.Action == "uninstallModule" || input.Action == "setModuleKey" || input.Action == "modules" || input.Action == "moduleIndex" || input.Action == "bundledIndex" {
		// 模組管理：下載＋goja 編譯＋全量重載，慢裝置（模擬器
		// ARM 轉譯）需時較長；Dart 側對應 180 秒。
		duration = 170 * time.Second
	} else if input.Action == "danmaku" {
		duration = 10 * time.Second
	} else if input.Action == "preload" {
		duration = 15 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), duration)
	defer cancel()
	if input.Action == "danmaku" || input.Action == "preload" || input.Session != "" && (input.Action == "catalog" || input.Action == "categories" || input.Action == "filters" || input.Action == "suggestions" || input.Action == "recommendations" || input.Action == "metadata") {
		work, finish, err := engine.beginRead(ctx, input)
		if err != nil {
			return nil, err
		}
		defer finish()
		ctx = work
	}
	switch input.Action {
	case "updateSystemProxy":
		return true, engine.updateSystemProxy(input.SystemProxy)
	case "resourceSettings":
		return engine.resourceSettings(), nil
	case "saveResourceSettings":
		return engine.saveResourceSettings(input.Settings)
	case "controlDownloadBatch":
		return engine.downloads.controlBatch(ctx, input.JobIDs, input.Command)
	case "preload":
		return engine.nativePreload(ctx, input)
	case "danmaku":
		return engine.nativeDanmaku(ctx, input)
	case "cancelRead":
		engine.cancelRead(input)
		return true, nil
	case "recommendations":
		return engine.nativeRecommendations(ctx, input)
	case "cachedRecommendations":
		return engine.cachedRecommendations(nativeActionSource(input), input.Category)
	case "modules":
		items, err := engine.modules(input.Scope)
		return map[string]any{"items": items}, err
	case "moduleIndex":
		return engine.moduleStore(ctx)
	case "bundledIndex":
		return map[string]any{"items": bundledIndexEntries()}, nil
	case "prepareModule":
		return engine.prepareModule(ctx, input.File, input.URL, input.Source, input.Bundled, input.Scope)
	case "installModule":
		result, err := engine.installModule(input.Token, input.Origin, input.Scope)
		if err == nil {
			// 模組裝完／更新完，清走該站源嘅目錄快取，等新版唔會
			// 繼承舊版合併返嚟嘅集數／徽章（見 clearSourceCatalogCache）。
			if id, ok := result["source"].(string); ok {
				engine.clearSourceCatalogCache(id)
			}
		}
		return result, err
	case "uninstallModule":
		result, err := engine.uninstallModule(input.Source, input.Scope)
		if err == nil {
			engine.clearSourceCatalogCache(input.Source)
		}
		return result, err
	case "setModuleKey":
		if err := setModuleKey(input.ModuleKey); err != nil {
			return nil, err
		}
		// 密鑰到手（或清除）後重載模組：加密模組即時可用/停用。
		// 回傳最新站源清單俾 Dart 同步（冷啟動 initialize 時密鑰
		// 未到，加密模組未註冊；冇呢份清單 Dart 會成個 session
		// 用舊清單，加密模組顯示成未註冊）。
		engine.downloader.loadModules()
		// loadModules 尾段會註銷目錄已刪嘅模組；MacCMS 動態站源
		// 唔係模組、唔入 loadedModules，但遷移期舊目錄未刪走時
		// 動態註冊會被 taken 檢查跳過，之後目錄刪咗又會俾尾段
		// 註銷，成個 session 冇咗啲源。重載後重新註冊一次
		// （Replace 冪等），保證影視庫站源齊全。
		return map[string]any{"ok": true, "sources": engine.sourceList()}, nil
	case "sourceDevices":
		return engine.sourceDevices(ctx, nativeActionSource(input), input.Command == "register")
	case "sourceAccount":
		return engine.sourceAccount(ctx, nativeActionSource(input), input.Command, input.Account)
	case "authQr":
		return engine.authQr(ctx, nativeActionSource(input))
	case "authQrPoll":
		return engine.authQrPoll(ctx, nativeActionSource(input), input.Token)
	case "authQrCancel":
		return engine.authQrCancel(ctx, nativeActionSource(input), input.Token)
	case "libraryItems":
		return engine.libraryItems(ctx, input)
	case "libraryWrite":
		return engine.libraryWrite(ctx, input)
	case "detailAction":
		return engine.detailAction(ctx, input)
	case "relatedVersions":
		return engine.relatedVersions(ctx, input)
	case "moduleSettings":
		return map[string]any{"ok": true}, engine.syncModuleSettings(input.ModuleSettings)
	case "macCmsSources":
		// 仓鼠：服务器下发源已停用，忽略清单，不注册任何源。
		return map[string]any{"ok": true, "sources": engine.sourceList()}, nil
	case "webViewBridge":
		return engine.setWebViewBridge(input.Index, input.URL, input.Source, input.Token, input.Device), nil
	case "sourceChallengeUrl":
		return map[string]any{"url": engine.sourceChallengeURL(input.Source)}, nil
	case "rankingBoards":
		boards := []RankingBoard{}
		for _, board := range allRankingBoards() {
			if nativeSourceAvailable(board.Source) {
				boards = append(boards, board)
			}
		}
		return map[string]any{"items": boards}, nil
	case "rankings":
		return engine.nativeRanking(ctx, input)
	case "suggestions":
		items, err := engine.suggestions(ctx, nativeActionSource(input), input.Query)
		return map[string]any{"items": items}, err
	case "downloadDirectory":
		engine.downloads.mu.Lock()
		root := engine.downloads.root
		engine.downloads.mu.Unlock()
		return map[string]string{"directory": root}, nil
	case "storage":
		return engine.storage()
	case "cache":
		return map[string]int64{"bytes": engine.cacheBytes()}, nil
	case "clearCache":
		return true, engine.clearCache()
	case "deleteAllData":
		leftover, err := engine.deleteAllData()
		return map[string]any{"leftover": leftover}, err
	case "moveDownloads":
		leftover, reason, err := engine.moveDownloads(ctx, input.Directory)
		return map[string]string{"leftover": leftover, "leftoverReason": reason}, err
	case "workLease":
		count, err := engine.workLease(input.JobID, input.Command)
		return map[string]int{"count": count}, err
	case "downloads":
		return engine.downloads.snapshotSince(input.Since)
	case "enqueueDownloads":
		added, err := engine.downloads.enqueueContext(ctx, input)
		return map[string]int{"added": added}, err
	case "exportComicCBZ":
		return engine.downloads.exportComicCBZ(input.JobID)
	case "startWebDAVUpload":
		id, err := engine.downloads.startWebDAVUpload(input.JobID)
		return map[string]any{"uploadId": id}, err
	case "webdavUploadStatus":
		return engine.downloads.webdavUploadStatus(input.UploadID)
	case "cancelWebDAVUpload":
		return true, engine.downloads.cancelWebDAVUpload(input.UploadID)
	case "controlDownloads":
		return true, engine.downloads.control(input.JobID, input.Command)
	case "beginConversion":
		return engine.downloads.beginConversion(input.JobID)
	case "finishConversion":
		return true, engine.downloads.finishConversion(input.JobID, input.Command)
	case "localPlayback":
		plan, _, err := engine.downloads.localPlan(input.Drama.ID, input.Index)
		return plan, err
	case "catalog":
		return engine.nativeCatalog(ctx, input)
	// 跨源聚合搜索：searchStart 建会话并并发查各源，searchPoll 读增量快照，
	// searchCancel 取消。三个动作都不走 beginRead 的会话取消通道——start 的
	// 后台工作用自己的 ctx，poll 只是平价快照，绝不能把 start 的工作取消掉。
	case "searchStart":
		return engine.nativeSearchStart(input)
	case "searchPoll":
		return engine.nativeSearchPoll(input)
	case "searchCancel":
		engine.nativeSearchCancel(input.Search)
		return true, nil
	case "cached":
		if !ValidNativeCategory(canonicalProviderSource(input.Source), input.Category) {
			return nil, errors.New("内容分类无效")
		}
		return engine.nativeCached(nativeCatalogKey(input.Source, input.Category)), nil
	case "categories":
		items, err := engine.nativeCategories(ctx, input.Source, input.Force)
		return map[string]any{"items": items}, err
	case "filters":
		items, err := engine.nativeFilters(ctx, input)
		return map[string]any{"items": items}, err
	case "cover":
		return engine.loadCover(ctx, input.Drama, input.Force)
	case "prepareCover":
		return engine.prepareCover(ctx, input.Drama)
	case "detail":
		return engine.nativeDetail(ctx, input.Drama)
	case "comicPages":
		return engine.nativeComicPages(ctx, input)
	case "novelText":
		return engine.nativeNovelText(ctx, input)
	case "downloadEpubFile":
		return engine.nativeDownloadEpubFile(ctx, input)
	case "comicPage":
		return engine.nativeComicPage(ctx, input)
	case "seasons":
		return engine.nativeSeasons(ctx, input.Drama)
	case "metadata":
		return engine.nativeMetadata(ctx, input.Drama)
	case "followCheck":
		return engine.nativeFollowCheck(ctx, input.Drama)
	case "resolve", "fallback":
		playback, finish, err := engine.nativeBeginPlayback(ctx, input.Sequence)
		if err != nil {
			return nil, err
		}
		defer finish()
		if input.Action == "fallback" {
			return engine.nativeNextPlayback(playback, input.Session)
		}
		return engine.nativeResolve(playback, input)
	case "cancelPlayback":
		engine.nativeCancelPlayback(input.Sequence)
		return true, nil
	case "release":
		engine.nativeReleasePlayback(input.Session)
		return true, nil
	case "cast":
		return engine.nativeCast(ctx, input)
	case "checkUpdate":
		return engine.checkUpdate(ctx, input.Version)
	default:
		return nil, errors.New("不支持的应用操作")
	}
}

func (engine *nativeEngine) nativeCatalog(ctx context.Context, input nativeInput) (nativeCatalogResult, error) {
	source := canonicalProviderSource(input.Source)
	if !registeredProviderSource(source) {
		return nativeCatalogResult{}, errors.New("请选择有效站源")
	}
	category := strings.TrimSpace(input.Category)
	if !ValidNativeCategory(source, category) {
		return nativeCatalogResult{}, errors.New("内容分类无效")
	}
	filters := nativeCleanFilters(input.Filters)
	// 篩選功能只支援商店/內置模組：本機側載模組唔傳篩選選擇俾
	// 模組。但 folder 係文件夾導航鍵（唔係用戶篩選選擇），要
	// 保留——否則本地側載測試文件夾鑽入會靜默跌回根目錄。
	// 用戶真係揀咗篩選而呢度唔容許（例如前端同核心對 origin
	// 認知唔一致、或者舊選擇殘留）：回錯提示，唔好靜默出無
	// 篩選結果冒充已篩選。
	if !engine.moduleFiltersAllowed(ctx, source) {
		if nativeHasFilterPicks(filters) {
			return nativeCatalogResult{}, errFiltersUnsupported
		}
		filters = nativeKeepFolderFilter(filters)
	}
	cacheKey := nativeCatalogKey(source, category)
	if len(filters) > 0 {
		cacheKey += "|f:" + nativeFilterKeySuffix(filters)
	}
	if err := ctx.Err(); err != nil {
		return nativeCatalogResult{}, err
	}
	page := max(1, input.Page)
	query := strings.TrimSpace(input.Query)
	if query == "" {
		// 重試保存失敗唔好阻住載入：以前保存失敗就直接回快取，
		// 空快取嗰陣回空結果加保存錯誤，永遠唔會上網攞，成頁
		// 「暫時無法加載」。重試完照行正常流程（fresh 快取或
		// 重新攞），攞到新目錄保存嗰陣會淘汰舊快取修返入上限。
		_, _ = engine.retryCatalogSave()
	}
	if query == "" && page == 1 && !input.Force {
		if cached := engine.nativeCached(cacheKey); cached.Fresh {
			return cached, nil
		}
	}
	d := engine.downloader
	result := nativeCatalogResult{Items: []LibraryDrama{}, Page: page}
	registered, hasProvider := d.provider(source)
	// 用戶揀咗篩選但 provider 唔收選擇：回錯提示，唔好靜默跌回
	// 無篩選搜尋／目錄冒充已篩選（以前三條分支都係咁跌）。
	if hasProvider && nativeHasFilterPicks(filters) &&
		!nativeProviderSupportsFilters(registered, query != "") {
		return result, errFiltersUnsupported
	}
	if searcher, ok := providerAs[WarningSearcher](registered); ok && query != "" {
		var items []Drama
		var more bool
		var warning string
		var err error
		// A filtered search is a different query from the unfiltered one:
		// the module is asked with the picks. Providers without the
		// filtered capability never reach here with picks: the guard
		// above returns errFiltersUnsupported instead of silently
		// falling back to the plain search.
		if len(filters) > 0 {
			if filtered, ok := registered.(FilteredWarningSearcher); ok {
				items, more, warning, err = filtered.SearchWithWarningFiltered(
					ctx,
					page,
					query,
					filters,
				)
			} else {
				items, more, warning, err = searcher.SearchWithWarning(
					ctx,
					page,
					query,
				)
			}
		} else {
			items, more, warning, err = searcher.SearchWithWarning(
				ctx,
				page,
				query,
			)
		}
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.Items = engine.nativeMaybeFilterSearchKeywords(result.Items, query, input.TagSearch)
		result.Warning, result.HasMore = warning, more
		return result, nil
	}
	if searcher, ok := providerAs[Searcher](registered); ok && query != "" {
		var items []Drama
		var more bool
		var err error
		if len(filters) > 0 {
			if filtered, ok := registered.(FilteredSearcher); ok {
				items, more, err = filtered.SearchFiltered(
					ctx,
					page,
					query,
					filters,
				)
			} else {
				items, more, err = searcher.Search(ctx, page, query)
			}
		} else {
			items, more, err = searcher.Search(ctx, page, query)
		}
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.Items = engine.nativeMaybeFilterSearchKeywords(result.Items, query, input.TagSearch)
		result.HasMore = more
		return result, nil
	}
	if query != "" {
		engine.mu.Lock()
		items := append([]LibraryDrama{}, engine.catalogs[source]...)
		engine.mu.Unlock()
		tokens := nativeSearchKeywordTokens(query)
		for _, item := range items {
			text := NativeSearchText(nativeZhCanonical(item.Title + " " + item.Description + " " + item.Remark + " " + item.Badge + " " + strings.Join(item.Tags, " ") + " " + item.Category + " " + strings.Join(item.ActorNames, " ")))
			matches := true
			for _, token := range tokens {
				matches = matches && strings.Contains(text, token)
			}
			if matches {
				result.Items = append(result.Items, item)
			}
		}
		result.LocalSearch = true
		return result, nil
	}
	unlock, lockErr := engine.lockSourceCatalog(ctx, source)
	if lockErr != nil {
		return nativeCatalogResult{}, lockErr
	}
	defer unlock()
	if err := ctx.Err(); err != nil {
		return result, err
	}
	var items []Drama
	var err error
	if !hasProvider {
		return result, errors.New("请选择有效站源")
	}
	descriptor := registered.Descriptor()
	allowEmptyCatalog := descriptor.AllowEmptyCatalog
	if descriptor.ContinuousFeed {
		engine.mu.Lock()
		known := make(map[string]bool, len(engine.catalogs[cacheKey]))
		for _, drama := range engine.catalogs[cacheKey] {
			known[drama.ID] = true
		}
		engine.mu.Unlock()
		ctx = context.WithValue(ctx, LibraryKnownKey{}, known)
		if page > 1 {
			ctx = context.WithValue(ctx, LibraryMoreKey{}, true)
		}
	}
	if len(filters) > 0 {
		if filtered, ok := registered.(FilteredCataloger); ok {
			items, result.HasMore, err = filtered.CatalogPageFiltered(ctx, page, category, filters)
		} else {
			items, result.HasMore, err = registered.CatalogPage(ctx, page, category)
		}
	} else {
		items, result.HasMore, err = registered.CatalogPage(ctx, page, category)
	}
	if err != nil && len(items) == 0 {
		return result, err
	}
	// A filtered query can legitimately match nothing (e.g. Iceland + 1980
	// on fourkvm); that is an empty page, not a broken source. Only an
	// unfiltered empty first page is treated as "source returned nothing".
	if len(items) == 0 && page == 1 && !allowEmptyCatalog && len(filters) == 0 {
		return result, errors.New("站源暂未返回剧集，请稍后刷新")
	}
	if err != nil {
		result.Warning = PublicError(err).Error()
	}
	seen := map[string]bool{}
	for _, drama := range items {
		if drama.ID == "" || seen[drama.ID] {
			continue
		}
		seen[drama.ID] = true
		result.Items = append(result.Items, NativeNormalize(drama))
	}
	engine.saveCatalogCache(cacheKey, &result)
	return result, nil
}

func (engine *nativeEngine) nativeDetail(ctx context.Context, drama LibraryDrama) (any, error) {
	source, sourceID, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效，请刷新剧库")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	// 列表項 SourceID 可能帶詳情直達資訊（日本AV 番號|v:<JavDB
	// video id>），drama.ID 只有番號。優先用 SourceID 傳入
	// provider，唔好靠搜尋反查（搜尋間歇登入牆會令列表出到嘅
	// 作品入唔到詳情，TKSK-005 實證）。來源唔符就唔用，
	// 避免跨源誤傳。
	if drama.SourceID != "" &&
		(drama.Source == "" || canonicalProviderSource(drama.Source) == source) {
		sourceID = drama.SourceID
	}
	raw, chapters, err := p.Detail(ctx, sourceID)
	if err != nil {
		return nil, err
	}
	// MetadataOnly 源（例如 JavBus 日本AV）只做資料展示、唔提供
	// 播放，detail 本來就冇分集；唔可以當「冇可播放分集」擋走，
	// 否則列表入到、詳情永遠載入失敗。一般播放源維持原守衛。
	if len(chapters) == 0 && !p.Descriptor().MetadataOnly {
		return nil, errors.New("该剧暂时没有可播放的分集")
	}
	if chapters == nil {
		chapters = []Chapter{}
	}
	if raw.ID == drama.ID {
		drama = MergeNativeDrama(drama, NativeNormalize(raw))
	}
	drama.Source, drama.SourceID, drama.Episodes = source, sourceID, len(chapters)
	if p.Descriptor().KeepDetailEpisodes {
		drama.Episodes = max(drama.Episodes, NativeNormalize(raw).Episodes)
	}
	warning := ""
	if err := engine.saveDetailMetadata(drama); err != nil {
		warning = err.Error()
	}
	cast := make([]CastMember, 0, len(raw.Cast))
	for _, member := range raw.Cast {
		member.Name = strings.TrimSpace(member.Name)
		member.Avatar = strings.TrimSpace(member.Avatar)
		member.Role = strings.TrimSpace(member.Role)
		member.Actor = strings.TrimSpace(member.Actor)
		if member.Name == "" {
			continue
		}
		cast = append(cast, member)
		if len(cast) >= 30 {
			break
		}
	}
	return map[string]any{"drama": drama, "chapters": chapters, "warning": warning, "cast": cast}, nil
}

func (engine *nativeEngine) nativeResolve(ctx context.Context, input nativeInput) (nativePlan, error) {
	if _, _, valid := SplitProviderDramaID(input.Drama.ID); !valid {
		return nativePlan{}, errors.New("剧集信息无效")
	}
	if !input.Force && engine.downloads != nil {
		if plan, found, err := engine.downloads.localPlan(input.Drama.ID, input.Index); found || err != nil {
			return plan, err
		}
	}
	task := Task{DramaID: input.Drama.ID, DramaTitle: input.Drama.Title, Chapter: input.Chapter, Index: input.Index}
	// 憑證已過期（模組回舊解析結果／有效期太短）：自動重新解析
	// 一次，主播放同預載共用；第二次仲過期先報錯。
	for attempt := 0; ; attempt++ {
		media, err := engine.downloader.resolveProviderMedia(ctx, task)
		if err != nil {
			// 需要浏览器验证时不算失败：把短链地址回给前端，由它走完验证再重新解析。
			var verify BrowserVerifyError
			if errors.As(err, &verify) {
				return nativePlan{Verify: verify.Address}, nil
			}
			return nativePlan{}, err
		}
		choice := nativePlaybackChoices(media, input.Quality)
		if input.AdBlock != nil {
			choice.adBlock = *input.AdBlock
		}
		choice.source = SourceFromDramaID(task.DramaID)
		if p, ok := engine.downloader.provider(choice.source); ok {
			if danmaku, ok := providerAs[DanmakuProvider](p); ok {
				if series, video, valid := danmaku.DanmakuIDs(task); valid {
					choice.danmakuSource, choice.danmakuSeries, choice.danmakuVideo = p.Descriptor().ID, series, video
				}
			}
		}
		plan, err := engine.nativeOpenPlayback(ctx, choice)
		if errors.Is(err, errPlaybackCredentialExpired) && attempt == 0 {
			continue
		}
		return plan, err
	}
}
