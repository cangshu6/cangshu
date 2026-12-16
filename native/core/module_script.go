package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/url"
	"reflect"
	"sync"
	"time"

	"github.com/dop251/goja"
)

const (
	moduleInstanceLimit = 4
	moduleCallTimeout   = 60 * time.Second
	moduleQuickTimeout  = 5 * time.Second
)

var moduleInvoker = goja.MustCompile("module-invoker", `(function(exports) {
	return function(name, encoded) {
		var target = exports[name];
		if (typeof target !== "function") throw new Error("模块未导出函数 " + name);
		var result = target.apply(exports, JSON.parse(encoded));
		if (result instanceof Promise) throw new Error("模块函数 " + name + " 不能是异步函数");
		return JSON.stringify(result === undefined ? null : result);
	};
})`, true)

type jsProvider struct {
	module    *jsModule
	host      Host
	exclusive chan struct{}
	slots     chan struct{}
	idle      chan *jsInstance
	cacheMu   sync.Mutex
	cache     map[string]moduleCacheEntry
}

type jsInstance struct {
	vm        *goja.Runtime
	invoke    goja.Callable
	ctx       context.Context
	exclusive bool
}

type jsFetchRequest struct {
	Method          string            `json:"method"`
	URL             string            `json:"url"`
	Headers         map[string]string `json:"headers"`
	Body            goja.Value        `json:"body"`
	Binary          bool              `json:"binary"`
	TimeoutMS       int64             `json:"timeoutMs"`
	Limit           int64             `json:"limit"`
	FollowRedirects bool              `json:"followRedirects"`
	AnyStatus       bool              `json:"anyStatus"`
	AcceptStatus    []int             `json:"acceptStatus"`
	Ticket          uint64            `json:"ticket"`
	Background      bool              `json:"background"`
	Direct          bool              `json:"direct"`
}

type jsFetchResponse struct {
	Status    int                 `json:"status"`
	Headers   map[string][]string `json:"headers"`
	Body      any                 `json:"body"`
	Blocked   bool                `json:"blocked"`
	Oversized bool                `json:"oversized"`
}

type jsDramaPage struct {
	Items   []Drama `json:"items"`
	HasMore bool    `json:"hasMore"`
	Warning string  `json:"warning"`
}

type jsDetail struct {
	Drama    Drama     `json:"drama"`
	Chapters []Chapter `json:"chapters"`
}

type jsComicPages struct {
	Pages []ComicPage `json:"pages"`
}

type jsNovelChapter struct {
	Title      string   `json:"title"`
	Paragraphs []string `json:"paragraphs"`
	NextID     string   `json:"nextId,omitempty"`
	PrevID     string   `json:"prevId,omitempty"`
}

type jsTextRequest struct {
	URL       string   `json:"url"`
	Referer   string   `json:"referer"`
	UserAgent string   `json:"userAgent"`
	Cookie    string   `json:"cookie"`
	NoCache   bool     `json:"noCache"`
	Body      string   `json:"body"`
	Mirrors   []string `json:"mirrors"`
}

type jsTextResponse struct {
	Body string `json:"body"`
	URL  string `json:"url"`
}

type jsPlaylistRequest struct {
	URL         string         `json:"url"`
	Referer     string         `json:"referer"`
	Credentials *jsCredentials `json:"credentials"`
}

type jsPlaylist struct {
	Playlist   string `json:"playlist"`
	URL        string `json:"url"`
	DurationMS int64  `json:"durationMs"`
}

type jsURL struct {
	Scheme   string `json:"scheme"`
	Host     string `json:"host"`
	Hostname string `json:"hostname"`
	Port     string `json:"port"`
	Path     string `json:"path"`
	Query    string `json:"query"`
	Fragment string `json:"fragment"`
	UserInfo bool   `json:"userInfo"`
	Href     string `json:"href"`
}

type jsCredentials struct {
	Cookie    string `json:"cookie"`
	Origin    string `json:"origin"`
	Referer   string `json:"referer"`
	UserAgent string `json:"userAgent"`
	ExpiresMS int64  `json:"expiresMs"`

	OmitFetchMetadata bool `json:"omitFetchMetadata"`
}

