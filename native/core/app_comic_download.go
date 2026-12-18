package core

import (
	"archive/zip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// 漫畫下載：enqueue 時即刻經模組 ComicPages() 攞齊頁圖清單（簽名 URL
// 會過期，唔可以等到真正下載先攞），逐頁經 downloadWithRetry +
// processComicImage（含 bands 還原）寫入 <jobDir>/pages/0001.jpg…，
// 完成後寫 manifest.json。進度以頁數計（pagesDone/pagesTotal）。
// 任務共用影片下載的暫停/繼續/刪除/併發/批次控制。

const nativeComicKind = "comic"

type nativeComicManifestPage struct {
	File   string `json:"file"`
	Width  int    `json:"width"`
	Height int    `json:"height"`
}

type nativeComicManifest struct {
	Pages []nativeComicManifestPage `json:"pages"`
}

func comicPageFileName(index int) string {
	return fmt.Sprintf("%04d.jpg", index+1)
}

func (manager *nativeDownloads) comicPagesDir(job nativeDownloadJob) string {
	return filepath.Join(manager.jobDirectory(job), "pages")
}

func (manager *nativeDownloads) fetchComicPages(ctx context.Context, drama LibraryDrama, chapter Chapter, index int) ([]ComicPage, error) {
	source, _, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效，请刷新剧库")
	}
	p, ok := manager.engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	comic, ok := providerAs[ComicProvider](p)
	if !ok {
		return nil, errors.New("该站源不支持漫画下载")
	}
	task := Task{DramaID: drama.ID, DramaTitle: drama.Title, Chapter: chapter, Index: index, Total: drama.Episodes}
	pages, err := comic.ComicPages(ctx, task)
	if err != nil {
		return nil, err
	}
	if len(pages) == 0 {
		return nil, errors.New("该章节暂时没有可下载的页面")
	}
	if len(pages) > 2000 {
		return nil, errors.New("该章节页数过多，暂时无法下载")
	}
	return pages, nil
}

func (manager *nativeDownloads) enqueueComic(ctx context.Context, input nativeInput) (int, error) {
	if !nativeDramaAvailable(input.Drama) {
		return 0, errNativeBuildSource
	}
	if _, _, valid := SplitProviderDramaID(input.Drama.ID); !valid {
		return 0, errors.New("剧集信息无效")
	}
	if len(input.Entries) == 0 || len(input.Entries) > 500 {
		return 0, errors.New("请选择 1 至 500 话加入下载")
	}
	for _, entry := range input.Entries {
		if !nativeChapterAvailable(input.Drama, entry.Chapter) {
			return 0, errNativeBuildSource
		}
		if entry.Index < 1 || entry.Index > 100000 {
			return 0, errors.New("下载话数无效")
		}
	}
	// 先攞齊頁圖清單（簽名 URL 過期前），之後先入鎖建任務。
	fetched := make(map[int][]ComicPage, len(input.Entries))
	for _, entry := range input.Entries {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		manager.mu.Lock()
		existing := manager.jobs[nativeDownloadID(input.Drama.ID, entry.Index)]
		skip := existing != nil && existing.Kind == nativeComicKind &&
			!(input.Force && (existing.State == "failed" ||
				existing.State == "completed" && !manager.comicFilesValid(*existing)))
		manager.mu.Unlock()
		if skip {
			continue
		}
		pages, err := manager.fetchComicPages(ctx, input.Drama, entry.Chapter, entry.Index)
		if err != nil {
			return 0, err
		}
		fetched[entry.Index] = pages
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.moving {
		return 0, errors.New("下载目录正在迁移或队列已关闭，请稍后重试")
	}
	if manager.loadErr != nil {
		return 0, manager.loadErr
	}
	added := []string{}
	previous := map[string]nativeDownloadRecord{}
	repaired := 0
	tasks := manager.unarchivedCountLocked()
	rollback := func() {
		for id, old := range previous {
			*manager.jobs[id] = old
		}
		for _, id := range added {
			delete(manager.jobs, id)
		}
	}
	for _, entry := range input.Entries {
		id := nativeDownloadID(input.Drama.ID, entry.Index)
		if existing := manager.jobs[id]; existing != nil {
			if existing.Kind != nativeComicKind {
				continue
			}
			if input.Force && (existing.State == "failed" ||
				existing.State == "completed" && !manager.comicFilesValid(*existing)) {
				if existing.Archived {
					if tasks >= 5000 {
						rollback()
						return 0, errors.New("下载任务已满，请先清理已完成任务")
					}
					tasks++
				}
				if _, changed := previous[id]; !changed {
					previous[id] = *existing
				}
				repaired++
				existing.Drama = MergeNativeDrama(existing.Drama, input.Drama)
				existing.Chapter = entry.Chapter
				if pages, ok := fetched[entry.Index]; ok {
					existing.ComicPages = pages
					existing.PagesTotal = len(pages)
					existing.PagesDone = 0
					existing.Bytes = 0
					existing.Progress = 0
				}
				existing.State, existing.Error, existing.Archived = "queued", "", false
			}
			continue
		}
		if tasks >= 5000 {
			rollback()
			return 0, errors.New("下载记录已满，请清理不再需要的任务")
		}
		pages := fetched[entry.Index]
		manager.jobs[id] = &nativeDownloadRecord{
			nativeDownloadJob: nativeDownloadJob{
				ID: id, Drama: input.Drama, Chapter: entry.Chapter, Index: entry.Index,
				Kind: nativeComicKind, PagesTotal: len(pages),
				State: "queued", Created: time.Now().UnixMilli()},
			ComicPages: pages,
		}
		if manager.bySource {
			manager.jobs[id].Folder = input.Drama.Source + "/" + id
		}
		added = append(added, id)
		tasks++
	}
	if err := manager.saveLocked(); err != nil {
		rollback()
		return 0, err
	}
	manager.scheduleLocked()
	return len(added) + repaired, nil
}

func (manager *nativeDownloads) comicProgress(id string, done, total int, bytes int64) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	job := manager.jobs[id]
	if job == nil || job.State != "downloading" {
		return
	}
	job.PagesDone, job.PagesTotal, job.Bytes = done, total, bytes
	if total > 0 {
		job.Progress = float64(done) / float64(total)
	}
	if time.Since(manager.lastSaved) >= time.Second {
		_ = manager.saveLocked()
	}
}

