package core

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"sort"
	"strings"
	"sync"
	"time"
)

// 跨源聚合搜索：一次搜索并发打所有可见站源，结果平铺返回（不按标题合并）：
// 同一部剧在不同站源各出一条，界面每条一张卡、标明站源，点开直接进该源详情。
//
// 搜索是分批返回的：searchStart 立刻返回会话号，各站源的结果落地一个就写一个，
// 界面用 searchPoll 轮询快照，不必等最慢的站源。这样十几二十个站点全搜完之前，
// 用户已经能看到并点开先返回的那些结果。
//
// 移植自 guoappxp 的 app_search_across.go，适配本仓库：站源一律经 Provider 注册表
// 提供（没有自定义 MacCMS 源这一层）；每源超时保留本仓库原 searchAll 的 12 秒；
// 各站源全并发（每个 jsProvider 有独立 goja 池，互不共享运行时）。

// 单源搜索的每一步最长耗时：整轮搜索由会话自己的 ctx 兜底，这里再压一层，
// 避免个别站源卡死拖住整轮的 finished 判定。
const (
	searchAllTimeout       = 12 * time.Second
	nativeSearchSessionTTL = 5 * time.Minute
)

// errSearchUnsupported 标记「站源没有在线搜索接口」。
// 跨源聚合搜索时静默跳过，避免刷一屏无用提示。
var errSearchUnsupported = errors.New("站源暂不支持在线搜索")

// nativeSearchAcrossResult 是聚合搜索的返回体。
// Items 为各站源结果平铺后的列表（不按标题合并，Peers 恒空）。
// Sources 为已成功返回的站源，Pending 为仍在搜索的站源，Failures 记录失败原因。
type nativeSearchAcrossResult struct {
	Search   string            `json:"search"`
	Query    string            `json:"query"`
	Items    []LibraryDrama    `json:"items"`
	Sources  []string          `json:"sources"`
	Pending  []string          `json:"pending,omitempty"`
	Failures map[string]string `json:"failures,omitempty"`
	Warning  string            `json:"warning,omitempty"`
	Total    int               `json:"total"`
	Done     int               `json:"done"`
	Finished bool              `json:"finished"`
}

// nativeSourceSupportsSearch 判断站源是否提供在线搜索接口。
// 本仓库站源一律经 Provider 注册表提供，因此这里只做「是否已注册」这一道判断：
// 真正没实现 Searcher 的源由 nativeSearchSource 返回 errSearchUnsupported，
// 跨源聚合静默跳过。
func nativeSourceSupportsSearch(source string) bool {
	return registeredProviderSource(canonicalProviderSource(source))
}

// nativeSearchSourceLabel 返回站源的展示名，供提示与排序使用。
func nativeSearchSourceLabel(source string) string {
	source = canonicalProviderSource(source)
	if descriptor, ok := registeredDescriptor(source); ok && descriptor.Name != "" {
		return descriptor.Name
	}
	return source
}

// nativeSearchSource 对单个站源执行在线搜索。
// 只走站源自身的搜索接口（带警告的搜索优先，其次普通搜索，与单源搜索同口径）；
// 不支持在线搜索的站源直接返回 errSearchUnsupported，由调用方静默跳过。
func (engine *nativeEngine) nativeSearchSource(ctx context.Context, source, query string, page int, tagSearch bool) (nativeCatalogResult, error) {
	source = canonicalProviderSource(source)
	result := nativeCatalogResult{Items: []LibraryDrama{}, Page: page}
	query = strings.TrimSpace(query)
	if query == "" {
		return result, nil
	}
	if page < 1 {
		page = 1
	}
	if !nativeSourceSupportsSearch(source) {
		return result, fmt.Errorf("%w：%s", errSearchUnsupported, nativeSearchSourceLabel(source))
	}
	provider, ok := engine.downloader.provider(source)
	if !ok {
		return result, errNativeBuildSource
	}
	var items []Drama
	var more bool
	var err error
	if searcher, ok := providerAs[WarningSearcher](provider); ok {
		items, more, _, err = searcher.SearchWithWarning(ctx, page, query)
	} else if searcher, ok := providerAs[Searcher](provider); ok {
		items, more, err = searcher.Search(ctx, page, query)
	} else {
		return result, fmt.Errorf("%w：%s", errSearchUnsupported, nativeSearchSourceLabel(source))
	}
	if err != nil {
		return result, err
	}
	for _, drama := range items {
		if drama.ID == "" {
			continue
		}
		result.Items = append(result.Items, NativeNormalize(drama))
	}
	result.Items = engine.nativeMaybeFilterSearchKeywords(result.Items, query, tagSearch)
	result.HasMore = more
	return result, nil
}

