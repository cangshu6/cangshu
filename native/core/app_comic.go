package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"image/draw"
	_ "image/gif"
	"image/jpeg"
	_ "image/png"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/image/webp"
)

const nativeComicMaxBytes = 32 << 20
const nativeComicCacheBytes = 512 << 20
const nativeComicCacheEntries = 5000

// Comic page downloads retry transient failures (timeouts, connection
// errors, 5xx) because page CDNs are often a single slow origin.
const nativeComicAttempts = 3

var nativeComicBackoff = []time.Duration{time.Second, 3 * time.Second}

var errComicImageTooLarge = errors.New("页面图片文件过大")

type comicHTTPError struct {
	status int
}

func (err *comicHTTPError) Error() string {
	return fmt.Sprintf("页面图片请求失败：HTTP %d", err.status)
}

type comicPermanentError struct {
	err error
}

func (err *comicPermanentError) Error() string { return err.err.Error() }
func (err *comicPermanentError) Unwrap() error { return err.err }

func retryableComicError(err error) bool {
	if err == nil {
		return false
	}
	var statusErr *comicHTTPError
	if errors.As(err, &statusErr) {
		return statusErr.status >= 500 || statusErr.status == http.StatusTooManyRequests
	}
	if errors.Is(err, errComicImageTooLarge) {
		return false
	}
	var permanent *comicPermanentError
	if errors.As(err, &permanent) {
		return false
	}
	return true
}

type nativeComicEntry struct {
	size      int64
	updatedAt time.Time
	usedAt    time.Time
}

type nativeComicCall struct {
	done   chan struct{}
	path   string
	width  int
	height int
	err    error
}

type nativeComicCache struct {
	directory  string
	downloader *Downloader
	mu         sync.Mutex
	entries    map[string]nativeComicEntry
	pending    map[string]*nativeComicCall
	slots      chan struct{}
	size       int64
	limit      int64
}

func newNativeComicCache(directory string, downloader *Downloader) *nativeComicCache {
	cache := &nativeComicCache{
		directory: filepath.Join(directory, "comic-pages-v1"), downloader: downloader,
		entries: map[string]nativeComicEntry{}, pending: map[string]*nativeComicCall{},
		slots: make(chan struct{}, 4), limit: nativeComicCacheBytes,
	}
	files, _ := os.ReadDir(cache.directory)
	for _, file := range files {
		key, valid := strings.CutSuffix(file.Name(), ".jpg")
		if !valid || len(key) != 64 || file.IsDir() {
			continue
		}
		if _, err := hex.DecodeString(key); err != nil {
			continue
		}
		info, err := file.Info()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > nativeComicMaxBytes {
			continue
		}
		cache.entries[key] = nativeComicEntry{size: info.Size(), updatedAt: info.ModTime(), usedAt: info.ModTime()}
		cache.size += info.Size()
	}
	cache.prune("")
	return cache
}