type jsMedia struct {
	Credentials *jsCredentials `json:"credentials"`
	URL         string         `json:"url"`
	Referer     string         `json:"referer"`
	Playlist    string         `json:"playlist"`
	HLSKey      []byte         `json:"hlsKey"`
	CENCKey     []byte         `json:"cencKey"`
	Quality     int            `json:"quality"`
	Label       string         `json:"label"`
	DurationMS  int64          `json:"durationMs"`
	Variants    []jsMedia      `json:"variants"`
	// Subtitles 外掛字幕契約：模組在 resolveMedia 回傳
	// subtitles: [{label, url}]，label 係顯示名（例如「中文」、
	// 「English」，同一集內唔好重複），url 係字幕檔地址
	//（http/https，唔帶 userinfo）。只接受 .srt／.ass，其他
	// 格式 app 會跳過。授權由模組 mediaAuthorization 提供
	//（URL 命中 mediaAuthPaths 時），唔寫入 URL。
	Subtitles []MediaSubtitle `json:"subtitles"`
}

func (media jsMedia) providerMedia() ProviderMedia {
	converted := ProviderMedia{URL: media.URL, Referer: media.Referer, Playlist: media.Playlist, Quality: media.Quality, Label: media.Label,
		HLSKey: media.HLSKey, CENCKey: media.CENCKey, Duration: time.Duration(media.DurationMS) * time.Millisecond,
		Subtitles: append([]MediaSubtitle(nil), media.Subtitles...)}
	if credentials := media.Credentials; credentials != nil {
		converted.Credentials = &MediaCredentials{Cookie: credentials.Cookie, Origin: credentials.Origin,
			Referer: credentials.Referer, UserAgent: credentials.UserAgent, OmitFetchMetadata: credentials.OmitFetchMetadata}
		if credentials.ExpiresMS > 0 {
			converted.Credentials.Expires = time.UnixMilli(credentials.ExpiresMS)
		}
	}
	for _, variant := range media.Variants {
		converted.Variants = append(converted.Variants, variant.providerMedia())
	}
	return converted
}

func moduleMedia(media ProviderMedia) jsMedia {
	converted := jsMedia{URL: media.URL, Referer: media.Referer, Playlist: media.Playlist, Quality: media.Quality, Label: media.Label,
		HLSKey: media.HLSKey, CENCKey: media.CENCKey, DurationMS: media.Duration.Milliseconds(),
		Subtitles: append([]MediaSubtitle(nil), media.Subtitles...)}
	if credentials := media.Credentials; credentials != nil {
		converted.Credentials = &jsCredentials{Cookie: credentials.Cookie, Origin: credentials.Origin,
			Referer: credentials.Referer, UserAgent: credentials.UserAgent, OmitFetchMetadata: credentials.OmitFetchMetadata}
		if !credentials.Expires.IsZero() {
			converted.Credentials.ExpiresMS = credentials.Expires.UnixMilli()
		}
	}
	for _, variant := range media.Variants {
		converted.Variants = append(converted.Variants, moduleMedia(variant))
	}
	return converted
}

func (module *jsModule) provider(host Host) Provider {
	p := &jsProvider{module: module, host: host, exclusive: make(chan struct{}, 1), cache: map[string]moduleCacheEntry{},
		slots: make(chan struct{}, moduleInstanceLimit), idle: make(chan *jsInstance, moduleInstanceLimit)}
	module.active.Store(p)
	return p
}

func (module *jsModule) validCategory(category string) bool {
	p := module.active.Load()
	if p == nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), moduleQuickTimeout)
	defer cancel()
	var valid bool
	return p.call(ctx, "validCategory", &valid, category) == nil && valid
}

func (p *jsProvider) Descriptor() SourceDescriptor { return p.module.descriptor() }

func (p *jsProvider) ProvidesCapability(capability reflect.Type) bool {
	return p.module.capabilities[capability]
}

func (p *jsProvider) Categories(ctx context.Context, force bool) ([]Category, error) {
	var raw json.RawMessage
	if err := p.call(ctx, "categories", &raw, force); err != nil {
		return nil, err
	}
	var categories []Category
	if json.Unmarshal(raw, &categories) == nil {
		return normalizeCategories(categories), nil
	}
	var partial struct {
		Items      []Category `json:"items"`
		Incomplete bool       `json:"incomplete"`
	}
	if err := json.Unmarshal(raw, &partial); err != nil {
		return nil, err
	}
	if partial.Incomplete {
		return normalizeCategories(partial.Items), ErrCategoriesIncomplete
	}
	return normalizeCategories(partial.Items), nil
}

