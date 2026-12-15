package core

import (
	_ "embed"
	"encoding/json"
	"strings"
	"time"
)

// JavBus 日本AV 資料源：核心內建、tabOnly。仿 MacCMS 動態註冊
// （maccms_sources.go）：Go embed 一份 javbus/main.js，註冊 id=javbus
// 嘅 provider 入站源註冊表；唔落盤做模組目錄、唔入 modules()
// 清單、模組頁唔會出現。前端靠 source list 嘅 tabOnly 標記將佢
// 放去專屬 tab，唔入探索頁來源清單。只做 metadata，唔抽磁力、
// 唔播放（JS resolveMedia 直接 throw，download 申報 false）。

//go:embed javbus/main.js
var javBusScript string

const javBusSourceID = "javbus"

// isJavBusSource 俾同步/排除等特例用（仿 isMacCmsSource）：
// JavBus 係第一方內建源，origin 當 builtin；追劇/歷史同步嗰邊
// Dart 會再跟進，Go 側先提供判斷 helper。
func isJavBusSource(id string) bool {
	return strings.EqualFold(strings.TrimSpace(id), javBusSourceID)
}

func javBusModule() (*jsModule, error) {
	adult := true
	download := false
	manifest := ModuleManifest{
		ID:          javBusSourceID,
		Name:        "日本AV",
		Version:     "1.0.0",
		Description: "日本AV 资料（avbase 试用版，可切回 JavDB，只做资料展示，不提供播放）",
		Runtime:     moduleRuntimeJS,
		API:         moduleAPIVersion,
		// allowsHost 係 exact match：www.javbus.com 必須逐字申報，
		// 淨係 javbus.com 會擋晒所有 fetch。
		Hosts: []string{"javbus.com", "www.javbus.com", "javdb.com", "javdb581.com", "javdb582.com", "c0.jdbstatic.com",
			// fix11 官網直鏈：DMM 劇照/預告片探測、無碼製作商官網。
			"pics.dmm.co.jp", "awsimgsrc.dmm.co.jp", "api.video.dmm.co.jp",
			"cc3001.dmm.co.jp", "tencc3001.dmm.co.jp",
			"www.caribbeancom.com", "smovie.caribbeancom.com",
			"www.1pondo.tv", "smovie.1pondo.tv",
			// fix13 無碼分流補 10musume／pacopacomama。
			"www.10musume.com", "smovie.10musume.com",
			"www.pacopacomama.com", "smovie.pacopacomama.com",
			// fix18 自家中間層 API（sync 域名 /javdb/* 路由代理）。
			"sync.happyav.eu.org",
			// fix22 avbase 版：列表／詳情／女優直連、官網圖、
			// JavTrailers 預告片鏡像、MGS 樣片直連。
			"www.avbase.net", "avbase.net", "image.mgstage.com",
			"media.javtrailers.com", "sample.mgstage.com"},
		Capabilities: []string{"search", "metadata", "account"},
		// 登入跟其他模組同一套申報（fix14）：browser 手動保存
		// （用戶喺 WebView 登入 JavDB 後撳保存，cookie 經
		// account("setCookies") 交回內建 JS 存本機）；唔登記
		// 橋接——直連帶 cookie 就攞到登入內容，橋接串行抓頁
		// 只會拖慢。登入入口喺日本AV tab 頂部，唔入模組頁／
		// 登入中心（tabOnly 源唔入 modules 清單）。
		AuthURL: "https://javdb.com/login",
		Auth: &ModuleAuth{
			Type:     "browser",
			URL:      "https://javdb.com/login",
			SaveMode: "manual",
			Label:    "登录",
		},
		Adult:             &adult,
		AllowEmptyCatalog: true,
		BaseURL:           "https://javdb.com",
		CoverAlign:        "right",
		Download:          &download,
		TabOnly:           true,
		// 只做資料、唔播放：detail chapters 為空係正常，唔好俾
		// nativeDetail 嘅「冇可播放分集」守衛擋走（列表入到、
		// 詳情永遠失敗嘅根因）。
		MetadataOnly: true,
	}
	raw, err := json.Marshal(manifest)
	if err != nil {
		return nil, err
	}
	return parseModule(raw, []byte(javBusScript))
}

// registerJavBusSource 註冊（或原子 Replace）JavBus 源。核心內建
// 源係權威：就算用戶側載咗同名模組都直接 Replace 接管，唔俾
// tab 因為一個同名模組消失。冷啟動同 setModuleKey 重載模組後
// 都要行一次（loadModules 尾段註銷已刪模組時可能連帶註銷）。
func (engine *nativeEngine) registerJavBusSource() {
	module, err := javBusModule()
	if err != nil {
		engine.downloader.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "error", Event: "javbus_source", Source: javBusSourceID, Message: err.Error()})
		return
	}
	Replace(module.descriptor(), module.provider)
}