func (manager *nativeDownloads) transferComic(ctx context.Context, job nativeDownloadJob) error {
	manager.mu.Lock()
	record := manager.jobs[job.ID]
	if record == nil {
		manager.mu.Unlock()
		return errors.New("下载任务不存在，请刷新列表")
	}
	pages := append([]ComicPage(nil), record.ComicPages...)
	manager.mu.Unlock()
	if len(pages) == 0 {
		// 舊記錄冇存頁圖清單時即場再攞（簽名 URL 可能已過期，失敗就報錯）。
		var err error
		pages, err = manager.fetchComicPages(ctx, job.Drama, job.Chapter, job.Index)
		if err != nil {
			return err
		}
		manager.mu.Lock()
		if current := manager.jobs[job.ID]; current != nil {
			current.ComicPages = pages
			current.PagesTotal = len(pages)
		}
		manager.mu.Unlock()
	}
	directory := manager.comicPagesDir(job)
	if err := os.MkdirAll(directory, 0700); err != nil {
		return errors.New("无法创建下载目录，请检查存储空间和权限")
	}
	cache := manager.engine.comics
	var bytes int64
	done := 0
	for i, page := range pages {
		if err := ctx.Err(); err != nil {
			return err
		}
		path := filepath.Join(directory, comicPageFileName(i))
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() > 0 {
			bytes += info.Size()
			done++
			manager.comicProgress(job.ID, done, len(pages), bytes)
			continue
		}
		data, err := cache.downloadWithRetry(ctx, page.URL, page.Referer, imageDecryptForSourceURL(canonicalProviderSource(job.Drama.Source), page.URL))
		if err != nil {
			return fmt.Errorf("第 %d 页下载失败：%w", i+1, err)
		}
		processed, _, _, err := processComicImage(data, page.Bands)
		if err != nil {
			return fmt.Errorf("第 %d 页处理失败：%w", i+1, err)
		}
		if err := writeNativeCacheFile(path, processed); err != nil {
			return errors.New("保存页面失败，请检查剩余存储空间")
		}
		bytes += int64(len(processed))
		done++
		manager.comicProgress(job.ID, done, len(pages), bytes)
	}
	manifest := nativeComicManifest{Pages: make([]nativeComicManifestPage, 0, len(pages))}
	for i := range pages {
		path := filepath.Join(directory, comicPageFileName(i))
		width, height, err := nativeComicDimensions(path)
		if err != nil {
			return fmt.Errorf("第 %d 页文件损坏，请重试", i+1)
		}
		manifest.Pages = append(manifest.Pages, nativeComicManifestPage{
			File: comicPageFileName(i), Width: width, Height: height})
	}
	data, err := json.Marshal(manifest)
	if err != nil {
		return err
	}
	if err := nativeDownloadWrite(filepath.Join(manager.jobDirectory(job), "manifest.json"), data); err != nil {
		return errors.New("保存下载记录失败，请检查剩余存储空间")
	}
	return nil
}

