package core

import (
	"os"
	"path/filepath"
	"strings"
)

// 仓鼠：子软件源物理分开存放。每个子软件一个独立目录：
//   modules/video/<id>   仓鼠影视
//   modules/comic/<id>   仓鼠漫画
//   modules/music/<id>   仓鼠音乐（预留）
//   modules/novel/<id>   仓鼠小说（预留）
//   modules/live/<id>    仓鼠直播（预留）
//   modules/anime/<id>       仓鼠动漫
//   modules/shortdrama/<id>  仓鼠短剧
// 导入到哪边就只存在哪边；卸载/排序/代理都按 scope 隔离。
// 旧版平铺在 modules/<id> 的已安装模块，首次加载时按 manifest
// comic 申報迁移到 comic、其余到 video，不丢数据。

const (
	moduleScopeVideo      = "video"
	moduleScopeComic      = "comic"
	moduleScopeMusic      = "music"
	moduleScopeNovel      = "novel"
	moduleScopeLive       = "live"
	moduleScopeAnime      = "anime"
	moduleScopeShortDrama = "shortdrama"
)

// moduleScopes 是全部子软件命名空间（迁移/扫描时逐个处理）。
// 动漫/短剧排在最后：同 id 模块在多个 scope 各有一份时，
// 注册表以后扫到的为准（与旧 video→comic 的既有次序一致，
// 不改变旧 scope 之间的覆盖关系）。
var moduleScopes = []string{
	moduleScopeVideo,
	moduleScopeComic,
	moduleScopeMusic,
	moduleScopeNovel,
	moduleScopeLive,
	moduleScopeAnime,
	moduleScopeShortDrama,
}

func validModuleScope(scope string) bool {
	for _, known := range moduleScopes {
		if scope == known {
			return true
		}
	}
	return false
}

// normalizeModuleScope：调用方给了合法 scope 就用它（导入到哪边
// 存哪边）；没给时按 manifest 申報推断（comic→漫画，其余影视），
// 与旧数据迁移规则一致。
func normalizeModuleScope(scope string, manifest *ModuleManifest) string {
	scope = strings.ToLower(strings.TrimSpace(scope))
	if validModuleScope(scope) {
		return scope
	}
	if manifest != nil && manifest.Comic {
		return moduleScopeComic
	}
	return moduleScopeVideo
}

func (d *Downloader) moduleScopeRoot(scope string) string {
	return filepath.Join(d.moduleRoot(), normalizeModuleScope(scope, nil))
}

// moduleScopeOf 返回已安装模块所在的 scope；各 scope 都没有回空。
func (d *Downloader) moduleScopeOf(id string) string {
	for _, scope := range moduleScopes {
		if info, err := os.Stat(filepath.Join(d.moduleScopeRoot(scope), id)); err == nil && info.IsDir() {
			return scope
		}
	}
	return ""
}

// migrateLegacyModulesLocked 把旧版平铺 modules/<id> 迁移进
// scope 目录。调用方须持有 loadedModules 锁。
func (d *Downloader) migrateLegacyModulesLocked() {
	entries, err := os.ReadDir(d.moduleRoot())
	if err != nil {
		return
	}
	for _, entry := range entries {
		name := entry.Name()
		if !entry.IsDir() || strings.HasPrefix(name, ".") || validModuleScope(name) {
			continue
		}
		legacy := filepath.Join(d.moduleRoot(), name)
		if _, err := os.Stat(filepath.Join(legacy, moduleManifest)); err != nil {
			continue
		}
		scope := moduleScopeVideo
		if module, err := readModule(legacy); err == nil && module.manifest.Comic {
			scope = moduleScopeComic
		}
		root := d.moduleScopeRoot(scope)
		if err := os.MkdirAll(root, 0o700); err != nil {
			d.recordModuleFailure(name, err)
			continue
		}
		target := filepath.Join(root, name)
		if _, err := os.Stat(target); err == nil {
			// scope 里已有同名模块：旧平铺副本改隐藏名保留，
			// 不覆盖、不加载，避免丢数据也避免重复注册。
			_ = os.Rename(legacy, filepath.Join(d.moduleRoot(), ".legacy-"+name))
			continue
		}
		if err := os.Rename(legacy, target); err != nil {
			d.recordModuleFailure(name, err)
		}
	}
}
