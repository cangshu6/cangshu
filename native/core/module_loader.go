package core

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/dop251/goja"
)

const (
	moduleAPIVersion  = 1
	moduleRuntimeJS   = "js"
	moduleDirectory   = "modules"
	moduleManifest    = "manifest.json"
	moduleEntry       = "main.js"
	moduleEntryBytes  = 4 << 20
	moduleStatePrefix = "module-"
)

var moduleIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)

var moduleCapabilityTypes = map[string][]reflect.Type{
	"search":          {reflect.TypeFor[Searcher](), reflect.TypeFor[WarningSearcher]()},
	"account":         {reflect.TypeFor[AccountProvider](), reflect.TypeFor[QrAuthProvider]()},
	"suggestions":     {reflect.TypeFor[Suggester]()},
	"recommendations": {reflect.TypeFor[Recommender]()},
	"danmaku":         {reflect.TypeFor[DanmakuProvider]()},
	"devices":         {reflect.TypeFor[DeviceProvider]()},
	"rankings":        {reflect.TypeFor[Ranker]()},
	"seasons":         {reflect.TypeFor[SeasonProvider]()},
	"cover":           {reflect.TypeFor[CoverResolver]()},
	"metadata":        {reflect.TypeFor[MetadataEnricher]()},
	"catalogState":    {reflect.TypeFor[CatalogStateful]()},
	"mediaAuth":       {reflect.TypeFor[MediaAuthorizer]()},
	"library":         {reflect.TypeFor[LibraryProvider]()},
	"comic":           {reflect.TypeFor[ComicProvider]()},
	"novel":           {reflect.TypeFor[NovelProvider]()},
}

type ModuleRanking struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description"`
}

type ModuleManifest struct {
	ID                string   `json:"id"`
	Name              string   `json:"name"`
	Version           string   `json:"version"`
	Description       string   `json:"description"`
	Runtime           string   `json:"runtime"`
	API               int      `json:"api"`
	Hosts             []string `json:"hosts"`
	Capabilities      []string `json:"capabilities"`
	Adult             *bool    `json:"adult"`
	AllowEmptyCatalog bool     `json:"allowEmptyCatalog"`

	Group              string               `json:"group"`
	GroupName          string               `json:"groupName"`
	EntryName          string               `json:"entryName"`
	SkipVIPPrompt      bool                 `json:"skipVipPrompt"`
	Aliases            []string             `json:"aliases"`
	HostSuffixes       []string             `json:"hostSuffixes"`
	BaseURL            string               `json:"baseUrl"`
	NoHostRotation     bool                 `json:"noHostRotation"`
	KeepDetailEpisodes bool                 `json:"keepDetailEpisodes"`
	ContinuousFeed     bool                 `json:"continuousFeed"`
	BrowserFingerprint bool                 `json:"browserFingerprint"`
	CoverAlign         string               `json:"coverAlign"`
	ImageDecrypt       imageDecryptDecls    `json:"imageDecrypt"`
	CoverDecrypt       coverDecryptDecls    `json:"coverDecrypt"`
	Media              *manifestMedia       `json:"media"`
	AuthURL            string               `json:"authUrl"`
	LibraryKinds       []LibraryKind        `json:"libraryKinds"`
	Auth               *ModuleAuth          `json:"auth"`
	Settings           []ModuleSetting      `json:"settings"`
	DetailActions      []ModuleDetailAction `json:"detailActions"`
	BrowserFetch       bool                 `json:"browserFetch"`
	VerifyURL          string               `json:"verifyUrl"`
	CoverAspect        string               `json:"coverAspect"`
	Live               bool                 `json:"live"`
	LivePublic         bool                 `json:"livePublic"`
	Comic              bool                 `json:"comic"`
	Image              bool                 `json:"image"`
	Novel              bool                 `json:"novel"`
	ShortDrama         bool                 `json:"shortDrama"`
	HasShortDrama      bool                 `json:"hasShortDrama"`
	ShortVideo         bool                 `json:"shortVideo"`
	// SameCodeVersions 是模組申報「同一番號有多個版本」：
	// 詳情頁經 relatedVersions(drama) 問同一模組攞同一番號嘅
	// 唔同版本（中文字幕、無碼破解等）。未申報時為 false。
	SameCodeVersions bool `json:"sameCodeVersions"`
	// Download 是模組申報「呢個源可唔可以下載」：false 表示唔准
	// 下載（例如 Emby 伺服器會封下載者）；未申報（nil）預設
	// 容許，舊模組行為不變。
	Download *bool `json:"download"`
	// TabOnly 是核心內建源申報「只喺專屬 tab 出現」（見
	// SourceDescriptor.TabOnly）；一般模組唔申報。
	TabOnly bool `json:"tabOnly"`
	// MetadataOnly 是源申報「只做資料展示、唔提供播放」（見
	// SourceDescriptor.MetadataOnly）：detail 冇分集係正常。
	MetadataOnly bool `json:"metadataOnly"`

	Rankings       []ModuleRanking `json:"rankings"`
	MediaAuthPaths []string        `json:"mediaAuthPaths"`
}

