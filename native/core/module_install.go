package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const (
	modulePackageBytes  = 8 << 20
	moduleManifestBytes = 64 << 10
	modulePackageFolder = "module-packages"
	modulePackageTTL    = time.Hour
	// moduleOriginFile 是模組目錄入面記錄安裝來源的 sidecar 檔。
	moduleOriginFile = ".origin"
)

const (
	moduleOriginStore   = "store"
	moduleOriginBuiltin = "builtin"
	moduleOriginLocal   = "local"
)

func validModuleOrigin(origin string) bool {
	switch origin {
	case moduleOriginStore, moduleOriginBuiltin, moduleOriginLocal:
		return true
	}
	return false
}

// moduleOrigin 回傳模組的安裝來源：內置清單內的永遠係 builtin；
// 其餘讀安裝時寫低的 sidecar；冇記錄回空字串（舊安裝，由
// Dart 側按商店索引推斷）。
func (d *Downloader) moduleOrigin(id string) string {
	for _, scope := range moduleScopes {
		raw, err := os.ReadFile(filepath.Join(d.moduleScopeRoot(scope), id, moduleOriginFile))
		if err != nil {
			continue
		}
		if origin := strings.TrimSpace(string(raw)); validModuleOrigin(origin) {
			return origin
		}
	}
	return ""
}

// moduleFiltersAllowed 篩選功能只支援商店/內置模組：origin
// 明確係 store/builtin 先容許，空（冇 sidecar 記錄）同 local
// 一律唔容許——本地模組漏咗 origin 唔可以漏出篩選。
func (d *Downloader) moduleFiltersAllowed(id string) bool {
		switch d.moduleOrigin(id) {
			case moduleOriginStore, moduleOriginBuiltin:
		return true
		}
	return false
}

var modulePackageToken = regexp.MustCompile(`^[0-9a-f]{32}$`)

type nativeModuleInfo struct {
	ID            string   `json:"id"`
	Name          string   `json:"name"`
	Version       string   `json:"version"`
	Description   string   `json:"description"`
	Hosts         []string `json:"hosts"`
	Capabilities  []string `json:"capabilities"`
	Adult         bool     `json:"adult"`
	Comic         bool     `json:"comic,omitempty"`
	Image         bool     `json:"image,omitempty"`
	Novel         bool     `json:"novel,omitempty"`
	ShortDrama    bool     `json:"shortDrama,omitempty"`
	HasShortDrama bool     `json:"hasShortDrama,omitempty"`
	ShortVideo    bool     `json:"shortVideo,omitempty"`
	// SameCodeVersions 是模組申報「同一番號有多個版本」
	// （manifest sameCodeVersions）。
	SameCodeVersions bool                 `json:"sameCodeVersions,omitempty"`
	CoverAlign       string               `json:"coverAlign,omitempty"`
	ImageDecrypt     *ImageDecrypt        `json:"imageDecrypt,omitempty"`
	ImageDecrypts    []*ImageDecrypt      `json:"imageDecrypts,omitempty"`
	AuthURL          string               `json:"authUrl,omitempty"`
	LibraryKinds     []LibraryKind        `json:"libraryKinds,omitempty"`
	Auth             *ModuleAuth          `json:"auth,omitempty"`
	Settings         []ModuleSetting      `json:"settings,omitempty"`
	DetailActions    []ModuleDetailAction `json:"detailActions,omitempty"`
	BrowserFetch     bool                 `json:"browserFetch,omitempty"`
	VerifyURL        string               `json:"verifyUrl,omitempty"`
	CoverAspect      string               `json:"coverAspect,omitempty"`
	Live             bool                 `json:"live,omitempty"`
	LivePublic       bool                 `json:"livePublic,omitempty"`
	BaseURL          string               `json:"baseUrl,omitempty"`
	Installed        bool                 `json:"installed"`
	Bundled          bool                 `json:"bundled,omitempty"`
	// Origin 是安裝來源：store（商店）/ builtin（內置）/ local（本機
	// zip 或 URL 側載）。空字串代表舊安裝未記錄，由 Dart 側按商店
	// 索引推斷。同步同篩選功能只支援 store/builtin。
	Origin    string `json:"origin,omitempty"`
	// Scope 是子软件命名空间（video/comic/...）：物理分开存放。
	Scope string `json:"scope,omitempty"`
	Encrypted bool   `json:"encrypted,omitempty"`
	Previous  string `json:"previous,omitempty"`
	Token     string `json:"token,omitempty"`
	Error     string `json:"error,omitempty"`
}