// nativeSearchSession 保存一轮跨源搜索的中间状态。
// 各站源的 goroutine 只往里写自己那一格，读快照时加锁合并。
type nativeSearchSession struct {
	id       string
	query    string
	mu       sync.Mutex
	order    []string
	items    map[string][]LibraryDrama
	done     map[string]bool
	failures map[string]string
	cancel   context.CancelFunc
	started  time.Time

	merged    []LibraryDrama
	mergeDone int
}

// nativeSearchID 生成会话号：只需要进程内唯一，时间戳 + 随机后缀足够。
func nativeSearchID() string {
	buffer := make([]byte, 6)
	if _, err := rand.Read(buffer); err != nil {
		return fmt.Sprintf("s%d", time.Now().UnixNano())
	}
	return fmt.Sprintf("s%d%s", time.Now().UnixNano(), hex.EncodeToString(buffer))
}

// finish 落地一个站源的结果（成功或失败），同一个站源只认第一次。
func (session *nativeSearchSession) finish(source string, items []LibraryDrama, err error) {
	session.mu.Lock()
	defer session.mu.Unlock()
	if session.done[source] {
		return
	}
	session.done[source] = true
	if err == nil {
		session.items[source] = items
		return
	}
	// 没有在线搜索接口的站源静默跳过，不占失败名额，免得刷一屏无用提示。
	if errors.Is(err, errSearchUnsupported) {
		return
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		session.failures[source] = "搜索超时"
		return
	}
	session.failures[source] = err.Error()
}

// snapshot 生成当前的聚合快照。合并只做增量：已算过的不再重算，
// 保证前端每次轮询拿到的顺序是「只往后追加」，不会整屏跳动。
func (session *nativeSearchSession) snapshot() nativeSearchAcrossResult {
	session.mu.Lock()
	defer session.mu.Unlock()
	succeeded := make([]string, 0, len(session.order))
	pending := make([]string, 0, len(session.order))
	done := 0
	for _, source := range session.order {
		if !session.done[source] {
			pending = append(pending, source)
			continue
		}
		done++
		if _, failed := session.failures[source]; failed {
			continue
		}
		succeeded = append(succeeded, source)
	}
	finished := done == len(session.order)
	// 增量的做法：已经有合并结果时只看「完成数量有没有变」，变了就把新到的站源
	// 结果合并进去；不变就直接返回上次的切片，省掉重复排序。
	if len(session.merged) > 0 && session.mergeDone == done {
		return nativeSearchAcrossResult{
			Search: session.id, Query: session.query, Items: session.merged,
			Sources: succeeded, Pending: pending, Failures: copySearchFailures(session.failures),
			Warning: nativeSearchFailureText(session.failures),
			Total:   len(session.order), Done: done, Finished: finished,
		}
	}
	var all []LibraryDrama
	for _, source := range session.order {
		all = append(all, session.items[source]...)
	}
	session.merged = nativeSearchMerge(all, finished)
	session.mergeDone = done
	return nativeSearchAcrossResult{
		Search: session.id, Query: session.query, Items: session.merged,
		Sources: succeeded, Pending: pending, Failures: copySearchFailures(session.failures),
		Warning: nativeSearchFailureText(session.failures),
		Total:   len(session.order), Done: done, Finished: finished,
	}
}

