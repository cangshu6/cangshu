package core

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"sort"
	"strings"
)

type Category struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	// Kind 由模組按分類申報內容類型（video/comic/image/novel）：
	// 一個模組可以同時有影片、漫畫、圖片、小說分類，前端按分類
	// 類型路由播放器／閱讀器。未申報為空，沿用站源級設定，
	// 舊模組唔使改（2026-12-16 多類型）。
	Kind string `json:"kind,omitempty"`
}

// NormalizeContentKind 清洗模組申報的內容類型，只認四種。
func NormalizeContentKind(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "video", "comic", "image", "novel":
		return strings.ToLower(strings.TrimSpace(raw))
	}
	return ""
}

func normalizeCategories(categories []Category) []Category {
	for i := range categories {
		categories[i].Kind = NormalizeContentKind(categories[i].Kind)
	}
	return categories
}

func nativeCatalogKey(source, category string) string {
	source = canonicalProviderSource(source)
	if category = strings.TrimSpace(category); category != "" {
		return source + "|" + category
	}
	return source
}

// nativeFilters returns the filter groups a module declares for one
// catalog category. Modules without a filters export (or with a failing
// one) yield an empty list, never an error, so the catalog UI can simply
// omit the filter bar.
func (engine *nativeEngine) nativeFilters(ctx context.Context, input nativeInput) ([]FilterGroup, error) {
	source := canonicalProviderSource(input.Source)
	if !registeredProviderSource(source) {
		return nil, errors.New("请选择有效站源")
	}
	category := strings.TrimSpace(input.Category)
	if !ValidNativeCategory(source, category) {
		return nil, errors.New("内容分类无效")
	}
	// 篩選功能只支援商店/內置模組：本機側載模組唔問 filters，
	// UI 自然唔會顯示篩選列。
	if !engine.downloader.moduleFiltersAllowed(source) {
		return []FilterGroup{}, nil
	}
	provider, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	filtered, ok := provider.(FilterProvider)
	if !ok {
		return []FilterGroup{}, nil
	}
	groups, err := filtered.Filters(ctx, category)
	if err != nil || len(groups) == 0 {
		return []FilterGroup{}, nil
	}
	cleaned := make([]FilterGroup, 0, len(groups))
	for _, group := range groups {
		group.ID = strings.TrimSpace(group.ID)
		group.Name = strings.TrimSpace(group.Name)
		if group.ID == "" || group.Name == "" || len(group.Options) == 0 {
			continue
		}
		options := make([]FilterOption, 0, len(group.Options))
		for _, option := range group.Options {
			option.ID = strings.TrimSpace(option.ID)
			option.Name = strings.TrimSpace(option.Name)
			if option.Name == "" {
				continue
			}
			options = append(options, option)
		}
		if len(options) < 2 {
			continue
		}
		group.Options = options
		cleaned = append(cleaned, group)
		if len(cleaned) >= 12 {
			break
		}
	}
	return cleaned, nil
}

// nativeCleanFilters drops empty group ids and empty picks (an empty pick
// means "全部/預設" and is never sent to the module).
// nativeKeepFolderFilter 只保留文件夾導航鍵（opts.folder），其餘篩選
// 選擇全部丟棄。本機側載模組唔支援篩選 UI，但文件夾鑽入係導航
// 行為而唔係篩選，本地測試都要行得通。
func nativeKeepFolderFilter(raw map[string]string) map[string]string {
	if len(raw) == 0 {
		return nil
	}
	if value, ok := raw["folder"]; ok && strings.TrimSpace(value) != "" {
		return map[string]string{"folder": strings.TrimSpace(value)}
	}
	return nil
}

func nativeCleanFilters(raw map[string]string) map[string]string {
	if len(raw) == 0 {
		return nil
	}
	cleaned := make(map[string]string, len(raw))
	for id, value := range raw {
		id = strings.TrimSpace(id)
		value = strings.TrimSpace(value)
		if id == "" || value == "" {
			continue
		}
		cleaned[id] = value
	}
	if len(cleaned) == 0 {
		return nil
	}
	return cleaned
}

// nativeFilterKeySuffix keeps filtered catalog pages in their own cache
// bucket so they never mix with the unfiltered listing of a category.
func nativeFilterKeySuffix(filters map[string]string) string {
	keys := make([]string, 0, len(filters))
	for id := range filters {
		keys = append(keys, id)
	}
	sort.Strings(keys)
	var builder strings.Builder
	for _, id := range keys {
		builder.WriteString(id)
		builder.WriteByte('=')
		builder.WriteString(filters[id])
		builder.WriteByte('&')
	}
	sum := sha256.Sum256([]byte(builder.String()))
	return hex.EncodeToString(sum[:8])
}

func ValidNativeCategory(source, category string) bool {
	if category == "" {
		return true
	}
	// '|' 唔再一刀切禁：日本AV排序分類用 |date 後綴
	// （censored|date／genre:62|date），模組自己嘅
	// validCategory 先係把關者；之前禁 '|' 令揀發布日期
	// 排序即「内容分类无效」，排序永遠用唔到。
	if len(category) > 128 || strings.ContainsAny(category, "/\\\x00\r\n") {
		return false
	}
	if descriptor, ok := registeredDescriptor(source); ok {
		return descriptor.ValidCategory != nil && descriptor.ValidCategory(category)
	}
	return false
}

// stripEmptyCategoryIDs drops entries with an empty id. Older builds
// persisted an app-synthesized "全部" category (id "") at the head of
// every source's list; that tab no longer exists, so any such entry —
// from disk, from cache, or from a module — must never surface again.
// The empty category itself stays valid internally (search, recommend
// fallback); it is only the visible tab that goes away.
func stripEmptyCategoryIDs(categories []Category) []Category {
	cleaned := make([]Category, 0, len(categories))
	for _, category := range categories {
		if strings.TrimSpace(category.ID) == "" {
			continue
		}
		cleaned = append(cleaned, category)
	}
	return cleaned
}

func (engine *nativeEngine) nativeCategories(ctx context.Context, source string, force bool) ([]Category, error) {
	source = canonicalProviderSource(source)
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	version := providerModuleVersion(p)
	engine.mu.Lock()
	cached := stripEmptyCategoryIDs(engine.categoryOptions[source])
	current := engine.categoryVersions[source] == version
	engine.mu.Unlock()
	if len(cached) > 0 && current && !force {
		return cached, nil
	}
	categories, err := p.Categories(ctx, force)
	categories = stripEmptyCategoryIDs(categories)
	if errors.Is(err, ErrCategoriesIncomplete) {
		return categories, nil
	}
	if err != nil {
		return nil, err
	}
	if len(categories) == 0 {
		return nil, errors.New("站源暂未返回内容分类，请稍后重试")
	}
	engine.rememberCategories(source, version, categories)
	return categories, nil
}

func (engine *nativeEngine) rememberCategories(source, version string, categories []Category) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if engine.categoryOptions == nil {
		engine.categoryOptions = map[string][]Category{}
	}
	if engine.categoryVersions == nil {
		engine.categoryVersions = map[string]string{}
	}
	engine.categoryOptions[source] = categories
	engine.categoryVersions[source] = version
	engine.writeCatalogDiskLocked()
}

func providerModuleVersion(p Provider) string {
	if module, ok := p.(*jsProvider); ok {
		return module.module.manifest.Version
	}
	return ""
}