func (p *jsProvider) CatalogPage(ctx context.Context, page int, category string) ([]Drama, bool, error) {
	var result jsDramaPage
	if err := p.call(ctx, "catalogPage", &result, page, category); err != nil {
		return nil, false, err
	}
	if result.Warning != "" {
		return result.Items, result.HasMore, errors.New(result.Warning)
	}
	return result.Items, result.HasMore, nil
}

// CatalogPageFiltered passes the user's filter picks ({groupId: optionId})
// to the module's catalogPage as a third argument. With no picks it is
// exactly CatalogPage, so modules without filter support are unaffected.
func (p *jsProvider) CatalogPageFiltered(ctx context.Context, page int, category string, filters map[string]string) ([]Drama, bool, error) {
	if len(filters) == 0 {
		return p.CatalogPage(ctx, page, category)
	}
	var result jsDramaPage
	if err := p.call(ctx, "catalogPage", &result, page, category, filters); err != nil {
		return nil, false, err
	}
	if result.Warning != "" {
		return result.Items, result.HasMore, errors.New(result.Warning)
	}
	return result.Items, result.HasMore, nil
}

// Filters asks the module for its filter groups for a category. A module
// that does not export filters, or fails while computing them, simply has
// no filter groups; existing flows are never broken by this call.
func (p *jsProvider) Filters(ctx context.Context, category string) ([]FilterGroup, error) {
	var groups []FilterGroup
	if err := p.call(ctx, "filters", &groups, category); err != nil {
		return nil, nil
	}
	return groups, nil
}

func (p *jsProvider) Search(ctx context.Context, page int, query string) ([]Drama, bool, error) {
	items, more, _, err := p.SearchWithWarning(ctx, page, query)
	return items, more, err
}

func (p *jsProvider) SearchWithWarning(ctx context.Context, page int, query string) ([]Drama, bool, string, error) {
	var result jsDramaPage
	err := p.call(ctx, "search", &result, page, query)
	return result.Items, result.HasMore, result.Warning, err
}

// SearchFiltered passes the user's filter picks ({groupId: optionId})
// to the module's search as a third argument. With no picks it is exactly
// Search, so modules without filter support are unaffected.
func (p *jsProvider) SearchFiltered(ctx context.Context, page int, query string, filters map[string]string) ([]Drama, bool, error) {
	items, more, _, err := p.SearchWithWarningFiltered(ctx, page, query, filters)
	return items, more, err
}

// SearchWithWarningFiltered passes the user's filter picks to the
// module's search as a third argument. With no picks it is exactly
// SearchWithWarning.
func (p *jsProvider) SearchWithWarningFiltered(ctx context.Context, page int, query string, filters map[string]string) ([]Drama, bool, string, error) {
	if len(filters) == 0 {
		return p.SearchWithWarning(ctx, page, query)
	}
	var result jsDramaPage
	err := p.call(ctx, "search", &result, page, query, filters)
	return result.Items, result.HasMore, result.Warning, err
}

func (p *jsProvider) Detail(ctx context.Context, sourceID string) (Drama, []Chapter, error) {
	var result jsDetail
	err := p.call(ctx, "detail", &result, sourceID)
	return result.Drama, result.Chapters, err
}

func (p *jsProvider) Account(ctx context.Context, command string, payload json.RawMessage) (any, error) {
	var result any
	return result, p.call(ctx, "account", &result, command, payload)
}

// AuthQr 直接調模組頂層 export authQr()，取掃碼登入二維碼：
// 回 {image: "data:image/png;base64,...", token, expiresInSec, hint?}。
func (p *jsProvider) AuthQr(ctx context.Context) (map[string]any, error) {
	var result map[string]any
	if err := p.call(ctx, "authQr", &result); err != nil {
		return nil, err
	}
	return result, nil
}

// AuthQrPoll 直接調模組頂層 export authQrPoll(token)，回
// {status: "pending"|"scanned"|"confirmed"|"expired"|"error",
// cookies?: [{name, value, domain, path}], account?: {name?},
// message?}。
func (p *jsProvider) AuthQrPoll(
	ctx context.Context,
	token string,
) (map[string]any, error) {
	var result map[string]any
	if err := p.call(ctx, "authQrPoll", &result, token); err != nil {
		return nil, err
	}
	return result, nil
}