func copySearchFailures(failures map[string]string) map[string]string {
	if len(failures) == 0 {
		return nil
	}
	copied := make(map[string]string, len(failures))
	for source, reason := range failures {
		copied[source] = reason
	}
	return copied
}

// nativeSearchTargets 归一化请求里的站源列表：去重、纠正别名，并丢掉当前构建
// 不包含（或站源管理里已关闭）的站源。
func nativeSearchTargets(raw []string) []string {
	seen := map[string]bool{}
	var sources []string
	for _, entry := range raw {
		source := canonicalProviderSource(strings.TrimSpace(entry))
		if source == "" || seen[source] {
			continue
		}
		if !nativeSourceAvailable(source) {
			continue
		}
		seen[source] = true
		sources = append(sources, source)
	}
	return sources
}

// pruneSearchesLocked 清掉过期会话，避免放弃的搜索一直占着内存与 goroutine。
func (engine *nativeEngine) pruneSearchesLocked() {
	cutoff := time.Now().Add(-nativeSearchSessionTTL)
	for id, session := range engine.searches {
		if session.started.After(cutoff) {
			continue
		}
		delete(engine.searches, id)
		session.cancel()
	}
}

// nativeSearchStart 启动一轮跨源搜索并立刻返回首个快照（此时通常还没有结果）。
func (engine *nativeEngine) nativeSearchStart(input nativeInput) (nativeSearchAcrossResult, error) {
	query := strings.TrimSpace(input.Query)
	if query == "" {
		return nativeSearchAcrossResult{}, errors.New("请输入搜索内容")
	}
	sources := nativeSearchTargets(input.Sources)
	if len(sources) == 0 {
		return nativeSearchAcrossResult{}, errors.New("请选择有效站源")
	}
	page := max(1, input.Page)
	// 会话用自己的 ctx：nativeDispatch 的 ctx 在这个请求返回时就被 cancel 了，
	// 后台站源还需要继续跑。
	ctx, cancel := context.WithTimeout(context.Background(), nativeSearchSessionTTL/2)
	session := &nativeSearchSession{
		id:       nativeSearchID(),
		query:    query,
		order:    sources,
		items:    map[string][]LibraryDrama{},
		done:     map[string]bool{},
		failures: map[string]string{},
		cancel:   cancel,
		started:  time.Now(),
	}
	// searches 和 recommendations / playbacks / sourceCatalogs 一样按需初始化。
	// 少了这一段，第一次搜索就会在 nil map 上赋值 panic（表现为「本地核心处理
	// 失败」）；而赋值发生在 searchMu 持有期间，一旦 panic 就没人解锁，那把锁
	// 会永久留在原处，之后每一次搜索都卡死（表现为「一直不出结果」）。锁用
	// 闭包收口，保证两个问题不会再次同时发生。
	func() {
		engine.searchMu.Lock()
		defer engine.searchMu.Unlock()
		if engine.searches == nil {
			engine.searches = map[string]*nativeSearchSession{}
		}
		engine.pruneSearchesLocked()
		engine.searches[session.id] = session
	}()

	for _, source := range sources {
		go func(source string) {
			defer func() {
				if recovered := recover(); recovered != nil {
					if engine.downloader != nil {
						engine.downloader.recordDiagnostic(diagnosticEvent{
							Level:   "error",
							Event:   "goroutine_panic",
							Source:  source,
							Message: fmt.Sprintf("searchAcross: %v", recovered),
						})
					}
					session.finish(source, nil, errors.New("搜索出错，请稍后重试"))
				}
			}()
			sourceCtx, sourceCancel := context.WithTimeout(ctx, searchAllTimeout)
			defer sourceCancel()
			found, err := engine.nativeSearchSource(sourceCtx, source, query, page, input.TagSearch)
			session.finish(source, found.Items, err)
		}(source)
	}
	return session.snapshot(), nil
}

