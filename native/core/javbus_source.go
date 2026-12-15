package core

import (
	_ "embed"
	"encoding/json"
	"strings"
	"time"
)

// 日本AV 資料源：核心內建、tabOnly，JavDB 做主路
// （id=javbus，javbus/main.js：列表／詳情／女優／
// 排行榜／搜尋／登入），封面同劇照按番號查 avbase
// 官網無水印圖，預告片行 JavTrailers／MGS。唔落盤
// 做模組目錄、唔入 modules() 清單。只做 metadata，
// 唔抽磁力、唔播放（JS resolveMedia 直接 throw）。

//go:embed javbus/main.js
var javBusScript string

const javBusSourceID = "javbus"

// isJavBusSource 判斷日本AV內建源：origin 當 builtin、
// 封面 referer/key 特例用。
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
		Description: "日本AV 资料（JavDB，只做资料展示，不提供播放）",
		Runtime:     moduleRuntimeJS,
		API:         moduleAPIVersion,
		Hosts: []string{"javbus.com", "www.javbus.com", "javdb.com", "javdb581.com", "javdb582.com", "c0.jdbstatic.com",
			"www.avbase.net", "avbase.net",
			"pics.dmm.co.jp", "awsimgsrc.dmm.co.jp", "api.video.dmm.co.jp",
			"image.mgstage.com", "media.javtrailers.com",
			"sample.mgstage.com",
			"cc3001.dmm.co.jp", "tencc3001.dmm.co.jp",
			"www.caribbeancom.com", "smovie.caribbeancom.com",
			"www.1pondo.tv", "smovie.1pondo.tv",
			"www.10musume.com", "smovie.10musume.com",
			"www.pacopacomama.com", "smovie.pacopacomama.com",
			"fc2db.net", "img.fc2db.net",
			"sample.heyzo.com", "my.cdn.tokyo-hot.com",
			"sample.heydouga.com", "adult.contents.fc2.com",
			"sync.happyav.eu.org"},
		Capabilities: []string{"search", "metadata", "account"},
		AuthURL:      "https://javdb.com/login",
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
		MetadataOnly:      true,
	}
	raw, err := json.Marshal(manifest)
	if err != nil {
		return nil, err
	}
	return parseModule(raw, []byte(javBusScript))
}

// registerJavBusSource 註冊（或原子 Replace）日本AV
// 內建源。核心內建源係權威：就算用戶側載咗同名模組都
// 直接 Replace 接管。冷啟動同 setModuleKey 重載模組後
// 都要行一次。
func (engine *nativeEngine) registerJavBusSource() {
	for _, build := range []func() (*jsModule, error){
		javBusModule,
	} {
		module, err := build()
		if err != nil {
			engine.downloader.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "error", Event: "javbus_source", Source: javBusSourceID, Message: err.Error()})
			continue
		}
		Replace(module.descriptor(), module.provider)
	}
}