func moduleInfo(manifest ModuleManifest) nativeModuleInfo {
	return nativeModuleInfo{ID: manifest.ID, Name: manifest.Name, Version: manifest.Version, Description: manifest.Description,
		Hosts: manifest.Hosts, Capabilities: manifest.Capabilities, Adult: *manifest.Adult, Comic: manifest.Comic, Image: manifest.Image, Novel: manifest.Novel, ShortDrama: manifest.ShortDrama, HasShortDrama: manifest.HasShortDrama, ShortVideo: manifest.ShortVideo, SameCodeVersions: manifest.SameCodeVersions, CoverAlign: manifest.CoverAlign, ImageDecrypt: manifest.effectiveImageDecrypt(), ImageDecrypts: manifest.effectiveImageDecrypts(), AuthURL: manifest.AuthURL, LibraryKinds: normalizeLibraryKinds(manifest.LibraryKinds),
		Auth: normalizeModuleAuth(manifest.Auth), Settings: normalizeModuleSettings(manifest.Settings), DetailActions: normalizeDetailActions(manifest.DetailActions),
		BrowserFetch: manifest.BrowserFetch, VerifyURL: strings.TrimSpace(manifest.VerifyURL), CoverAspect: normalizeCoverAspect(manifest.CoverAspect), Live: manifest.Live, LivePublic: manifest.Live && manifest.LivePublic, BaseURL: manifest.BaseURL}
}

func (engine *nativeEngine) modules(scope string) ([]nativeModuleInfo, error) {
	// 仓鼠：按子软件 scope 列已安装模块；scope 空才列全部（同步用）。
	scopes := moduleScopes
	if validModuleScope(scope) {
		scopes = []string{scope}
	}
	items := []nativeModuleInfo{}
	for _, sc := range scopes {
		entries, err := os.ReadDir(engine.downloader.moduleScopeRoot(sc))
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		for _, entry := range entries {
		if !entry.IsDir() || strings.HasPrefix(entry.Name(), ".") {
			continue
		}
		dir := filepath.Join(engine.downloader.moduleScopeRoot(sc), entry.Name())
		manifestBytes, _ := os.ReadFile(filepath.Join(dir, moduleManifest))
		encrypted := isEncryptedModuleFile(manifestBytes)
		module, err := readModule(dir)
		if err != nil {
			items = append(items, nativeModuleInfo{ID: entry.Name(), Name: entry.Name(), Origin: engine.downloader.moduleOrigin(entry.Name()), Scope: sc, Encrypted: encrypted, Error: err.Error()})
			continue
		}
		info := moduleInfo(module.manifest)
		info.Installed = true
		info.Scope = sc
		info.Origin = engine.downloader.moduleOrigin(entry.Name())
		info.Encrypted = encrypted
		if !registeredProviderSource(module.manifest.ID) {
			info.Error = "模块未能加载，详见诊断日志"
		}
			items = append(items, info)
		}
	}
	return items, nil
}

func (engine *nativeEngine) prepareModule(ctx context.Context, file, address, indexed string, bundled bool, scope string) (nativeModuleInfo, error) {
	var raw []byte
	var err error
	switch {
	case indexed != "":
		raw, err = engine.indexedModulePackage(ctx, indexed, bundled)
	case address != "":
		raw, err = engine.downloadModulePackage(ctx, address)
	default:
		raw, err = readModulePackage(file)
	}
	if err != nil {
		return nativeModuleInfo{}, err
	}
	module, err := unpackModule(raw)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	if indexed != "" && module.manifest.ID != indexed {
		return nativeModuleInfo{}, fmt.Errorf("索引里的 %s 实际是模块 %s", indexed, module.manifest.ID)
	}
	if err := moduleConflict(module.manifest); err != nil {
		return nativeModuleInfo{}, err
	}
	folder := filepath.Join(engine.cacheDirectory, modulePackageFolder)
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return nativeModuleInfo{}, err
	}
	if entries, err := os.ReadDir(folder); err == nil {
		cutoff := time.Now().Add(-modulePackageTTL)
		for _, entry := range entries {
			if info, err := entry.Info(); err == nil && info.ModTime().Before(cutoff) {
				_ = os.Remove(filepath.Join(folder, entry.Name()))
			}
		}
	}
	token := make([]byte, 16)
	_, _ = rand.Read(token)
	info := moduleInfo(module.manifest)
	info.Bundled = isBundledModule(module.manifest.ID)
	// 按 prepare 路徑俾來源提示；商店閘門經伺服器下載會行 file 路徑，
	// 真正來源以 installModule 時 Dart 傳入的 origin 為準。
	switch {
	case bundled || info.Bundled:
		info.Origin = moduleOriginBuiltin
	case indexed != "":
		info.Origin = moduleOriginStore
	default:
		info.Origin = moduleOriginLocal
	}
	if manifestBytes, _, err := modulePackageFiles(raw); err == nil {
		info.Encrypted = isEncryptedModuleFile(manifestBytes)
	}
	info.Token = hex.EncodeToString(token)
	if err := os.WriteFile(filepath.Join(folder, info.Token+".zip"), raw, 0o600); err != nil {
		return nativeModuleInfo{}, err
	}
	info.Scope = normalizeModuleScope(scope, &module.manifest)
	if installed, err := readModule(filepath.Join(engine.downloader.moduleScopeRoot(info.Scope), module.manifest.ID)); err == nil {
		info.Installed, info.Previous = true, installed.manifest.Version
	}
	return info, nil
}