// AuthQrCancel 直接調模組頂層 export authQrCancel(token)。
// 模組未導出此函數（可選）時回錯，由上層吞掉。
func (p *jsProvider) AuthQrCancel(ctx context.Context, token string) error {
	var result any
	return p.call(ctx, "authQrCancel", &result, token)
}

func (p *jsProvider) ResolveMedia(ctx context.Context, task Task) (ProviderMedia, error) {
	var media jsMedia
	if err := p.call(ctx, "resolveMedia", &media, task); err != nil {
		return ProviderMedia{}, err
	}
	return media.providerMedia(), nil
}

func (p *jsProvider) ComicPages(ctx context.Context, task Task) ([]ComicPage, error) {
	var result jsComicPages
	if err := p.call(ctx, "comicPages", &result, task); err != nil {
		return nil, err
	}
	return result.Pages, nil
}

// novelChapterMaxBytes 是單章正文的總上限（512KB，按段落文字
// 的 byte 數計）：超出就丟棄後面的段落，至少保留第一段。
const novelChapterMaxBytes = 512 << 10

func (p *jsProvider) NovelText(ctx context.Context, task Task) (NovelChapter, error) {
	var result jsNovelChapter
	if err := p.call(ctx, "novelText", &result, task); err != nil {
		return NovelChapter{}, err
	}
	return NovelChapter{
		Title:      result.Title,
		Paragraphs: truncateNovelParagraphs(result.Paragraphs),
		NextID:     result.NextID,
		PrevID:     result.PrevID,
	}, nil
}

// truncateNovelParagraphs 將段落總文字截到 novelChapterMaxBytes
// 以內：逐段累計 byte 數，超出上限就停（丟棄該段及之後的段
// 落），但至少保留第一段。
func truncateNovelParagraphs(paragraphs []string) []string {
	if len(paragraphs) == 0 {
		return paragraphs
	}
	total := 0
	kept := make([]string, 0, len(paragraphs))
	for index, paragraph := range paragraphs {
		total += len(paragraph)
		if index > 0 && total > novelChapterMaxBytes {
			break
		}
		kept = append(kept, paragraph)
	}
	return kept
}

func (p *jsProvider) call(ctx context.Context, function string, result any, arguments ...any) error {
	ctx, cancel := context.WithTimeout(withProxySource(ctx, p.module.manifest.ID), moduleCallTimeout)
	defer cancel()
	encoded, err := json.Marshal(arguments)
	if err != nil {
		return err
	}
	instance, err := p.acquire(ctx)
	if err != nil {
		return err
	}
	defer func() { p.idle <- instance }()
	instance.ctx = ctx
	interrupted := make(chan struct{})
	stop := context.AfterFunc(ctx, func() {
		instance.vm.Interrupt(ctx.Err())
		close(interrupted)
	})
	value, err := instance.invoke(goja.Undefined(), instance.vm.ToValue(function), instance.vm.ToValue(string(encoded)))
	if !stop() {
		<-interrupted
		instance.vm.ClearInterrupt()
	}
	if err != nil {
		return moduleError(ctx, err)
	}
	return json.Unmarshal([]byte(value.String()), result)
}

func moduleError(ctx context.Context, err error) error {
	var interrupted *goja.InterruptedError
	if errors.As(err, &interrupted) && ctx.Err() != nil {
		return ctx.Err()
	}
	var exception *goja.Exception
	if !errors.As(err, &exception) {
		return err
	}
	if cause := exception.Unwrap(); cause != nil {
		return cause
	}
	if thrown, ok := exception.Value().(*goja.Object); ok {
		if message := thrown.Get("message"); message != nil && !goja.IsUndefined(message) {
			if login := thrown.Get("loginRequired"); login != nil && login.ToBoolean() {
				return SourceLoginError(message.String())
			}
			if unsupported := thrown.Get("notImplemented"); unsupported != nil && unsupported.ToBoolean() {
				return LibraryWriteUnsupportedError(message.String())
			}
			return errors.New(message.String())
		}
	}
	return errors.New(exception.Value().String())
}

