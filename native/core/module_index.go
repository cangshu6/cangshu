package core

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"strings"
)

const (
	moduleIndexFormat = 1
	moduleIndexBytes  = 1 << 20
	// 線上倉庫只經同步伺服器派（repo 已轉私有，舊公開鏡像
	// fallback 全數失效兼洩露帳號路徑，已刪除）。核心呢邊
	// 攞唔到線上索引嗰陣淨俾內置清單＋通用文案。
	moduleStoreIndexWarning = "讀取模組索引失敗，請檢查網絡後重試"
)

var (
	moduleIndexRepo = regexp.MustCompile(`^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$`)
	moduleIndexTag  = regexp.MustCompile(`^v\d+\.\d+\.\d+$`)
	moduleIndexHash = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

type moduleIndexEntry struct {
	ID            string `json:"id"`
	Name          string `json:"name"`
	Version       string `json:"version"`
	Description   string `json:"description"`
	API           int    `json:"api"`
	Adult         bool   `json:"adult"`
	Comic         bool   `json:"comic"`
	Image         bool   `json:"image"`
	Novel         bool   `json:"novel"`
	ShortDrama    bool   `json:"shortDrama"`
	HasShortDrama bool   `json:"hasShortDrama"`
	ShortVideo    bool   `json:"shortVideo"`
	// SameCodeVersions 是商店索引 mirror 嘅 manifest
	// sameCodeVersions 申報（同一番號有多個版本）。
	SameCodeVersions bool              `json:"sameCodeVersions"`
	Repo             string            `json:"repo"`
	Tag              string            `json:"tag"`
	SHA256           map[string]string `json:"sha256"`
	Bundled          bool              `json:"bundled,omitempty"`
}

func (entry moduleIndexEntry) usable() bool {
	return entry.API == moduleAPIVersion && moduleIDPattern.MatchString(entry.ID) && strings.TrimSpace(entry.Name) != "" &&
		moduleIndexRepo.MatchString(entry.Repo) && moduleIndexTag.MatchString(entry.Tag) &&
		moduleIndexHash.MatchString(entry.SHA256[moduleManifest]) && moduleIndexHash.MatchString(entry.SHA256[moduleEntry])
}

func parseModuleIndex(raw []byte) ([]moduleIndexEntry, error) {
	var index struct {
		Format  int                `json:"format"`
		Modules []moduleIndexEntry `json:"modules"`
	}
	if err := json.Unmarshal(raw, &index); err != nil {
		return nil, errors.New("索引格式无效")
	}
	if index.Format != moduleIndexFormat {
		return nil, fmt.Errorf("索引格式为第 %d 版，请更新应用", index.Format)
	}
	entries := []moduleIndexEntry{}
	for _, entry := range index.Modules {
		if entry.usable() {
			entries = append(entries, entry)
		}
	}
	return entries, nil
}

// moduleStore 淨回內置清單＋通用 warning：線上索引由 Dart
// StoreGate 經同步伺服器攞，核心唔再試任何公開鏡像。
func (engine *nativeEngine) moduleStore(_ context.Context) (map[string]any, error) {
	return map[string]any{
		"items":   bundledIndexEntries(),
		"warning": moduleStoreIndexWarning,
	}, nil
}

func (engine *nativeEngine) indexedModulePackage(_ context.Context, id string, bundled bool) ([]byte, error) {
	if bundled {
		modules, _ := readBundledModules()
		if modules[id].raw == nil {
			return nil, fmt.Errorf("安装包没有内置 %s", id)
		}
		return zipModuleFiles(modules[id].raw, modules[id].code)
	}
	// 非內置模組要經同步伺服器下載（StoreGate），核心冇公開
	// 倉庫路徑；行到呢度即係伺服器嗰邊攞唔到，出通用文案。
	return nil, errors.New(moduleStoreIndexWarning)
}

func zipModuleFiles(manifest, code []byte) ([]byte, error) {
	var buffer bytes.Buffer
	archive := zip.NewWriter(&buffer)
	for _, file := range []struct {
		name string
		data []byte
	}{{moduleManifest, manifest}, {moduleEntry, code}} {
		writer, err := archive.Create(file.name)
		if err != nil {
			return nil, err
		}
		if _, err := writer.Write(file.data); err != nil {
			return nil, err
		}
	}
	if err := archive.Close(); err != nil {
		return nil, err
	}
	return buffer.Bytes(), nil
}