type jsModule struct {
	manifest     ModuleManifest
	program      *goja.Program
	capabilities map[reflect.Type]bool
	active       atomic.Pointer[jsProvider]
}

var loadedModules = struct {
	sync.Mutex
	ids map[string]bool
}{ids: map[string]bool{}}

func readModule(directory string) (*jsModule, error) {
	raw, err := os.ReadFile(filepath.Join(directory, moduleManifest))
	if err != nil {
		return nil, err
	}
	info, err := os.Stat(filepath.Join(directory, moduleEntry))
	if err != nil {
		return nil, err
	}
	if info.Size() > moduleEntryBytes {
		return nil, fmt.Errorf("%s 超过 %d MB", moduleEntry, moduleEntryBytes>>20)
	}
	code, err := os.ReadFile(filepath.Join(directory, moduleEntry))
	if err != nil {
		return nil, err
	}
	// 加密派送的檔案落盤是密文，載入時只在記憶體解密。
	raw, code, err = decryptModulePair(raw, code)
	if err != nil {
		return nil, err
	}
	return parseModule(raw, code)
}

func parseModule(raw, code []byte) (*jsModule, error) {
	var manifest ModuleManifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		return nil, fmt.Errorf("%s 无法解析：%w", moduleManifest, err)
	}
	if !moduleIDPattern.MatchString(manifest.ID) {
		return nil, errors.New("模块标识只能用小写字母、数字、下划线和连字符，最长 32 个字符")
	}
	if strings.TrimSpace(manifest.Name) == "" {
		return nil, errors.New("模块缺少名称")
	}
	if manifest.Runtime != moduleRuntimeJS {
		return nil, fmt.Errorf("不支持的模块运行时 %q", manifest.Runtime)
	}
	if manifest.API != moduleAPIVersion {
		return nil, fmt.Errorf("模块接口版本为 %d，当前应用支持 %d", manifest.API, moduleAPIVersion)
	}
	if manifest.Adult == nil {
		return nil, errors.New("模块缺少 adult 声明")
	}
	capabilities := map[reflect.Type]bool{}
	for _, name := range manifest.Capabilities {
		types, known := moduleCapabilityTypes[name]
		if !known {
			return nil, fmt.Errorf("未知的模块能力 %q", name)
		}
		for _, capability := range types {
			capabilities[capability] = true
		}
	}
	if capabilities[reflect.TypeFor[MediaAuthorizer]()] != (len(manifest.MediaAuthPaths) > 0) {
		return nil, errors.New("媒体鉴权能力与 mediaAuthPaths 须同时声明")
	}
	for _, path := range manifest.MediaAuthPaths {
		if !strings.HasPrefix(path, "/") {
			return nil, errors.New("mediaAuthPaths 的每一项须以 / 开头")
		}
	}
	rankings := map[string]bool{}
	for _, ranking := range manifest.Rankings {
		if strings.TrimSpace(ranking.ID) == "" || strings.TrimSpace(ranking.Name) == "" || rankings[ranking.ID] {
			return nil, errors.New("榜单缺少标识、名称或标识重复")
		}
		rankings[ranking.ID] = true
	}
	if len(code) > moduleEntryBytes {
		return nil, fmt.Errorf("%s 超过 %d MB", moduleEntry, moduleEntryBytes>>20)
	}
	program, err := goja.Compile(manifest.ID+"/"+moduleEntry, "(function(module, exports, host) {"+string(code)+"\n})", true)
	if err != nil {
		return nil, err
	}
	return &jsModule{manifest: manifest, program: program, capabilities: capabilities}, nil
}