func (p *jsProvider) acquire(ctx context.Context) (*jsInstance, error) {
	select {
	case instance := <-p.idle:
		return instance, nil
	default:
	}
	select {
	case instance := <-p.idle:
		return instance, nil
	case p.slots <- struct{}{}:
		instance, err := p.newInstance()
		if err != nil {
			<-p.slots
		}
		return instance, err
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

func (p *jsProvider) newInstance() (*jsInstance, error) {
	vm := goja.New()
	vm.SetFieldNameMapper(goja.TagFieldNameMapper("json", true))
	instance := &jsInstance{vm: vm, ctx: context.Background()}
	module, exports := vm.NewObject(), vm.NewObject()
	if err := module.Set("exports", exports); err != nil {
		return nil, err
	}
	wrapper, err := vm.RunProgram(p.module.program)
	if err != nil {
		return nil, moduleError(instance.ctx, err)
	}
	load, _ := goja.AssertFunction(wrapper)
	if _, err := load(goja.Undefined(), module, exports, p.hostObject(instance)); err != nil {
		return nil, moduleError(instance.ctx, err)
	}
	invoker, err := vm.RunProgram(moduleInvoker)
	if err != nil {
		return nil, err
	}
	bind, _ := goja.AssertFunction(invoker)
	bound, err := bind(goja.Undefined(), module.Get("exports"))
	if err != nil {
		return nil, moduleError(instance.ctx, err)
	}
	instance.invoke, _ = goja.AssertFunction(bound)
	return instance, nil
}

func (p *jsProvider) hostObject(instance *jsInstance) *goja.Object {
	id := p.module.manifest.ID
	host := instance.vm.NewObject()
	members := map[string]any{
		"source":    id,
		"dramaId":   func(sourceID string) string { return ProviderDramaID(id, sourceID) },
		"chapterId": func(sourceID, key string) string { return ProviderChapterID(id, sourceID, key) },
		"fetch": func(request jsFetchRequest) jsFetchResponse {
			var body []byte
			if request.Body != nil && !goja.IsUndefined(request.Body) && !goja.IsNull(request.Body) {
				body = instance.bytesOf(request.Body)
			}
			response, err := p.fetch(instance.ctx, request, body)
			result := jsFetchResponse{Status: response.Status, Body: string(response.Body), Blocked: response.Blocked, Oversized: response.Oversized}
			if err != nil {
				instance.failResponse(err, result)
			}
			result.Headers = response.Header
			if request.Binary {
				result.Body = instance.bytesValue(response.Body)
			}
			return result
		},
		"fetchText": func(request jsTextRequest) jsTextResponse {
			response, err := p.fetchText(instance.ctx, request)
			if err != nil {
				instance.fail(err, false)
			}
			return response
		},
		"parseUrl":      parseModuleURL,
		"preferredSite": func() string { return p.host.PreferredSite(id) },
		"fetchPlaylist": func(request jsPlaylistRequest) (jsPlaylist, error) {
			return p.fetchPlaylist(instance.ctx, request)
		},
		"exclusive": func(call goja.FunctionCall) goja.Value {
			critical, ok := goja.AssertFunction(call.Argument(0))
			if !ok {
				panic(instance.vm.NewTypeError("exclusive 需要一个函数"))
			}
			if instance.exclusive {
				panic(instance.vm.NewTypeError("exclusive 不可重入"))
			}
			select {
			case p.exclusive <- struct{}{}:
			case <-instance.ctx.Done():
				panic(instance.vm.NewGoError(instance.ctx.Err()))
			}
			instance.exclusive = true
			defer func() {
				instance.exclusive = false
				<-p.exclusive
			}()
			value, err := critical(goja.Undefined())
			if err != nil {
				panic(err)
			}
			return value
		},
		"prepareWebMedia": func(media jsMedia, sourceName string) (jsMedia, error) {
			prepared, err := p.host.PrepareWebMedia(instance.ctx, media.providerMedia(), sourceName)
			return moduleMedia(prepared), err
		},
		"settings": func() map[string]any {
			values := map[string]any{}
			for _, setting := range normalizeModuleSettings(p.module.manifest.Settings) {
				if setting.Default != nil {
					values[setting.ID] = setting.Default
				}
			}
			if downloader, ok := p.host.(*Downloader); ok {
				for key, value := range downloader.moduleSettingsFor(id) {
					values[key] = value
				}
			}
			return values
		},
		"loadState": func(name string) (string, error) {
			data, err := p.host.LoadState(moduleStatePrefix + id + "-" + name)
			return string(data), err
		},
		"saveState": func(name, value string) error {
			return p.host.SaveState(moduleStatePrefix+id+"-"+name, []byte(value))
		},
		"log": func(message string) {
			if downloader, ok := p.host.(*Downloader); ok {
				downloader.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "info", Event: "module", Source: id, Message: message})
			}
		},
	}
	maps.Copy(members, p.hostUtilities(instance))
	for name, member := range members {
		_ = host.Set(name, member)
	}
	return host
}

