package core

import (
	"context"
	"errors"
	"strings"
)

func (engine *nativeEngine) sourceDevices(ctx context.Context, source string, register bool) (map[string]any, error) {
	if !nativeSourceAvailable(source) {
		return map[string]any{"ready": true}, nil
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return map[string]any{"ready": true}, nil
	}
	devices, ok := providerAs[DeviceProvider](p)
	if !ok {
		return map[string]any{"ready": true}, nil
	}
	ready, err := devices.Devices(ctx, register)
	if err != nil {
		return nil, err
	}
	if register {
		engine.mu.Lock()
		engine.commitProviderStateLocked(source)
		err := engine.writeCatalogDiskLocked()
		engine.mu.Unlock()
		if err != nil {
			return nil, err
		}
	}
	return map[string]any{"ready": ready}, nil
}

func (engine *nativeEngine) sourceAccount(ctx context.Context, source, command string, payload []byte) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	account, ok := providerAs[AccountProvider](p)
	if !ok {
		return nil, errNativeBuildSource
	}
	result, err := account.Account(ctx, command, payload)
	if err == nil {
		switch strings.TrimSpace(command) {
		case "setCookies", "clearCookies", "login", "logout":
			// fix15：登入／登出前後內容唔同（預告片、登入
			// 專屬分類、排行榜 hasMore），目錄快取（15 分鐘
			// fresh＋落盤）唔清會繼續出登入前結果，用戶以為
			// 登入冇效。只清呢個站源，唔郁其他源。
			engine.clearSourceCatalogCache(source)
		case "legacyCachePurgeInit":
			// fix23 首次入 tab：舊版共用
			// javbus 目錄快取可能混入 avbase 條目（fix22
			// 真機實證），JS 回 purgeCache 先清呢個站源
			// 一次；之後兩源快取各自保留、互不覆蓋。
			if fields, ok := result.(map[string]any); ok &&
				fields["purgeCache"] == true {
				engine.clearSourceCatalogCache(source)
			}
		}
	}
	return result, err
}

// authQr 取掃碼登入二維碼：模組須申報 "account" 能力＋導出
// authQr()，否則回 errNativeBuildSource（模組未導出函數時
// 係 goja「模組未導出函數 authQr」錯誤）。
func (engine *nativeEngine) authQr(ctx context.Context, source string) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	qr, ok := providerAs[QrAuthProvider](p)
	if !ok {
		return nil, errNativeBuildSource
	}
	return qr.AuthQr(ctx)
}

// authQrPoll 輪詢掃碼狀態（token 由 authQr 回傳）。
func (engine *nativeEngine) authQrPoll(ctx context.Context, source, token string) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	qr, ok := providerAs[QrAuthProvider](p)
	if !ok {
		return nil, errNativeBuildSource
	}
	return qr.AuthQrPoll(ctx, token)
}

// authQrCancel 取消掃碼（模組未導出 authQrCancel 時吞掉錯誤，
// 關閉對話框唔應因此失敗）。
func (engine *nativeEngine) authQrCancel(ctx context.Context, source, token string) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	qr, ok := providerAs[QrAuthProvider](p)
	if !ok {
		return nil, errNativeBuildSource
	}
	_ = qr.AuthQrCancel(ctx, token)
	return map[string]any{"ok": true}, nil
}

// detailAction 執行模組申報的詳情頁自訂動作：來源由 drama id
// 推斷（跟 libraryWrite 一致），動作標識經 input.Command 傳入。
func (engine *nativeEngine) detailAction(ctx context.Context, input nativeInput) (any, error) {
	source, _, valid := SplitProviderDramaID(input.Drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	actioner, ok := p.(DetailActioner)
	if !ok {
		return nil, errNativeBuildSource
	}
	result, err := actioner.DetailAction(ctx, strings.TrimSpace(input.Command), input.Drama)
	if err != nil {
		return nil, err
	}
	return result, nil
}

// relatedVersions 問同一模組攞同一番號嘅唔同版本：來源由
// drama id 推斷（跟 detailAction 一致）。模組未申報
// sameCodeVersions、未導出 relatedVersions、或者呼叫出錯，
// 一律回空清單唔拋錯。回傳前做三重防禦：冇 id／冇標題嘅項
// 丟走、當前呢項（同 id）濾走、id 冇來源前綴嘅補返當前來源
// 前綴（否則前端開唔到詳情頁）。
func (engine *nativeEngine) relatedVersions(ctx context.Context, input nativeInput) (any, error) {
	source, _, valid := SplitProviderDramaID(input.Drama.ID)
	if !valid {
		source = nativeActionSource(input)
		if !nativeSourceAvailable(source) {
			return map[string]any{"items": []LibraryDrama{}}, nil
		}
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return map[string]any{"items": []LibraryDrama{}}, nil
	}
	versions, ok := p.(RelatedVersionsProvider)
	if !ok {
		return map[string]any{"items": []LibraryDrama{}}, nil
	}
	items, err := versions.RelatedVersions(ctx, input.Drama)
	if err != nil {
		return map[string]any{"items": []LibraryDrama{}}, nil
	}
	out := []LibraryDrama{}
	for _, item := range items {
		if strings.TrimSpace(item.ID) == "" {
			continue
		}
		if _, _, ok := SplitProviderDramaID(item.ID); !ok {
			item.ID = source + ":" + strings.TrimSpace(item.ID)
		}
		normalized := NativeNormalize(item)
		if normalized.ID == input.Drama.ID || strings.TrimSpace(normalized.Title) == "" {
			continue
		}
		out = append(out, normalized)
	}
	return map[string]any{"items": out}, nil
}