func (module *jsModule) descriptor() SourceDescriptor {
	var rankings []RankingBoard
	for _, ranking := range module.manifest.Rankings {
		rankings = append(rankings, RankingBoard{ID: ranking.ID, Source: module.manifest.ID, Name: ranking.Name, Description: ranking.Description})
	}
	return SourceDescriptor{
		Rankings:          rankings,
		ID:                module.manifest.ID,
		Name:              module.manifest.Name,
		Description:       module.manifest.Description,
		AllowEmptyCatalog: module.manifest.AllowEmptyCatalog,
		ValidCategory:     module.validCategory,

		Group:              module.manifest.Group,
		GroupName:          module.manifest.GroupName,
		EntryName:          module.manifest.EntryName,
		Adult:              *module.manifest.Adult,
		SkipVIPPrompt:      module.manifest.SkipVIPPrompt,
		Aliases:            module.manifest.Aliases,
		HostSuffixes:       module.manifest.HostSuffixes,
		Hosts:              module.manifest.Hosts,
		BaseURL:            module.manifest.BaseURL,
		NoHostRotation:     module.manifest.NoHostRotation,
		KeepDetailEpisodes: module.manifest.KeepDetailEpisodes,
		ContinuousFeed:     module.manifest.ContinuousFeed,
		BrowserFingerprint: module.manifest.BrowserFingerprint,
		CoverAlign:         module.manifest.CoverAlign,
		ImageDecrypt:       module.manifest.effectiveImageDecrypt(),
		ImageDecrypts:      module.manifest.effectiveImageDecrypts(),
		AuthURL:            module.manifest.AuthURL,
		LibraryKinds:       normalizeLibraryKinds(module.manifest.LibraryKinds),
		Auth:               normalizeModuleAuth(module.manifest.Auth),
		Settings:           normalizeModuleSettings(module.manifest.Settings),
		DetailActions:      normalizeDetailActions(module.manifest.DetailActions),
		BrowserFetch:       module.manifest.BrowserFetch,
		VerifyURL:          strings.TrimSpace(module.manifest.VerifyURL),
		CoverAspect:        normalizeCoverAspect(module.manifest.CoverAspect),
		Live:               module.manifest.Live,
		LivePublic:         module.manifest.Live && module.manifest.LivePublic,
		Comic:              module.manifest.Comic,
		Image:              module.manifest.Image,
		Novel:              module.manifest.Novel,
		ShortDrama:         module.manifest.ShortDrama,
		HasShortDrama:      module.manifest.HasShortDrama,
		ShortVideo:         module.manifest.ShortVideo,
		SameCodeVersions:   module.manifest.SameCodeVersions,
		NoDownload:         !module.manifest.downloadAllowed(),
		TabOnly:            module.manifest.TabOnly,
		MetadataOnly:       module.manifest.MetadataOnly,
	}
}

// downloadAllowed 回報 manifest 有冇容許下載：未申報 download
// （nil）預設容許，申報 false 先唔准。
func (manifest ModuleManifest) downloadAllowed() bool {
	return manifest.Download == nil || *manifest.Download
}

func (module *jsModule) allowsHost(host string) bool {
	host = strings.ToLower(host)
	for _, pattern := range module.manifest.Hosts {
		pattern = strings.ToLower(strings.TrimSpace(pattern))
		if pattern == "*" {
			// Modules for user-configured servers (e.g. a personal Emby)
			// may declare "*" to reach the server the user signs in to.
			return true
		}
		if suffix, wildcard := strings.CutPrefix(pattern, "*"); wildcard && strings.HasPrefix(suffix, ".") && strings.HasSuffix(host, suffix) {
			return true
		}
		if pattern != "" && pattern == host {
			return true
		}
	}
	return false
}

