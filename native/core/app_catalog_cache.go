package core

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

const nativeCatalogTTL = 15 * time.Minute

const nativeProviderStatesFile = "provider-states.json"

type nativeCatalogState struct {
	UpdatedAt time.Time `json:"updatedAt"`
	Page      int       `json:"page"`
	HasMore   bool      `json:"hasMore"`
	Warning   string    `json:"warning,omitempty"`
}

type nativeCatalogDisk struct {
	Version          int                                  `json:"version"`
	Catalogs         map[string][]LibraryDrama            `json:"catalogs"`
	States           map[string]nativeCatalogState        `json:"states"`
	Categories       map[string][]Category                `json:"categories,omitempty"`
	CategoryVersions map[string]string                    `json:"categoryVersions,omitempty"`
	HongguoApp       json.RawMessage                      `json:"hongguoApp,omitempty"`
	ProviderStates   map[string]json.RawMessage           `json:"providerStates,omitempty"`
	Recommendations  map[string]nativeRecommendationState `json:"recommendations,omitempty"`
}

func (engine *nativeEngine) commitProviderStateLocked(source string) {
	source, _, _ = strings.Cut(source, "|")
	p, ok := engine.downloader.provider(source)
	if !ok {
		return
	}
	stateful, ok := providerAs[CatalogStateful](p)
	if !ok {
		return
	}
	if engine.providerStates == nil {
		engine.providerStates = map[string]json.RawMessage{}
	}
	if raw := stateful.CatalogState(); len(raw) > 0 {
		engine.providerStates[p.Descriptor().ID] = raw
	} else {
		delete(engine.providerStates, p.Descriptor().ID)
	}
}

func (engine *nativeEngine) restoreProviderStates(disk nativeCatalogDisk) {
	if engine.downloader == nil {
		return
	}
	states := disk.ProviderStates
	if _, ok := states["hongguo"]; !ok && len(disk.HongguoApp) > 0 {
		if states == nil {
			states = map[string]json.RawMessage{}
		}
		states["hongguo"] = disk.HongguoApp
	}
	if body, err := os.ReadFile(filepath.Join(engine.directory, nativeProviderStatesFile)); err == nil {
		var saved map[string]json.RawMessage
		if json.Unmarshal(body, &saved) == nil {
			states, engine.providerStatesSaved = saved, body
		}
	}
	defer engine.writeProviderStatesLocked()
	for source, raw := range states {
		if p, ok := engine.downloader.provider(source); ok {
			if stateful, ok := providerAs[CatalogStateful](p); ok {
				stateful.RestoreCatalogState(raw)
				engine.commitProviderStateLocked(source)
			}
		}
	}
}

func (engine *nativeEngine) writeProviderStatesLocked() error {
	body, err := json.Marshal(engine.providerStates)
	if err != nil || len(engine.providerStates) == 0 || bytes.Equal(body, engine.providerStatesSaved) {
		return err
	}
	if err = nativeDownloadWrite(filepath.Join(engine.directory, nativeProviderStatesFile), body); err == nil {
		engine.providerStatesSaved = body
	}
	return err
}