func (manager *nativeDownloads) comicFilesValid(record nativeDownloadRecord) bool {
	if record.Kind != nativeComicKind || record.PagesTotal <= 0 {
		return false
	}
	directory := manager.comicPagesDir(record.nativeDownloadJob)
	for i := 0; i < record.PagesTotal; i++ {
		info, err := os.Stat(filepath.Join(directory, comicPageFileName(i)))
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 {
			return false
		}
	}
	return true
}

// comicLocalPages 回傳已下載章節的本地頁圖（URL 為絕對檔案路徑），
// 供離線閱讀；冇完成任務或檔案唔齊就回 false。
func (manager *nativeDownloads) comicLocalPages(drama string, index int) ([]ComicPage, bool) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	record := manager.jobs[nativeDownloadID(drama, index)]
	if record == nil || record.Kind != nativeComicKind || record.State != "completed" {
		return nil, false
	}
	if !manager.comicFilesValid(*record) {
		return nil, false
	}
	directory := manager.comicPagesDir(record.nativeDownloadJob)
	pages := make([]ComicPage, 0, record.PagesTotal)
	for i := 0; i < record.PagesTotal; i++ {
		pages = append(pages, ComicPage{URL: filepath.Join(directory, comicPageFileName(i))})
	}
	return pages, true
}

func (manager *nativeDownloads) comicLocalFile(path string) bool {
	root, err := filepath.Abs(manager.root)
	if err != nil {
		return false
	}
	absolute, err := filepath.Abs(path)
	if err != nil {
		return false
	}
	if absolute != root && !strings.HasPrefix(absolute, root+string(filepath.Separator)) {
		return false
	}
	info, err := os.Stat(absolute)
	return err == nil && info.Mode().IsRegular() && info.Size() > 0
}

// exportComicCBZ 將已下載章節打包成單一 .cbz（zip，頁序 0001.jpg…），
// 寫入下載目錄的 exports/<劇名>/ 之下，回傳檔案路徑。
func (manager *nativeDownloads) exportComicCBZ(id string) (map[string]any, error) {
	manager.mu.Lock()
	record := manager.jobs[id]
	if record == nil || record.Kind != nativeComicKind {
		manager.mu.Unlock()
		return nil, errors.New("下载任务不存在，请刷新列表")
	}
	job := record.nativeDownloadJob
	valid := record.State == "completed" && manager.comicFilesValid(*record)
	manager.mu.Unlock()
	if !valid {
		return nil, errors.New("该话还没有下载完成，暂时不能导出")
	}
	folder := nativeDownloadFolderName(job.Drama.Title)
	name := strings.TrimSpace(job.Chapter.Title)
	if name == "" {
		name = fmt.Sprintf("第%d话", job.Index)
	}
	name = nativeDownloadFolderName(name)
	target := filepath.Join(manager.root, "exports", folder, name+".cbz")
	if err := os.MkdirAll(filepath.Dir(target), 0700); err != nil {
		return nil, errors.New("无法创建导出目录，请检查存储空间和权限")
	}
	temporary, err := os.CreateTemp(filepath.Dir(target), ".cbz-")
	if err != nil {
		return nil, errors.New("无法创建导出文件，请检查剩余存储空间")
	}
	temporaryName := temporary.Name()
	defer os.Remove(temporaryName)
	writer := zip.NewWriter(temporary)
	directory := manager.comicPagesDir(job)
	for i := 0; i < job.PagesTotal; i++ {
		entry, err := writer.CreateHeader(&zip.FileHeader{
			Name: comicPageFileName(i), Method: zip.Deflate})
		if err != nil {
			temporary.Close()
			return nil, errors.New("打包失败，请重试")
		}
		file, err := os.Open(filepath.Join(directory, comicPageFileName(i)))
		if err != nil {
			temporary.Close()
			return nil, errors.New("页面文件缺失，请重新下载")
		}
		_, copyErr := io.Copy(entry, file)
		file.Close()
		if copyErr != nil {
			temporary.Close()
			return nil, errors.New("打包失败，请重试")
		}
	}
	if err := writer.Close(); err != nil {
		temporary.Close()
		return nil, errors.New("打包失败，请重试")
	}
	if err := temporary.Close(); err != nil {
		return nil, errors.New("保存导出文件失败，请检查剩余存储空间")
	}
	if err := os.Rename(temporaryName, target); err != nil {
		return nil, errors.New("保存导出文件失败，请检查剩余存储空间")
	}
	info, err := os.Stat(target)
	if err != nil {
		return nil, err
	}
	return map[string]any{"path": target, "bytes": info.Size()}, nil
}