func (d *Downloader) loadModules() {
	loadedModules.Lock()
	defer loadedModules.Unlock()
	// 仓鼠：不预装任何内置模块（bundled 已清空且不再自动安装），
	// 不注册 MacCMS/日本AV 等内置源；只加载用户导入的模块。
	// 旧平铺目录先按 comic 申報迁移进 scope 目录。
	d.migrateLegacyModulesLocked()
	seen := map[string]bool{}
	seenIDs := map[string]bool{}
	for _, scope := range moduleScopes {
		entries, err := os.ReadDir(d.moduleScopeRoot(scope))
		if err != nil {
			continue
		}
		for _, entry := range entries {
			if entry.IsDir() && !strings.HasPrefix(entry.Name(), ".") {
				if d.registerModuleLocked(scope, entry.Name()) {
					seen[scope+"/"+entry.Name()] = true
					seenIDs[entry.Name()] = true
				}
			}
		}
	}
	for key := range loadedModules.ids {
		if !seen[key] {
			id := key[strings.LastIndex(key, "/")+1:]
			if !seenIDs[id] {
				Unregister(id)
			}
			delete(loadedModules.ids, key)
		}
	}
}

func (d *Downloader) moduleRoot() string { return filepath.Join(d.cfg.dataDir, moduleDirectory) }

func (d *Downloader) reloadModuleLocked(scope string, id string) {
	scope = normalizeModuleScope(scope, nil)
	key := scope + "/" + id
	if _, err := os.Stat(filepath.Join(d.moduleScopeRoot(scope), id)); err != nil {
		delete(loadedModules.ids, key)
		// 同 id 在其他子软件还有一份时，注册表切回那一份；
		// 都没有才注销。两边存储互不影响。
		for _, other := range moduleScopes {
			if other != scope && loadedModules.ids[other+"/"+id] {
				d.registerModuleLocked(other, id)
				return
			}
		}
		Unregister(id)
		return
	}
	module, err := readModule(filepath.Join(d.moduleScopeRoot(scope), id))
	if err == nil && module.manifest.ID != id {
		err = fmt.Errorf("模块文件夹名应与标识 %q 一致", module.manifest.ID)
	}
	if err == nil {
		err = moduleConflict(module.manifest)
	}
	if err != nil {
		d.recordModuleFailure(id, err)
		return
	}
	d.replaceModuleLocked(scope, module)
}

func (d *Downloader) replaceModuleLocked(scope string, module *jsModule) {
	id := module.manifest.ID
	var state json.RawMessage
	if previous, ok := d.provider(id); ok {
		if stateful, ok := providerAs[CatalogStateful](previous); ok {
			state = stateful.CatalogState()
		}
	}
	Replace(module.descriptor(), module.provider)
	loadedModules.ids[normalizeModuleScope(scope, nil)+"/"+id] = true
	if len(state) > 0 {
		if next, ok := d.provider(id); ok {
			if stateful, ok := providerAs[CatalogStateful](next); ok {
				stateful.RestoreCatalogState(state)
			}
		}
	}
}

func (d *Downloader) registerModuleLocked(scope string, name string) bool {
	scope = normalizeModuleScope(scope, nil)
	module, err := readModule(filepath.Join(d.moduleScopeRoot(scope), name))
	if err == nil && module.manifest.ID != name {
		err = fmt.Errorf("模块文件夹名应与标识 %q 一致", module.manifest.ID)
	}
	if err == nil {
		err = moduleConflict(module.manifest)
	}
	if err != nil {
		d.recordModuleFailure(name, err)
		return false
	}
	Replace(module.descriptor(), module.provider)
	loadedModules.ids[scope+"/"+module.manifest.ID] = true
	return true
}

func moduleConflict(manifest ModuleManifest) error {
	for _, name := range append([]string{manifest.ID}, manifest.Aliases...) {
		if owner, taken := registeredSource(name); taken && owner != manifest.ID {
			return fmt.Errorf("模块标识或别名 %q 与已有站源 %q 重复", name, owner)
		}
	}
	return nil
}

func (d *Downloader) recordModuleFailure(module string, err error) {
	d.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "error", Event: "module_load", Source: module, Message: err.Error()})
}