func (engine *nativeEngine) installModule(token string, origin string, scope string) (map[string]any, error) {
	// 注意：裝完／更新完，動作分派（app_runtime）會呼叫
	// clearSourceCatalogCache 清走該站源嘅目錄快取；直接呼叫
	// 呢個函數（例如測試）唔會自動清，須自行呼叫。
	if !modulePackageToken.MatchString(token) {
		return nil, errors.New("安装包已失效，请重新选择")
	}
	staged := filepath.Join(engine.cacheDirectory, modulePackageFolder, token+".zip")
	raw, err := os.ReadFile(staged)
	if err != nil {
		return nil, errors.New("安装包已失效，请重新选择")
	}
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	// 驗證用解密副本；寫盤用原始 bytes，密文檔案保持密文。
	plainManifest, plainCode, err := decryptModulePair(manifest, code)
	if err != nil {
		return nil, err
	}
	module, err := parseModule(plainManifest, plainCode)
	if err != nil {
		return nil, err
	}
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if err := moduleConflict(module.manifest); err != nil {
		return nil, err
	}
	id := module.manifest.ID
	scope = normalizeModuleScope(scope, &module.manifest)
	if err := d.writeModuleLocked(scope, id, manifest, code); err != nil {
		return nil, err
	}
	// 記錄安裝來源（同步同篩選功能只支援 store/builtin）。
	// sidecar 必須寫到：寫唔到就報錯等用戶重試，唔好留低
	// origin 空嘅模組漏出篩選。來源唔明當 local。
	if !validModuleOrigin(origin) {
		origin = moduleOriginLocal
	}
	if err := os.WriteFile(filepath.Join(d.moduleScopeRoot(scope), id, moduleOriginFile), []byte(origin), 0o600); err != nil {
		return nil, err
	}
	if err := d.markBundledRemoved(id, false); err != nil {
		return nil, err
	}
	_ = os.Remove(staged)
	d.replaceModuleLocked(scope, module)
	if !registeredProviderSource(id) {
		return nil, errors.New("模块已写入但未能加载，详见诊断日志")
	}
	return map[string]any{"source": id, "sources": engine.sourceList()}, nil
}

func (engine *nativeEngine) uninstallModule(name string, scope string) (map[string]any, error) {
	if name == "" || !filepath.IsLocal(name) || filepath.Base(name) != name || strings.HasPrefix(name, ".") {
		return nil, errors.New("模块标识无效")
	}
	// 内置模块随安装包派送，唔可以卸载（同步刪除計劃都唔會生效），
	// 用戶只可以喺模組頁停用。
	// 仓鼠：没有内置模块，全部可卸载；只删当前子软件那一份。
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if !validModuleScope(scope) {
		scope = d.moduleScopeOf(name)
	}
	scope = normalizeModuleScope(scope, nil)
	if err := os.RemoveAll(filepath.Join(d.moduleScopeRoot(scope), name)); err != nil {
		return nil, err
	}
	if err := d.markBundledRemoved(name, true); err != nil {
		return nil, err
	}
	d.reloadModuleLocked(scope, name)
	return map[string]any{"sources": engine.sourceList()}, nil
}

func (d *Downloader) writeModuleLocked(scope string, id string, manifest, code []byte) error {
	root := d.moduleScopeRoot(scope)
	if err := os.MkdirAll(root, 0o700); err != nil {
		return err
	}
	temporary := filepath.Join(root, "."+id+".installing")
	if err := os.RemoveAll(temporary); err != nil {
		return err
	}
	if err := os.MkdirAll(temporary, 0o700); err != nil {
		return err
	}
	defer os.RemoveAll(temporary)
	if err := os.WriteFile(filepath.Join(temporary, moduleManifest), manifest, 0o600); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(temporary, moduleEntry), code, 0o600); err != nil {
		return err
	}
	target := filepath.Join(root, id)
	if err := os.RemoveAll(target); err != nil {
		return err
	}
	return os.Rename(temporary, target)
}