func (engine *nativeEngine) loadCatalogCache() {
	var legacyStates nativeCatalogDisk
	defer func() { engine.restoreProviderStates(legacyStates) }()
	file, err := os.Open(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if err != nil {
		return
	}
	defer file.Close()
	// 舊版寫落嘅檔案可能已經超過上限：讀得入就入，之後寫盤
	// 嗰陣淘汰最舊快取修返入上限，唔好成份劇庫快取丟晒。
	// 讀取上限仍然封頂，避免壞檔食爆記憶體。
	body, err := io.ReadAll(io.LimitReader(file, 4*nativeCatalogMaxBytes+1))
	if err != nil || len(body) > 4*nativeCatalogMaxBytes {
		return
	}
	var disk nativeCatalogDisk
	if json.Unmarshal(body, &disk) == nil && (disk.Version == 2 || disk.Version == 3) {
		if disk.Catalogs != nil {
			engine.catalogs = disk.Catalogs
			trimNativeCatalogs(engine.catalogs)
			for _, items := range engine.catalogs {
				for index := range items {
					items[index] = migrateNativeDrama(items[index])
				}
			}
		}
		if disk.States != nil {
			engine.catalogStates = disk.States
		}
		// Strip the legacy app-synthesized "全部" entry (id "") that
		// older builds persisted, so upgraded devices do not keep a
		// ghost tab. Lists left empty are dropped entirely.
		engine.categoryOptions = make(map[string][]Category, len(disk.Categories))
		for source, categories := range disk.Categories {
			if cleaned := stripEmptyCategoryIDs(categories); len(cleaned) > 0 {
				engine.categoryOptions[source] = cleaned
			}
		}
		engine.categoryVersions = disk.CategoryVersions
		engine.recommendations = make(map[string]nativeRecommendationState)
		for key, state := range disk.Recommendations {
			source, genre, current := strings.Cut(key, "|recommendation:")
			if !current {
				source, genre = "hongguo", key
			}
			if recommender, err := engine.recommender(source); err == nil && state.Page > 0 && recommender.ValidRecommendation(genre, state.Query) == nil {
				engine.recommendations[nativeRecommendationKey(source, genre)] = state
			}
		}
		legacyStates = nativeCatalogDisk{HongguoApp: disk.HongguoApp, ProviderStates: disk.ProviderStates}
		return
	}
	var legacy map[string][]LibraryDrama
	if json.Unmarshal(body, &legacy) == nil && legacy != nil {
		engine.catalogs = legacy
		trimNativeCatalogs(engine.catalogs)
		for _, items := range engine.catalogs {
			for index := range items {
				items[index] = migrateNativeDrama(items[index])
			}
		}
	}
}

func trimNativeCatalogs(catalogs map[string][]LibraryDrama) {
	for key, items := range catalogs {
		if len(items) > nativeCatalogMaxItems {
			catalogs[key] = append([]LibraryDrama(nil), items[:nativeCatalogMaxItems]...)
		}
	}
}

func migrateNativeDrama(drama LibraryDrama) LibraryDrama {
	if drama.MetadataSchema == 0 && drama.Source == "huangdou" && drama.VIP != nil && !*drama.VIP {
		drama.VIP = nil
	}
	drama.MetadataSchema = 1
	return drama
}

func (engine *nativeEngine) nativeCached(source string) nativeCatalogResult {
	source = canonicalProviderSource(source)
	engine.mu.Lock()
	defer engine.mu.Unlock()
	items := append([]LibraryDrama{}, engine.catalogs[source]...)
	for index := range items {
		items[index].Cover = engine.downloader.repairCover(items[index])
	}
	state, found := engine.catalogStates[source]
	age := time.Since(state.UpdatedAt)
	result := nativeCatalogResult{
		Items: items, Page: max(1, state.Page), HasMore: !found || state.HasMore,
		Fresh:   len(items) > 0 && state.Warning == "" && !state.UpdatedAt.IsZero() && age >= 0 && age < nativeCatalogTTL,
		Warning: state.Warning,
	}
	if engine.catalogSaveError != nil {
		// 快取保存失敗只代表今次結果未落盤，唔代表目錄載入
		// 失敗：唔好將 warning 塞入結果，否則前端當載入失敗
		// 處理、停載下一頁，空快取嗰陣仲會成頁錯誤。只標
		// not fresh，等下次入頁照常重新攞同重試保存。
		result.saveError = engine.catalogSaveError
		result.Fresh = false
	}
	return result
}

// clearSourceCatalogCache 清走一個站源嘅全部目錄快取：目錄項目
// （本身個 key 加 `source|category` 分類 key）、分頁狀態、分類
// 選項／版本同推薦狀態，然後將修整後嘅 catalogs.json 寫返落磁碟。
// 模組安裝／更新／卸載嗰陣由動作分派呼叫（見 app_runtime）：新版
// 模組唔可以繼承舊版合併返嚟嘅集數／徽章——MergeNativeDrama 將
// 新值 0 當成「未知，保留舊值」，舊數會無限期自我延續（例如
// 1.0.410 寫死嘅 episodes=1，升到 1.0.413 之後目錄仲係顯示
// 「共 1 集」）。合併語義本身唔郁：詳情頁帶返嚟嘅真實集數照常
// 經 MergeNativeDrama 入快取，只係唔會再有舊版殘留數俾佢合併。
// 寫盤失敗唔阻安裝／卸載：記憶體已經清咗，呢個 session 嘅目錄
// 會由新模組重新攞；下次冷啟動先會再讀到舊盤檔。
func (engine *nativeEngine) clearSourceCatalogCache(source string) {
	source = strings.TrimSpace(source)
	if source == "" {
		return
	}
	engine.mu.Lock()
	defer engine.mu.Unlock()
	for key := range engine.catalogs {
		if base, _, _ := strings.Cut(key, "|"); base == source {
			delete(engine.catalogs, key)
		}
	}
	for key := range engine.catalogStates {
		if base, _, _ := strings.Cut(key, "|"); base == source {
			delete(engine.catalogStates, key)
		}
	}
	delete(engine.categoryOptions, source)
	delete(engine.categoryVersions, source)
	for key := range engine.recommendations {
		owner, _, current := strings.Cut(key, "|recommendation:")
		if (current && owner == source) || (!current && source == "hongguo") {
			delete(engine.recommendations, key)
		}
	}
	if engine.cacheDirectory != "" {
		_ = engine.writeCatalogDiskLocked()
	}
}

func mergeNativeCatalog(first, second []LibraryDrama) []LibraryDrama {
	items := append([]LibraryDrama{}, first...)
	indices := make(map[string]int, len(items))
	for index, item := range items {
		indices[item.ID] = index
	}
	for _, item := range second {
		if index, found := indices[item.ID]; found {
			items[index] = MergeNativeDrama(items[index], item)
		} else {
			indices[item.ID] = len(items)
			items = append(items, item)
		}
	}
	return items
}

func MergeNativeDrama(previous, fresh LibraryDrama) LibraryDrama {
	previous, fresh = migrateNativeDrama(previous), migrateNativeDrama(fresh)
	if previous.ID != "" && fresh.ID != previous.ID {
		return fresh
	}
	if fresh.Source == "" {
		fresh.Source = previous.Source
	}
	if fresh.SourceID == "" {
		fresh.SourceID = previous.SourceID
	}
	// 詳情直達擴充唔好俾後來嘅淨番號蓋走：previous 係
	// 「番號|v:<id>」、fresh 淨係「番號」時保留 previous，
	// 否則目錄快取合併一次就整唔見直達資訊（見
	// NativeNormalize 同一問題）。
	if strings.HasPrefix(previous.SourceID, fresh.SourceID+"|") {
		fresh.SourceID = previous.SourceID
	}
	if fresh.Title == "" || fresh.Title == "短剧" {
		fresh.Title = previous.Title
	}
	if fresh.Description == "" {
		fresh.Description = previous.Description
	}
	if fresh.Cover == "" {
		fresh.Cover = previous.Cover
	}
	if fresh.Category == "" || nativeGenericCategory(fresh.Category) && previous.Category != "" && !nativeGenericCategory(previous.Category) {
		fresh.Category = previous.Category
	}
	if fresh.Episodes == 0 {
		fresh.Episodes = previous.Episodes
	}
	if fresh.VIP == nil {
		fresh.VIP = previous.VIP
	}
	if fresh.Heat == "" {
		fresh.Heat = previous.Heat
	}
	if fresh.Views == "" {
		fresh.Views = previous.Views
	}
	if fresh.OnlineDate == "" {
		fresh.OnlineDate = previous.OnlineDate
	}
	if fresh.Score == "" {
		fresh.Score = previous.Score
	}
	if len(fresh.Tags) == 0 {
		fresh.Tags = previous.Tags
	}
	if fresh.ReleaseStatus == "" || fresh.ReleaseStatus == "unknown" {
		fresh.ReleaseStatus = previous.ReleaseStatus
	}
	if fresh.Badge == "" {
		fresh.Badge = previous.Badge
	}
	if len(fresh.Badges) == 0 {
		fresh.Badges = previous.Badges
	}
	if fresh.Remark == "" {
		fresh.Remark = previous.Remark
	}
	// OpenAsSearch 是項目本身的導航性質（例如女優項目）：新資料未帶
	// 標記時沿用舊值，避免合併後撳入行為變回詳情頁。
	if !fresh.OpenAsSearch {
		fresh.OpenAsSearch = previous.OpenAsSearch
	}
	// Folder 同樣係導航性質（文件夾項目）：新資料未帶標記時沿用舊值，
	// 否則合併後文件夾鑽入會變回詳情頁。
	if !fresh.Folder {
		fresh.Folder = previous.Folder
	}
	// Comic 同樣係導航性質（漫畫項目）：新資料未帶標記時沿用舊值，
	// 否則合併後漫畫會變回播放器。詳情頁合併（nativeDetail）靠呢
	// 度將目錄攞返嚟嘅標記帶入詳情數據。
	if !fresh.Comic {
		fresh.Comic = previous.Comic
	}
	// Novel 同樣係導航性質（小說項目）：新資料未帶標記時沿用舊值，
	// 否則合併後小說會變回播放器。
	if !fresh.Novel {
		fresh.Novel = previous.Novel
	}
	if fresh.SeriesID == "" {
		fresh.SeriesID = previous.SeriesID
	}
	if fresh.SeriesTitle == "" {
		fresh.SeriesTitle = previous.SeriesTitle
	}
	// 劇照只喺詳情數據有，目錄項目冇：合併時新資料未帶就沿用
	// 舊值，唔好俾目錄刷新洗走詳情攞返嚟嘅劇照。
	if len(fresh.Images) == 0 {
		fresh.Images = previous.Images
	}
	if fresh.TrailerURL == "" {
		fresh.TrailerURL = previous.TrailerURL
	}
	return fresh
}

func nativeGenericCategory(category string) bool {
	switch category {
	case "短剧", "真人剧", "漫剧", "AI剧", "AI 剧", "AI短剧", "AI 短剧", "AI漫剧", "AI 漫剧":
		return true
	}
	return false
}

func (engine *nativeEngine) saveCatalogCache(source string, result *nativeCatalogResult) error {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	previous := engine.catalogs[source]
	state := engine.catalogStates[source]
	var items []LibraryDrama
	if result.Page == 1 {
		items = result.Items
		if len(previous) > 0 {
			old := make(map[string]LibraryDrama, len(previous))
			for _, item := range previous {
				old[item.ID] = item
			}
			for index, item := range items {
				items[index] = MergeNativeDrama(old[item.ID], item)
			}
			fresh := make(map[string]bool, len(items))
			for _, item := range items {
				fresh[item.ID] = true
			}
			for _, item := range previous {
				if !fresh[item.ID] {
					items = append(items, item)
				}
			}
			result.Items = items
			result.Page = max(1, state.Page)
			descriptor, _ := registeredDescriptor(source)
			if !descriptor.ContinuousFeed && state.Page > 1 {
				// fix21：唔可以俾舊 state.HasMore 覆蓋新攞到
				// 嘅 hasMore——舊值一旦誤判 false（分頁連結
				// 認唔到），之後每次刷新第一頁都俾毒住，
				// 列表永遠得一頁。新舊任一話有下一頁就出
				// 下一頁請求，尾頁回空／重複由前端停載。
				result.HasMore = result.HasMore || state.HasMore
			}
		}
	} else {
		items = mergeNativeCatalog(previous, result.Items)
		if result.Page < state.Page {
			result.Page = state.Page
			result.HasMore = result.HasMore || state.HasMore
		}
	}
	engine.catalogs[source] = items
	engine.commitProviderStateLocked(source)
	if result.Warning != "" {
		result.Page = max(1, state.Page)
		result.HasMore = true
	}
	state.Page, state.HasMore = result.Page, result.HasMore
	state.Warning = result.Warning
	if result.Warning == "" {
		state.UpdatedAt = time.Now()
		result.Fresh = true
	}
	engine.catalogStates[source] = state
	if base, _, categorized := strings.Cut(source, "|"); categorized {
		engine.catalogs[base] = mergeNativeCatalog(engine.catalogs[base], items)
	}
	err := engine.writeCatalogDiskLocked()
	result.saveError = err
	// 保存失敗唔好改 result.Warning／HasMore：目錄本身已經攞到，
	// 前端見到 warning 會當失敗停載。saveError 留喺內部，
	// 下次入目錄 retryCatalogSave 會再試寫。
	return err
}

// pruneNativeCatalogsLocked 將劇庫快取修返入保存上限：先成個
// 淘汰最舊更新嘅目錄（分類 key 同 base key 重複存同一批項目，
// 無淘汰機制之下快取只會一路脹，脹到 32 MiB 就全線保存失敗），
// 淘汰晒其他目錄都唔夠先削剩低目錄嘅尾。最新目錄（啱啱攞到
// 嗰個）最後先郁。回傳有冇改過嘢。
func (engine *nativeEngine) pruneNativeCatalogsLocked(excess int) bool {
	if excess <= 0 || len(engine.catalogs) == 0 {
		return false
	}
	type entry struct {
		key     string
		size    int
		updated time.Time
	}
	entries := make([]entry, 0, len(engine.catalogs))
	for key, items := range engine.catalogs {
		body, _ := json.Marshal(items)
		entries = append(entries, entry{key, len(body) + len(key) + 16, engine.catalogStates[key].UpdatedAt})
	}
	sort.Slice(entries, func(i, j int) bool {
		if !entries[i].updated.Equal(entries[j].updated) {
			return entries[i].updated.Before(entries[j].updated)
		}
		if entries[i].size != entries[j].size {
			return entries[i].size > entries[j].size
		}
		return entries[i].key < entries[j].key
	})
	removed, changed := 0, false
	remaining := entries[:0]
	for index, item := range entries {
		// 最後一項係最新目錄：仲有其他目錄可淘汰嗰陣唔好郁佢。
		if removed < excess && (index < len(entries)-1 || len(entries) == 1) && len(entries) > 1 {
			delete(engine.catalogs, item.key)
			delete(engine.catalogStates, item.key)
			removed += item.size
			changed = true
			continue
		}
		remaining = append(remaining, item)
	}
	if removed >= excess {
		return changed
	}
	// 剩低目錄削尾：由最大嗰個開始，保留頭（最新一頁喺頭）。
	sort.Slice(remaining, func(i, j int) bool { return remaining[i].size > remaining[j].size })
	for _, item := range remaining {
		if removed >= excess {
			break
		}
		items := engine.catalogs[item.key]
		if len(items) == 0 {
			continue
		}
		per := max(1, item.size/len(items))
		drop := min(len(items), (excess-removed+per-1)/per+1)
		if keep := len(items) - drop; keep <= 0 {
			delete(engine.catalogs, item.key)
			delete(engine.catalogStates, item.key)
			removed += item.size
		} else {
			engine.catalogs[item.key] = append([]LibraryDrama(nil), items[:keep]...)
			removed += drop * per
		}
		changed = true
	}
	return changed
}

func (engine *nativeEngine) writeCatalogDiskLocked() error {
	trimNativeCatalogs(engine.catalogs)
	var body []byte
	var err error
	for {
		body, err = json.Marshal(nativeCatalogDisk{Version: 3, Catalogs: engine.catalogs, States: engine.catalogStates, Categories: engine.categoryOptions, CategoryVersions: engine.categoryVersions, Recommendations: engine.recommendations})
		if err != nil || len(body) <= nativeCatalogMaxBytes {
			break
		}
		if engine.pruneNativeCatalogsLocked(len(body) - nativeCatalogMaxBytes) {
			continue
		}
		if len(engine.categoryOptions) > 0 || len(engine.categoryVersions) > 0 || len(engine.recommendations) > 0 {
			engine.categoryOptions, engine.categoryVersions, engine.recommendations = nil, nil, nil
			continue
		}
		err = errNativeCatalogLimit
		break
	}
	if err == nil {
		err = writeNativeCacheFile(filepath.Join(engine.cacheDirectory, "catalogs.json"), body)
	}
	if stateErr := engine.writeProviderStatesLocked(); err == nil {
		err = stateErr
	}
	engine.catalogSaveError = nativeSaveError("剧库", err)
	return engine.catalogSaveError
}

func moveLegacyNativeCache(directory, cache string) {
	if filepath.Clean(directory) == filepath.Clean(cache) {
		return
	}
	for _, name := range []string{"catalogs.json", "rankings.json", "covers-v1"} {
		legacy, target := filepath.Join(directory, name), filepath.Join(cache, name)
		if _, err := os.Lstat(target); os.IsNotExist(err) && os.Rename(legacy, target) == nil {
			continue
		}
		_ = os.RemoveAll(legacy)
	}
}

func writeNativeCacheFile(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	temporary, err := os.CreateTemp(filepath.Dir(path), ".cache-write-*")
	if err != nil {
		return err
	}
	defer os.Remove(temporary.Name())
	_, writeErr := temporary.Write(data)
	if writeErr == nil {
		writeErr = temporary.Sync()
	}
	closeErr := temporary.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(temporary.Name(), path)
}

func (engine *nativeEngine) saveDetailMetadata(drama LibraryDrama) error {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	changed := false
	for _, items := range engine.catalogs {
		for index := range items {
			if items[index].ID == drama.ID {
				items[index] = MergeNativeDrama(items[index], drama)
				changed = true
			}
		}
	}
	if changed {
		return engine.writeCatalogDiskLocked()
	}
	return nil
}