func (engine *nativeEngine) nativeComicPages(ctx context.Context, input nativeInput) (any, error) {
	// 已下載章節優先用本地頁圖（離線可讀，唔使行模組 JS）。
	if pages, ok := engine.downloads.comicLocalPages(input.Drama.ID, input.Index); ok {
		return map[string]any{"pages": pages, "local": true}, nil
	}
	source, _, valid := SplitProviderDramaID(input.Drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效，请刷新剧库")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	comic, ok := providerAs[ComicProvider](p)
	if !ok {
		return nil, errors.New("该站源不支持漫画阅读")
	}
	task := Task{DramaID: input.Drama.ID, DramaTitle: input.Drama.Title, Chapter: input.Chapter, Index: input.Index, Total: input.Drama.Episodes}
	pages, err := comic.ComicPages(ctx, task)
	if err != nil {
		return nil, err
	}
	if len(pages) == 0 {
		return nil, errors.New("该章节暂时没有可阅读的页面")
	}
	return map[string]any{"pages": pages}, nil
}

func (engine *nativeEngine) nativeComicPage(ctx context.Context, input nativeInput) (any, error) {
	// 本地已下載頁圖：URL 為下載目錄內的絕對路徑，直接回傳。
	if engine.downloads.comicLocalFile(input.URL) {
		width, height, err := nativeComicDimensions(input.URL)
		if err != nil {
			return nil, errors.New("本地页面文件损坏，请重新下载")
		}
		return map[string]any{"path": input.URL, "width": width, "height": height}, nil
	}
	path, width, height, err := engine.comics.load(ctx, input)
	if err != nil {
		return nil, err
	}
	return map[string]any{"path": path, "width": width, "height": height}, nil
}

func (cache *nativeComicCache) load(ctx context.Context, input nativeInput) (string, int, int, error) {
	address, err := url.Parse(input.URL)
	if err != nil || !ValidNativeCoverURL(address) {
		return "", 0, 0, errors.New("页面图片地址无效")
	}
	comicSource := canonicalProviderSource(input.Drama.Source)
	if comicSource == "" {
		comicSource = SourceFromDramaID(input.Drama.ID)
	}
	digest := sha256.Sum256([]byte(input.URL + "\x00" + strconv.Itoa(input.Bands) + "\x00" + input.Referer + imageDecryptCacheTagForRules(imageDecryptsForSource(comicSource))))
	key := hex.EncodeToString(digest[:])
	path := filepath.Join(cache.directory, key+".jpg")
	cache.mu.Lock()
	if entry, found := cache.entries[key]; found {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() == entry.size {
			entry.usedAt = time.Now()
			cache.entries[key] = entry
			cache.mu.Unlock()
			width, height, err := nativeComicDimensions(path)
			if err == nil {
				return path, width, height, nil
			}
			cache.mu.Lock()
			delete(cache.entries, key)
			cache.size -= entry.size
		} else {
			delete(cache.entries, key)
			cache.size -= entry.size
		}
	}
	call := cache.pending[key]
	if call == nil {
		if len(cache.pending) >= 256 {
			cache.mu.Unlock()
			return "", 0, 0, errors.New("页面正在加载，请稍后重试")
		}
		call = &nativeComicCall{done: make(chan struct{})}
		cache.pending[key] = call
		go cache.fetch(key, input, call)
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		return "", 0, 0, ctx.Err()
	case <-call.done:
		return call.path, call.width, call.height, call.err
	}
}

func comicImageSize(data []byte) (int, int, error) {
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		config, err := webp.DecodeConfig(bytes.NewReader(data))
		if err != nil {
			return 0, 0, err
		}
		return config.Width, config.Height, nil
	}
	config, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return 0, 0, err
	}
	return config.Width, config.Height, nil
}

func nativeComicDimensions(path string) (int, int, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0, 0, err
	}
	return comicImageSize(data)
}

func (cache *nativeComicCache) fetch(key string, input nativeInput, call *nativeComicCall) {
	source := canonicalProviderSource(input.Drama.Source)
	if source == "" {
		source = SourceFromDramaID(input.Drama.ID)
	}
	ctx, cancel := context.WithTimeout(withProxySource(context.Background(), source), 300*time.Second)
	defer cancel()
	var data []byte
	var err error
	select {
	case cache.slots <- struct{}{}:
		data, err = cache.downloadWithRetry(ctx, input.URL, input.Referer, imageDecryptForSourceURL(source, input.URL))
		<-cache.slots
	case <-ctx.Done():
		err = ctx.Err()
	}
	if err != nil {
		host := ""
		if address, parseErr := url.Parse(input.URL); parseErr == nil {
			host = address.Host
		}
		cache.downloader.recordDiagnostic(diagnosticEvent{
			Event: "comic_page_failed", Source: source, Host: host,
			Message: err.Error(),
		})
	}
	var processed []byte
	var width, height int
	if err == nil {
		processed, width, height, err = processComicImage(data, input.Bands)
	}
	path := filepath.Join(cache.directory, key+".jpg")
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if err == nil {
		err = writeNativeCacheFile(path, processed)
		if err == nil {
			cache.size -= cache.entries[key].size
			now := time.Now()
			cache.entries[key] = nativeComicEntry{size: int64(len(processed)), updatedAt: now, usedAt: now}
			cache.size += int64(len(processed))
			cache.prune(key)
			call.path = path
			call.width = width
			call.height = height
		}
	}
	call.err = err
	delete(cache.pending, key)
	close(call.done)
}