// nativeSearchPoll 返回指定会话的当前快照，界面据此增量刷新结果。
func (engine *nativeEngine) nativeSearchPoll(input nativeInput) (nativeSearchAcrossResult, error) {
	id := strings.TrimSpace(input.Search)
	if id == "" {
		return nativeSearchAcrossResult{}, errors.New("搜索会话无效，请重新搜索")
	}
	engine.searchMu.Lock()
	session := engine.searches[id]
	engine.pruneSearchesLocked()
	engine.searchMu.Unlock()
	if session == nil {
		return nativeSearchAcrossResult{}, errors.New("搜索会话已结束，请重新搜索")
	}
	return session.snapshot(), nil
}

// nativeSearchCancel 取消并丢弃一个会话（换关键词、离开页面时调用）。
func (engine *nativeEngine) nativeSearchCancel(id string) {
	id = strings.TrimSpace(id)
	if id == "" {
		return
	}
	engine.searchMu.Lock()
	session := engine.searches[id]
	delete(engine.searches, id)
	engine.searchMu.Unlock()
	if session != nil {
		session.cancel()
	}
}

// nativeSearchFailureText 把各站源的失败原因合并成一句提示。
func nativeSearchFailureText(failures map[string]string) string {
	if len(failures) == 0 {
		return ""
	}
	names := make([]string, 0, len(failures))
	for source := range failures {
		names = append(names, nativeSearchSourceLabel(source))
	}
	sort.Strings(names)
	if len(names) == 1 {
		return fmt.Sprintf("%s：%s", names[0], failures[firstSearchKey(failures, names[0])])
	}
	return fmt.Sprintf("%s 等 %d 个站源未返回结果", names[0], len(names))
}

func firstSearchKey(failures map[string]string, label string) string {
	for source := range failures {
		if nativeSearchSourceLabel(source) == label {
			return source
		}
	}
	return ""
}

// nativeSearchScore 评估条目完整度，用于全部搜完后的排序。
func nativeSearchScore(drama LibraryDrama) int {
	score := 0
	if drama.Cover != "" {
		score += 4
	}
	if drama.Episodes > 0 {
		score += 2
	}
	if drama.Description != "" {
		score += 1
	}
	if drama.OnlineDate != "" {
		score += 1
	}
	if drama.Category != "" {
		score += 1
	}
	return score
}

// nativeSearchMerge 把多源结果平铺成一张列表：不按标题合并，
// 每个站源的结果各自一条（Peers 恒空），界面每条一张卡、标明
// 站源，点开直接进该源详情。只去掉同一站源内 ID 完全相同的
// 重复条目（同一条结果被站源重复返回时不重复出卡）。
//
// sorted 为 false 时保持「首次出现」的顺序，用于流式搜索：已有条目不会因为新
// 站源陆续返回而整屏重排；全部搜完后（sorted=true）再按完整度排序。
func nativeSearchMerge(items []LibraryDrama, sorted bool) []LibraryDrama {
	merged := make([]LibraryDrama, 0, len(items))
	seen := map[string]bool{}
	for _, item := range items {
		if item.ID == "" || item.Title == "" {
			continue
		}
		key := item.Source + "\x00" + item.ID
		if seen[key] {
			continue
		}
		seen[key] = true
		item.Peers = nil
		merged = append(merged, item)
	}
	if sorted {
		sort.SliceStable(merged, func(i, j int) bool {
			left, right := nativeSearchScore(merged[i]), nativeSearchScore(merged[j])
			if left != right {
				return left > right
			}
			if merged[i].Episodes != merged[j].Episodes {
				return merged[i].Episodes > merged[j].Episodes
			}
			return merged[i].Title < merged[j].Title
		})
	}
	return merged
}