func (engine *nativeEngine) downloadModulePackage(ctx context.Context, address string) ([]byte, error) {
	parsed, err := url.Parse(strings.TrimSpace(address))
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return nil, errors.New("请填写以 http:// 或 https:// 开头的安装包地址")
	}
	raw, err := engine.fetchLimited(ctx, parsed.String(), modulePackageBytes)
	if err != nil {
		return nil, fmt.Errorf("下载安装包失败：%w", err)
	}
	return raw, nil
}

func (engine *nativeEngine) fetchLimited(ctx context.Context, address string, limit int) ([]byte, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, errors.New("地址无效")
	}
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return nil, transportError(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", response.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(response.Body, int64(limit)+1))
	if err != nil {
		return nil, transportError(err)
	}
	if len(raw) > limit {
		if limit >= 1<<20 {
			return nil, fmt.Errorf("文件超过 %d MB", limit>>20)
		}
		return nil, fmt.Errorf("文件超过 %d KB", limit>>10)
	}
	return raw, nil
}

func readModulePackage(file string) ([]byte, error) {
	handle, err := os.Open(file)
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	defer handle.Close()
	raw, err := io.ReadAll(io.LimitReader(handle, modulePackageBytes+1))
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	if len(raw) > modulePackageBytes {
		return nil, fmt.Errorf("安装包超过 %d MB", modulePackageBytes>>20)
	}
	return raw, nil
}

func unpackModule(raw []byte) (*jsModule, error) {
	manifest, code, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	manifest, code, err = decryptModulePair(manifest, code)
	if err != nil {
		return nil, err
	}
	return parseModule(manifest, code)
}

func modulePackageFiles(raw []byte) (manifest, code []byte, err error) {
	archive, err := zip.NewReader(bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		return nil, nil, errors.New("安装包不是有效的 zip 文件")
	}
	files := map[string]*zip.File{}
	var prefixes []string
	for _, file := range archive.File {
		name := strings.TrimPrefix(strings.ReplaceAll(file.Name, `\`, "/"), "./")
		files[name] = file
		if name == moduleManifest {
			prefixes = append(prefixes, "")
		} else if folder, base := path.Split(name); base == moduleManifest && strings.Count(folder, "/") == 1 {
			prefixes = append(prefixes, folder)
		}
	}
	if len(prefixes) != 1 {
		return nil, nil, fmt.Errorf("安装包根目录或唯一的文件夹里应有 %s 和 %s", moduleManifest, moduleEntry)
	}
	if manifest, err = readPackageFile(files[prefixes[0]+moduleManifest], moduleManifestBytes); err != nil {
		return nil, nil, err
	}
	if code, err = readPackageFile(files[prefixes[0]+moduleEntry], moduleEntryBytes); err != nil {
		return nil, nil, err
	}
	return manifest, code, nil
}

func readPackageFile(file *zip.File, limit int) ([]byte, error) {
	if file == nil {
		return nil, fmt.Errorf("安装包里缺少 %s", moduleEntry)
	}
	if file.UncompressedSize64 > uint64(limit) {
		return nil, fmt.Errorf("%s 超过 %d KB", path.Base(file.Name), limit>>10)
	}
	reader, err := file.Open()
	if err != nil {
		return nil, fmt.Errorf("无法解压 %s", path.Base(file.Name))
	}
	defer reader.Close()
	data, err := io.ReadAll(io.LimitReader(reader, int64(limit)+1))
	if err != nil {
		return nil, fmt.Errorf("无法解压 %s", path.Base(file.Name))
	}
	if len(data) > limit {
		return nil, fmt.Errorf("%s 超过 %d KB", path.Base(file.Name), limit>>10)
	}
	return data, nil
}

// moduleFiltersAllowed（engine 版）：origin 明確 store/builtin 照
// downloader 版；origin 空（舊安裝冇 sidecar）按商店索引推斷，
// 同 Dart 篩選／同步語義一致。索引 id 快取 30 分鐘；攞唔到
// 索引用舊快取，冇快取拒——本地模組漏 origin 唔漏篩選。
func (engine *nativeEngine) moduleFiltersAllowed(ctx context.Context, id string) bool {
	if engine.downloader.moduleFiltersAllowed(id) {
		return true
	}
	if engine.downloader.moduleOrigin(id) != "" {
		return false
	}
	engine.storeIDsMu.Lock()
	defer engine.storeIDsMu.Unlock()
	if engine.storeIDs == nil || time.Since(engine.storeIDsAt) > 30*time.Minute {
		// 線上索引只經同步伺服器派，核心攞唔到：推斷淨認內置
		// 清單（公開鏡像已刪，舊行為實際都係 404 跌返呢度）。
		entries := bundledIndexEntries()
		ids := make(map[string]bool, len(entries))
		for _, entry := range entries {
			ids[entry.ID] = true
		}
		engine.storeIDs = ids
		engine.storeIDsAt = time.Now()
	}
	return engine.storeIDs[id]
}