func (instance *jsInstance) fail(err error, oversized bool) {
	instance.failResponse(err, jsFetchResponse{Oversized: oversized})
}

func (instance *jsInstance) failResponse(err error, response jsFetchResponse) {
	failure := instance.vm.NewGoError(err)
	var backoff *RequestBackoff
	_ = failure.Set("backoff", errors.As(err, &backoff))
	_ = failure.Set("oversized", response.Oversized)
	_ = failure.Set("status", response.Status)
	_ = failure.Set("body", response.Body)
	_ = failure.Set("blocked", response.Blocked)
	panic(failure)
}

func moduleBody(body string) []byte {
	if body == "" {
		return nil
	}
	return []byte(body)
}

func parseModuleURL(raw string) (jsURL, error) {
	address, err := url.Parse(raw)
	if err != nil {
		return jsURL{}, errors.New("地址无效")
	}
	return jsURL{Scheme: address.Scheme, Host: address.Host, Hostname: address.Hostname(), Port: address.Port(),
		Path: address.Path, Query: address.RawQuery, Fragment: address.Fragment, UserInfo: address.User != nil, Href: address.String()}, nil
}

func (p *jsProvider) allowedAddress(raw string) error {
	address, err := url.Parse(raw)
	if err != nil || address.Scheme != "https" && address.Scheme != "http" || address.Hostname() == "" {
		return errors.New("请求地址无效")
	}
	if !p.module.allowsHost(address.Hostname()) {
		return fmt.Errorf("模块清单未声明访问 %s", address.Hostname())
	}
	return nil
}

func (p *jsProvider) fetchPlaylist(ctx context.Context, request jsPlaylistRequest) (jsPlaylist, error) {
	media := jsMedia{Credentials: request.Credentials}.providerMedia()
	playlist, address, err := p.host.FetchPlaylist(ctx, request.URL, request.Referer, media.Credentials)
	return jsPlaylist{Playlist: playlist, URL: address, DurationMS: M3u8Duration(playlist).Milliseconds()}, err
}

func (p *jsProvider) fetchText(ctx context.Context, request jsTextRequest) (jsTextResponse, error) {
	if err := p.allowedAddress(request.URL); err != nil {
		return jsTextResponse{}, err
	}
	var mirrors []string
	for _, mirror := range request.Mirrors {
		if p.allowedAddress(mirror) == nil {
			mirrors = append(mirrors, mirror)
		}
	}
	response, err := p.host.FetchText(ctx, TextRequest{URL: request.URL, Referer: request.Referer, UserAgent: request.UserAgent,
		Cookie: request.Cookie, NoCache: request.NoCache, Body: moduleBody(request.Body), Mirrors: mirrors})
	return jsTextResponse{Body: response.Body, URL: response.URL}, err
}

func (p *jsProvider) fetch(ctx context.Context, request jsFetchRequest, body []byte) (HTTPResponse, error) {
	if err := p.allowedAddress(request.URL); err != nil {
		return HTTPResponse{}, err
	}
	if request.Background {
		ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
	}
	return p.host.Fetch(ctx, HTTPRequest{
		Label: p.module.manifest.Name, Method: request.Method, URL: request.URL, Header: request.Headers,
		Body: body, Timeout: time.Duration(request.TimeoutMS) * time.Millisecond, Limit: request.Limit,
		FollowRedirects: request.FollowRedirects, AnyStatus: request.AnyStatus, AcceptJSONStatus: request.AcceptStatus, Ticket: request.Ticket,
		Direct: request.Direct,
	})
}
