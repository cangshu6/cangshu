package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"regexp"
	"strings"
	"time"
)

const (
	moduleIndexFormat = 1
	moduleIndexBytes  = 1 << 20
	// 單個鏡像請求上限：慢網絡/慢裝置下 4 MB main.js 需時較長，
	// 俾 30 秒；逐鏡像重試總時長由 dispatch ctx（170 秒）封頂。
	moduleFetchTimeout = 30 * time.Second
)

var (
	moduleIndexAddresses = []string{
		"https://raw.githubusercontent.com/linghao96/linghaoapp/main/linghaoapp.json",
		"https://cdn.jsdelivr.net/gh/linghao96/linghaoapp@main/linghaoapp.json",
		"https://fastly.jsdelivr.net/gh/linghao96/linghaoapp@main/linghaoapp.json",
		"https://testingcf.jsdelivr.net/gh/linghao96/linghaoapp@main/linghaoapp.json",
		"https://gh-proxy.org/https://raw.githubusercontent.com/linghao96/linghaoapp/main/linghaoapp.json",
		"https://gh-proxy.com/https://raw.githubusercontent.com/linghao96/linghaoapp/main/linghaoapp.json",
		"https://edgeone.gh-proxy.org/https://raw.githubusercontent.com/linghao96/linghaoapp/main/linghaoapp.json",
		"https://ghfast.top/https://raw.githubusercontent.com/linghao96/linghaoapp/main/linghaoapp.json",
	}
	moduleFileAddresses = []string{
		"https://raw.githubusercontent.com/%s/%s/%s",
		"https://cdn.jsdelivr.net/gh/%s@%s/%s",
		"https://fastly.jsdelivr.net/gh/%s@%s/%s",
		"https://testingcf.jsdelivr.net/gh/%s@%s/%s",
		"https://gh-proxy.org/https://raw.githubusercontent.com/%s/%s/%s",
		"https://gh-proxy.com/https://raw.githubusercontent.com/%s/%s/%s",
		"https://edgeone.gh-proxy.org/https://raw.githubusercontent.com/%s/%s/%s",
		"https://ghfast.top/https://raw.githubusercontent.com/%s/%s/%s",
	}
	moduleIndexRepo = regexp.MustCompile(`^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$`)
	moduleIndexTag  = regexp.MustCompile(`^(v\d+\.\d+\.\d+|main)$`)
	moduleIndexHash = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

type moduleIndexEntry struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Version     string `json:"version"`
	Description string `json:"description"`
	API         int    `json:"api"`
	Adult       bool   `json:"adult"`
	Comic       bool   `json:"comic"`
	Image       bool   `json:"image"`
	Novel       bool   `json:"novel"`
	ShortDrama  bool   `json:"shortDrama"`
	ShortVideo  bool   `json:"shortVideo"`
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

func (engine *nativeEngine) moduleIndex(ctx context.Context) ([]moduleIndexEntry, int, error) {
	var failures []string
	for mirror, address := range moduleIndexAddresses {
		raw, err := engine.fetchModuleResource(ctx, address, moduleIndexBytes)
		if err == nil {
			var entries []moduleIndexEntry
			if entries, err = parseModuleIndex(raw); err == nil {
				return entries, mirror, nil
			}
		}
		failures = append(failures, err.Error())
	}
	return nil, 0, fmt.Errorf("读取模块索引失败：%s", strings.Join(failures, "；"))
}

func (engine *nativeEngine) moduleStore(ctx context.Context) (map[string]any, error) {
	entries, _, err := engine.moduleIndex(ctx)
	bundled := bundledIndexEntries()
	if err != nil && len(bundled) == 0 {
		return nil, err
	}
	items := append(bundled, entries...)
	result := map[string]any{"items": items}
	if err != nil {
		result["warning"] = err.Error()
	}
	return result, nil
}

func (engine *nativeEngine) indexedModulePackage(ctx context.Context, id string, bundled bool) ([]byte, error) {
	if bundled {
		modules, _ := readBundledModules()
		if modules[id].raw == nil {
			return nil, fmt.Errorf("安装包没有内置 %s", id)
		}
		return zipModuleFiles(modules[id].raw, modules[id].code)
	}
	entries, mirror, err := engine.moduleIndex(ctx)
	if err != nil {
		return nil, err
	}
	for _, entry := range entries {
		if entry.ID != id {
			continue
		}
		// 凌浩影视仓库以 zip 包形式发布模块：<id>.zip 内含
		// manifest.json + main.js，下载后逐文件校验 sha256。
		archive, err := engine.fetchIndexedZip(ctx, entry, mirror)
		if err != nil {
			return nil, err
		}
		return archive, nil
	}
	return nil, fmt.Errorf("模块索引里没有 %s", id)
}


func (engine *nativeEngine) fetchIndexedZip(ctx context.Context, entry moduleIndexEntry, mirror int) ([]byte, error) {
	var failures []string
	for offset := range moduleFileAddresses {
		pattern := moduleFileAddresses[(mirror+offset)%len(moduleFileAddresses)]
		data, err := engine.fetchModuleResource(ctx, fmt.Sprintf(pattern, entry.Repo, entry.Tag, entry.ID+".zip"), moduleEntryBytes)
		if err == nil {
			if verifyErr := verifyModuleZip(data, entry); verifyErr == nil {
				return data, nil
			} else {
				err = verifyErr
			}
		}
		failures = append(failures, err.Error())
	}
	return nil, fmt.Errorf("下载 %s 失败：%s", entry.Name, strings.Join(failures, "；"))
}

func verifyModuleZip(data []byte, entry moduleIndexEntry) error {
	reader, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return errors.New("模块包格式无效")
	}
	for _, name := range []string{moduleManifest, moduleEntry} {
		want := entry.SHA256[name]
		if want == "" {
			continue
		}
		found := false
		for _, file := range reader.File {
			if file.Name != name {
				continue
			}
			found = true
			stream, err := file.Open()
			if err != nil {
				return err
			}
			content, err := io.ReadAll(io.LimitReader(stream, moduleEntryBytes+1))
			stream.Close()
			if err != nil {
				return err
			}
			sum := sha256.Sum256(content)
			if hex.EncodeToString(sum[:]) != want {
				return errors.New("文件校验不符")
			}
		}
		if !found {
			return fmt.Errorf("模块包缺少 %s", name)
		}
	}
	return nil
}

func (engine *nativeEngine) fetchIndexedFile(ctx context.Context, entry moduleIndexEntry, mirror int, name string, limit int) ([]byte, error) {
	var failures []string
	for offset := range moduleFileAddresses {
		pattern := moduleFileAddresses[(mirror+offset)%len(moduleFileAddresses)]
		data, err := engine.fetchModuleResource(ctx, fmt.Sprintf(pattern, entry.Repo, entry.Tag, name), limit)
		if err == nil {
			sum := sha256.Sum256(data)
			if hex.EncodeToString(sum[:]) == entry.SHA256[name] {
				return data, nil
			}
			err = errors.New("文件校验不符")
		}
		failures = append(failures, err.Error())
	}
	return nil, fmt.Errorf("下载 %s 的 %s 失败：%s", entry.Name, name, strings.Join(failures, "；"))
}

func (engine *nativeEngine) fetchModuleResource(ctx context.Context, address string, limit int) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, moduleFetchTimeout)
	defer cancel()
	return engine.fetchLimited(ctx, address, limit)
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