func (cache *nativeComicCache) downloadWithRetry(ctx context.Context, address, referer string, decrypt *ImageDecrypt) ([]byte, error) {
	var err error
	attempts := 0
	for attempt := 1; attempt <= nativeComicAttempts; attempt++ {
		attempts = attempt
		var data []byte
		data, err = cache.download(ctx, address, referer, decrypt)
		if err == nil {
			return data, nil
		}
		if !retryableComicError(err) || attempt == nativeComicAttempts {
			break
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(nativeComicBackoff[attempt-1]):
		}
	}
	// 報實際嘗試次數：404/403 等唔重試嘅錯誤第一次就停，唔好寫死
	// nativeComicAttempts（之前一律話「共嘗試 3 次」，誤導）。
	return nil, fmt.Errorf("页面图片下载失败（共尝试 %d 次）：%w", attempts, err)
}

func (cache *nativeComicCache) download(ctx context.Context, address, referer string, decrypt *ImageDecrypt) ([]byte, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, &comicPermanentError{err: err}
	}
	request.Header.Set("User-Agent", UserAgent)
	if strings.TrimSpace(referer) != "" {
		request.Header.Set("Referer", referer)
	}
	request.Header.Set("Accept", "image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5")
	request.Header.Set("Sec-Fetch-Mode", "no-cors")
	request.Header.Set("Sec-Fetch-Dest", "image")
	// 模組媒體授權（同封面一樣）：頁圖 URL 屬於申報
	// mediaAuth 的模組時帶上授權頭；公開頁圖無授權模組，行為不變。
	// 憑證攞唔到係設定問題，唔值得用 downloadWithRetry 重試三次，
	// 直接當永久錯誤。
	authorizer, authHeader, authValue, err := cache.downloader.attachMediaAuthorization(request, referer)
	if err != nil {
		return nil, &comicPermanentError{err: fmt.Errorf("获取页面凭证失败: %w", err)}
	}
	guard := newRedirectAuthGuard(request.URL, authHeader, authValue)
	base := cache.downloader.comicClient
	if base == nil {
		base = cache.downloader.client
	}
	client := *base
	client.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !ValidNativeCoverURL(request.URL) {
			return &comicPermanentError{err: errors.New("页面图片重定向地址无效")}
		}
		guard.apply(request)
		if strings.TrimSpace(referer) != "" {
			request.Header.Set("Referer", referer)
		}
		return nil
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, err
	}
	if authorizer != nil && (response.StatusCode == http.StatusUnauthorized || response.StatusCode == http.StatusForbidden) {
		// 憑證過期／被拒：按播放路徑做法 reject 後重取憑證再試一次。
		_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 64<<10))
		response.Body.Close()
		authorizer.RejectMediaAuthorization(request.URL, authValue)
		_, guard.header, guard.value, err = cache.downloader.attachMediaAuthorization(request, referer)
		if err != nil {
			return nil, &comicPermanentError{err: fmt.Errorf("获取页面凭证失败: %w", err)}
		}
		response, err = client.Do(request)
		if err != nil {
			return nil, err
		}
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, &comicHTTPError{status: response.StatusCode}
	}
	if response.ContentLength > nativeComicMaxBytes {
		return nil, errComicImageTooLarge
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, nativeComicMaxBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > nativeComicMaxBytes {
		return nil, errComicImageTooLarge
	}
	// 同封面共用 decodeDownloadedImage：先解密先驗證檔頭，
	// 解密失敗／唔係圖片即刻報錯，唔好將壞圖當成功交俾
	// processComicImage（封面路一向咁做，呢度以前丟棄 valid
	// 旗標，兩邊 fallback 唔一致）。錯誤係確定性嘅（同一 URL
	// 重試都係同一份壞數據），用 permanent 唔好 downloadWithRetry
	// 白等三次；processComicImage 嘅解碼驗證保留做第二道。
	var valid bool
	data, valid = decodeDownloadedImage(data, decrypt)
	if !valid {
		return nil, &comicPermanentError{err: errors.New("站源未返回有效页面图片")}
	}
	return data, nil
}

