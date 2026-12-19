package core

import (
	_ "embed"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// MacCMS 通用源（影視庫）：伺服器管理嘅站源，唔係模組。核心內嵌
// 一份通用 MacCMS 腳本（maccms/main.js），按伺服器清單
// （GET /maccms/sources）逐個實例化成 provider 註冊入站源註冊表；
// 唔落盤做模組目錄、唔入 modules() 清單、模組頁唔會出現。
// 地址/名稱/adult 由伺服器話事：Dart 攞到清單後經 macCmsSources
// action 同步入核心，核心重新註冊；加減改源唔使出新版 app。
// 未攞到清單（冷啟動/離線）用上次持久化嘅清單，再冇就用內置
// 預設五源（同舊內置模組同一批 id，追劇/歷史記錄照常對應）。

//go:embed maccms/main.js
var macCmsScript string

const macCmsSourcesFile = "maccms-sources.json"

type macCmsSourceSpec struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	API   string `json:"api"`
	Adult bool   `json:"adult"`
}

var macCmsDefaultSources = []macCmsSourceSpec{} // 仓鼠：内置 MacCMS 源全部清除

// 舊內置模組 id（+175–+177 以 bundled 模組形式出貨）：遷移時
// 刪除落盤目錄，改由上面嘅動態註冊接管（id 不變）。
var legacyMacCmsModuleIDs = []string{"maccms-lzi", "maccms-ffzy", "maccms-bfzy", "maccms-jszy", "maccms-hnzy"}

func isLegacyMacCmsModuleID(id string) bool {
	for _, legacy := range legacyMacCmsModuleIDs {
		if legacy == id {
			return true
		}
	}
	return false
}

var macCmsRegistered = struct {
	sync.Mutex
	ids map[string]bool
}{ids: map[string]bool{}}

func isMacCmsSource(id string) bool {
	macCmsRegistered.Lock()
	defer macCmsRegistered.Unlock()
	return macCmsRegistered.ids[strings.ToLower(strings.TrimSpace(id))]
}

func validMacCmsSpec(spec macCmsSourceSpec) (macCmsSourceSpec, bool) {
	spec.ID = strings.ToLower(strings.TrimSpace(spec.ID))
	spec.Name = strings.TrimSpace(spec.Name)
	spec.API = strings.TrimSpace(spec.API)
	if !moduleIDPattern.MatchString(spec.ID) {
		return spec, false
	}
	parsed, err := url.Parse(spec.API)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" {
		return spec, false
	}
	if spec.Name == "" {
		spec.Name = spec.ID
	}
	return spec, true
}

func macCmsModule(spec macCmsSourceSpec) (*jsModule, error) {
	origin := spec.API
	if parsed, err := url.Parse(spec.API); err == nil && parsed.Host != "" {
		origin = parsed.Scheme + "://" + parsed.Host
	}
	adult := spec.Adult
	manifest := ModuleManifest{
		ID:           spec.ID,
		Name:         spec.Name,
		Version:      "1.0.0",
		Description:  "MacCMS 通用源：" + spec.Name + "（采集 API 直连）",
		Runtime:      moduleRuntimeJS,
		API:          moduleAPIVersion,
		Hosts:        []string{"*"},
		Capabilities: []string{"search"},
		Adult:        &adult,
		BaseURL:      origin,
	}
	raw, err := json.Marshal(manifest)
	if err != nil {
		return nil, err
	}
	code := strings.NewReplacer(
		"__MACCMS_API__", spec.API,
		"__MACCMS_ORIGIN__", origin,
		"__MACCMS_NAME__", spec.Name,
	).Replace(macCmsScript)
	return parseModule(raw, []byte(code))
}

// registerMacCmsSources 將清單實例化註冊：新 id 註冊、已有 id
// 原子 Replace（地址變咗即時生效）、清單冇咗嘅舊 id Unregister。
// id 已被真模組佔用（用戶側載同名模組）時跳過並記錄診斷，唔搶；
// 例外係舊內置 MacCMS 模組 id（遷移期目錄未刪走時先被當模組
// 註冊），動態註冊直接 Replace 接管，唔跳過。
func (engine *nativeEngine) registerMacCmsSources(specs []macCmsSourceSpec) {
	macCmsRegistered.Lock()
	defer macCmsRegistered.Unlock()
	wanted := map[string]bool{}
	for _, spec := range specs {
		spec, ok := validMacCmsSpec(spec)
		if !ok {
			continue
		}
		if _, taken := registeredDescriptor(spec.ID); taken && !macCmsRegistered.ids[spec.ID] && !isLegacyMacCmsModuleID(spec.ID) {
			engine.downloader.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "error", Event: "maccms_source", Source: spec.ID, Message: "站源标识已被其他模块占用，跳过注册"})
			continue
		}
		// 舊內置模組 id（+175–+177 bundled 形式）：遷移刪除未成功
		// （Windows 檔案鎖/防毒）時目錄會先被當模組註冊，唔可以
		// 因為 taken 就跳過動態註冊，否則之後 loadModules 尾段
		// 刪目錄註銷模組時，呢個源會成個 session 消失。動態註冊
		// 對呢批 id 係權威，直接 Replace 接管。
		module, err := macCmsModule(spec)
		if err != nil {
			engine.downloader.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "error", Event: "maccms_source", Source: spec.ID, Message: err.Error()})
			continue
		}
		Replace(module.descriptor(), module.provider)
		macCmsRegistered.ids[spec.ID] = true
		wanted[spec.ID] = true
	}
	for id := range macCmsRegistered.ids {
		if !wanted[id] {
			Unregister(id)
			delete(macCmsRegistered.ids, id)
		}
	}
}

// loadMacCmsSources 冷啟動註冊：用上次伺服器清單（持久化檔案），
// 冇就用內置預設五源。喺 loadModules 之後行（遷移已刪舊模組目錄）。
func (engine *nativeEngine) loadMacCmsSources() {
	// 仓鼠：内置/服务器 MacCMS 源全部清除，不注册任何源。
}

// syncMacCmsSources 接收 Dart 同步入嚟嘅伺服器清單：持久化＋重新
// 註冊。空清單當冇收到（保留現行註冊，唔好因為一次空回應成個
// 影視庫消失）。
func (engine *nativeEngine) syncMacCmsSources(specs []macCmsSourceSpec) {
	// 仓鼠：服务器下发源已停用，忽略清单。
}

// removeLegacyMacCmsModules 遷移：刪除舊版落盤嘅內置 MacCMS 模組
// 目錄（manifest 版本 1.0.0 先刪；加密或版本唔同嘅同名目錄唔郁，
// 交返模組衝突檢查處理）。喺 loadModules 掃描前行，刪完唔會被
// 當模組註冊，改由動態註冊接管同一批 id。
func (d *Downloader) removeLegacyMacCmsModules() {
	for _, id := range legacyMacCmsModuleIDs {
		dir := filepath.Join(d.moduleRoot(), id)
		raw, err := os.ReadFile(filepath.Join(dir, moduleManifest))
		if err != nil || isEncryptedModuleFile(raw) {
			continue
		}
		var manifest ModuleManifest
		if json.Unmarshal(raw, &manifest) != nil || manifest.ID != id || manifest.Version != "1.0.0" {
			continue
		}
		if err := os.RemoveAll(dir); err != nil {
			d.recordModuleFailure(id, err)
		}
	}
}