func decodeComicImage(data []byte) (image.Image, bool, error) {
	var img image.Image
	var err error
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		img, err = webp.Decode(bytes.NewReader(data))
	} else {
		img, _, err = image.Decode(bytes.NewReader(data))
	}
	if err != nil {
		return nil, false, err
	}
	_, limited := img.(*image.YCbCr)
	return img, limited, nil
}

func expandLimitedRange(img *image.NRGBA) {
	for i := 0; i+3 < len(img.Pix); i += 4 {
		for c := 0; c < 3; c++ {
			v := (int(img.Pix[i+c]) - 16) * 255 / 219
			if v < 0 {
				v = 0
			}
			if v > 255 {
				v = 255
			}
			img.Pix[i+c] = uint8(v)
		}
	}
}

func descrambleBands(src image.Image, bands int) image.Image {
	bounds := src.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	if bands <= 1 || h < bands {
		return src
	}
	out := image.NewNRGBA(image.Rect(0, 0, w, h))
	move := h / bands
	over := h % bands
	for i := 0; i < bands; i++ {
		ySrc := h - move*(i+1) - over
		yDst := move * i
		moveI := move
		if i == 0 {
			moveI = move + over
		} else {
			yDst += over
		}
		draw.Draw(out, image.Rect(0, yDst, w, yDst+moveI), src, image.Pt(bounds.Min.X, bounds.Min.Y+ySrc), draw.Src)
	}
	return out
}

func processComicImage(data []byte, bands int) ([]byte, int, int, error) {
	// Without band descrambling the original bytes are cached as-is:
	// decoding and re-encoding every page only adds latency and size.
	// The cache file keeps its .jpg name; readers sniff the content.
	if bands <= 1 {
		width, height, err := comicImageSize(data)
		if err != nil {
			return nil, 0, 0, errors.New("站源未返回有效页面图片")
		}
		return data, width, height, nil
	}
	img, limited, err := decodeComicImage(data)
	if err != nil {
		return nil, 0, 0, errors.New("站源未返回有效页面图片")
	}
	bounds := img.Bounds()
	rgba := image.NewNRGBA(image.Rect(0, 0, bounds.Dx(), bounds.Dy()))
	draw.Draw(rgba, rgba.Bounds(), img, bounds.Min, draw.Src)
	if limited {
		expandLimitedRange(rgba)
	}
	var out image.Image = rgba
	if bands > 1 {
		out = descrambleBands(rgba, bands)
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, out, &jpeg.Options{Quality: 90}); err != nil {
		return nil, 0, 0, err
	}
	return buf.Bytes(), bounds.Dx(), bounds.Dy(), nil
}

func (cache *nativeComicCache) prune(keep string) {
	if cache.size <= cache.limit && len(cache.entries) <= nativeComicCacheEntries {
		return
	}
	keys := make([]string, 0, len(cache.entries))
	for key := range cache.entries {
		if key != keep {
			keys = append(keys, key)
		}
	}
	sort.Slice(keys, func(i, j int) bool { return cache.entries[keys[i]].usedAt.Before(cache.entries[keys[j]].usedAt) })
	for _, key := range keys {
		if cache.size <= cache.limit && len(cache.entries) <= nativeComicCacheEntries {
			break
		}
		if err := os.Remove(filepath.Join(cache.directory, key+".jpg")); err == nil || errors.Is(err, os.ErrNotExist) {
			cache.size -= cache.entries[key].size
			delete(cache.entries, key)
		}
	}
}
