package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const nativeCoverMaxBytes = 20 << 20
const nativeCoverCacheBytes = 256 << 20
const nativeCoverCacheEntries = 2000
const nativeCoverTTL = 30 * 24 * time.Hour

type nativeCoverEntry struct {
	size      int64
	updatedAt time.Time
	usedAt    time.Time
}

type nativeCoverCall struct {
	done chan struct{}
	path string
	err  error
}

type nativeCoverCache struct {
	directory   string
	downloader  *Downloader
	mu          sync.Mutex
	entries     map[string]nativeCoverEntry
	pending     map[string]*nativeCoverCall
	slots       chan struct{}
	repairSlots chan struct{}
	repairs     map[string]*nativeCoverRepair
	// fingerprintHosts remembers cover CDN hosts that only answered
	// through the browser-fingerprint transport this session, so a
	// grid of covers from the same host does not repeat the failing
	// plain routes for every image.
	fingerprintHosts map[string]bool
	size             int64
	limit            int64
}

func newNativeCoverCache(directory string, downloader *Downloader) *nativeCoverCache {
	cache := &nativeCoverCache{
		directory: filepath.Join(directory, "covers-v1"), downloader: downloader,
		entries: map[string]nativeCoverEntry{}, pending: map[string]*nativeCoverCall{},
		slots: make(chan struct{}, 4), limit: nativeCoverCacheBytes,
		repairSlots: make(chan struct{}, 1), repairs: map[string]*nativeCoverRepair{},
		fingerprintHosts: map[string]bool{},
	}
	files, _ := os.ReadDir(cache.directory)
	for _, file := range files {
		if strings.HasPrefix(file.Name(), ".decode-") && !file.IsDir() {
			if info, err := file.Info(); err == nil && time.Since(info.ModTime()) > time.Hour {
				_ = os.Remove(filepath.Join(cache.directory, file.Name()))
			}
		}
		key, valid := strings.CutSuffix(file.Name(), ".img")
		if !valid || len(key) != 64 || file.IsDir() {
			continue
		}
		if _, err := hex.DecodeString(key); err != nil {
			continue
		}
		info, err := file.Info()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > nativeCoverMaxBytes {
			continue
		}
		cache.entries[key] = nativeCoverEntry{size: info.Size(), updatedAt: info.ModTime(), usedAt: info.ModTime()}
		cache.size += info.Size()
	}
	cache.prune("")
	return cache
}

func nativeCoverReferer(downloader *Downloader, source, address string) string {
	if p, ok := downloader.provider(source); ok {
		if referer, ok := providerAs[CoverRefererProvider](p); ok {
			return referer.CoverReferer(address)
		}
	}
	return downloader.providerBaseURL(source) + "/"
}

func ValidNativeCoverURL(address *url.URL) bool {
	return address != nil && (address.Scheme == "https" || address.Scheme == "http") && address.Hostname() != "" && address.User == nil
}

func (cache *nativeCoverCache) loadAddress(ctx context.Context, drama LibraryDrama, force bool) (string, error) {
	drama.Cover = cache.downloader.repairCover(drama)
	address, err := url.Parse(drama.Cover)
	if err != nil || !ValidNativeCoverURL(address) {
		return "", errors.New("海报地址无效")
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	referer := nativeCoverReferer(cache.downloader, source, drama.Cover)
	digest := sha256.Sum256([]byte(source + "\x00" + drama.Cover + "\x00" + referer))
	key := hex.EncodeToString(digest[:])
	path := filepath.Join(cache.directory, key+".img")
	cache.mu.Lock()
	fallback := ""
	if entry, found := cache.entries[key]; found {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() == entry.size {
			entry.usedAt = time.Now()
			cache.entries[key] = entry
			age := time.Since(entry.updatedAt)
			if !force && age >= 0 && age < nativeCoverTTL {
				cache.mu.Unlock()
				return path, nil
			}
			if !force {
				fallback = path
			}
		} else {
			delete(cache.entries, key)
			cache.size -= entry.size
		}
	}
	call := cache.pending[key]
	if call == nil {
		if len(cache.pending) >= 256 {
			cache.mu.Unlock()
			return "", errors.New("海报正在加载，请稍后重试")
		}
		call = &nativeCoverCall{done: make(chan struct{})}
		cache.pending[key] = call
		go cache.fetch(key, drama, referer, fallback, call)
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		return "", ctx.Err()
	case <-call.done:
		return call.path, call.err
	}
}

func (cache *nativeCoverCache) fetch(key string, drama LibraryDrama, referer, fallback string, call *nativeCoverCall) {
	ctx, cancel := context.WithTimeout(withProxySource(context.Background(), drama.Source), 25*time.Second)
	defer cancel()
	var data []byte
	var err error
	select {
	case cache.slots <- struct{}{}:
		data, err = cache.download(ctx, drama.Cover, referer)
		<-cache.slots
	case <-ctx.Done():
		err = ctx.Err()
	}
	path := filepath.Join(cache.directory, key+".img")
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if err == nil {
		err = writeNativeCacheFile(path, data)
		if err == nil {
			cache.size -= cache.entries[key].size
			now := time.Now()
			cache.entries[key] = nativeCoverEntry{size: int64(len(data)), updatedAt: now, usedAt: now}
			cache.size += int64(len(data))
			cache.prune(key)
			call.path = path
		}
	}
	if err != nil && fallback != "" {
		if _, statErr := os.Stat(fallback); statErr == nil {
			call.path, err = fallback, nil
		}
	}
	call.err = err
	delete(cache.pending, key)
	close(call.done)
	if err != nil {
		cache.downloader.recordDiagnostic(diagnosticEvent{Event: "cover_failed", Source: drama.Source, DramaID: drama.ID, Message: err.Error()})
	}
}

func (cache *nativeCoverCache) download(ctx context.Context, address, referer string) ([]byte, error) {
	host := ""
	if parsed, parseErr := url.Parse(address); parseErr == nil {
		host = strings.ToLower(parsed.Host)
	}
	if host != "" && cache.coverHostNeedsFingerprint(host) {
		if data, fpErr := cache.downloadFingerprint(ctx, address, referer); fpErr == nil {
			return data, nil
		}
		// Fingerprint route stopped working for this host: forget
		// it and fall through to the normal routes below.
		cache.setCoverHostFingerprint(host, false)
	}
	data, err := cache.downloadOnce(ctx, address, referer, true)
	if err == nil {
		return data, nil
	}
	// Some CDNs (e.g. uploads.mangadex.org) answer browser-like
	// requests with an edge challenge (302 to a challenge page, or
	// 403 when Sec-Fetch metadata is present) while serving plain
	// clients normally. Retry once without the browser fingerprint
	// before giving up.
	if plain, plainErr := cache.downloadOnce(ctx, address, referer, false); plainErr == nil {
		return plain, nil
	}
	// Some cover CDNs answer Go HTTP/2 / pinned-edge requests with
	// HTTP 400 while plain HTTP/1.1 clients get 200 for the same URL
	// and headers. Last resort: direct HTTP/1.1, no pinned address.
	plainCtx := context.WithValue(ctx, nativeCoverPlainKey{}, true)
	if plain, plainErr := cache.downloadOnce(plainCtx, address, referer, false); plainErr == nil {
		return plain, nil
	}
	// Last resort: some cover CDNs reject Go's TLS fingerprint with
	// HTTP 400 on every plain route above while browsers get 200.
	// Retry through the Chrome-fingerprint transport; remember the
	// host so later covers from it go straight there.
	if data, fpErr := cache.downloadFingerprint(ctx, address, referer); fpErr == nil {
		if host != "" {
			cache.setCoverHostFingerprint(host, true)
		}
		return data, nil
	}
	return nil, err
}

func (cache *nativeCoverCache) downloadFingerprint(ctx context.Context, address, referer string) ([]byte, error) {
	fpCtx := context.WithValue(ctx, nativeCoverFingerprintKey{}, true)
	return cache.downloadOnce(fpCtx, address, referer, true)
}

func (cache *nativeCoverCache) coverHostNeedsFingerprint(host string) bool {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	return cache.fingerprintHosts[host]
}

func (cache *nativeCoverCache) setCoverHostFingerprint(host string, needed bool) {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if cache.fingerprintHosts == nil {
		cache.fingerprintHosts = map[string]bool{}
	}
	if needed {
		cache.fingerprintHosts[host] = true
	} else {
		delete(cache.fingerprintHosts, host)
	}
}

func (cache *nativeCoverCache) downloadOnce(ctx context.Context, address, referer string, browserHeaders bool) ([]byte, error) {
	request, err := http.NewRequestWithContext(context.WithValue(ctx, nativeCoverNetworkKey{}, true), http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	if browserHeaders {
		request.Header.Set("User-Agent", UserAgent)
		request.Header.Set("Sec-Fetch-Mode", "no-cors")
		request.Header.Set("Sec-Fetch-Dest", "image")
	} else {
		request.Header.Set("User-Agent", "Hopeapp/1.0")
	}
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept", "image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5")
	// 模組媒體授權（同播放路徑一樣）：封面 URL 屬於申報
	// mediaAuth 的模組（如 WebDAV）時帶上授權頭，AList 嗰類
	// 要登入嘅伺服器先攞到海報；公開封面無授權模組，行為不變。
	authorizer, authValue, err := cache.downloader.attachMediaAuthorization(request, referer)
	if err != nil {
		return nil, fmt.Errorf("获取海报凭证失败: %w", err)
	}
	client := *cache.downloader.client
	client.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !ValidNativeCoverURL(request.URL) {
			return errors.New("海报重定向地址无效")
		}
		request.Header.Set("Referer", referer)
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
		if _, _, err := cache.downloader.attachMediaAuthorization(request, referer); err != nil {
			return nil, fmt.Errorf("获取海报凭证失败: %w", err)
		}
		response, err = client.Do(request)
		if err != nil {
			return nil, err
		}
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("海报请求失败：HTTP %d", response.StatusCode)
	}
	if response.ContentLength > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, nativeCoverMaxBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	data = nativeDecodeCover(data)
	if !nativeIsCoverImage(data) {
		return nil, errors.New("站源未返回有效海报")
	}
	return data, nil
}

func mustHexBytes(text string) []byte {
	decoded, err := hex.DecodeString(text)
	if err != nil {
		return nil
	}
	return decoded
}

// Fixed AES keys for encrypted covers, expanded once at package load
// instead of once per cover image (key expansion is the expensive part
// when a grid of encrypted covers loads). cipher.Block is stateless, so
// sharing the blocks across concurrent decode calls is safe; the
// per-call CBC decrypter state is still created fresh each time.
type nativeCoverCBCKey struct {
	block cipher.Block
	iv    []byte
}

var nativeCoverCBCBlocks []nativeCoverCBCKey
var nativeCoverECBBlocks []cipher.Block

func init() {
	for _, pair := range [][2][]byte{
		{[]byte("f5d965df75336270"), []byte("97b60394abc2fbe1")},
		{mustHexBytes("ea19c21e85d768da4165f5964ab886b2"), mustHexBytes("f4d53ecbc273901e0d9cd7848233c702")},
	} {
		if pair[0] == nil || pair[1] == nil {
			continue
		}
		block, err := aes.NewCipher(pair[0])
		if err != nil {
			continue
		}
		nativeCoverCBCBlocks = append(nativeCoverCBCBlocks, nativeCoverCBCKey{block: block, iv: pair[1]})
	}
	for _, key := range [][]byte{[]byte("525202f9149e061d"), []byte("wPK8CxWaOwPuVzgs")} {
		block, err := aes.NewCipher(key)
		if err != nil {
			continue
		}
		nativeCoverECBBlocks = append(nativeCoverECBBlocks, block)
	}
}

// Probe size: the first 16 AES blocks (256 bytes).
const nativeCoverProbeBytes = 256

// nativeCoverProbe reports whether decrypting the first probe bytes of
// encrypted with block yields an image header (CBC with iv, or ECB when
// ecb is true). It returns true when it cannot tell (fewer than one
// block available), so the caller still runs the full decrypt.
// nativeIsCoverImage only reads the header, so a probe miss proves the
// full plaintext cannot be an image either, and a probe hit always runs
// the full decrypt as before -- behavior is unchanged.
func nativeCoverProbe(block cipher.Block, iv, encrypted []byte, ecb bool) bool {
	n := len(encrypted)
	if n > nativeCoverProbeBytes {
		n = nativeCoverProbeBytes
	}
	n -= n % aes.BlockSize
	if n <= 0 {
		return true
	}
	probe := make([]byte, n)
	if ecb {
		for offset := 0; offset < n; offset += aes.BlockSize {
			block.Decrypt(probe[offset:offset+aes.BlockSize], encrypted[offset:offset+aes.BlockSize])
		}
	} else {
		cipher.NewCBCDecrypter(block, iv).CryptBlocks(probe, encrypted[:n])
	}
	return nativeIsCoverImage(probe)
}

func nativeDecodeCover(data []byte) []byte {
	if nativeIsCoverImage(data) {
		return data
	}
	if image, ok := nativeDecodeTextCover(data); ok {
		return image
	}
	encrypted := data
	if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
	}
	if len(encrypted) > 0 {
		// Known site cover schemes: AES-CBC with a fixed key/IV pair
		// (bl911 ASCII pair, liz01 hex pair), then AES-ECB NoPadding
		// with manual PKCS7 strip (.bnc/.ceb covers from the shared
		// short-drama frontend kit, e.g. 汽水/荔枝).
		for _, pair := range nativeCoverCBCBlocks {
			if !nativeCoverProbe(pair.block, pair.iv, encrypted, false) {
				continue
			}
			plain := make([]byte, (len(encrypted)+aes.BlockSize-1)/aes.BlockSize*aes.BlockSize)
			copy(plain, encrypted)
			cipher.NewCBCDecrypter(pair.block, pair.iv).CryptBlocks(plain, plain)
			plain = plain[:len(encrypted)]
			if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
				plain = unpadded
			}
			if nativeIsCoverImage(plain) {
				return plain
			}
		}
		if len(encrypted)%aes.BlockSize == 0 {
			for _, block := range nativeCoverECBBlocks {
				if !nativeCoverProbe(block, nil, encrypted, true) {
					continue
				}
				plain := make([]byte, len(encrypted))
				for offset := 0; offset < len(encrypted); offset += aes.BlockSize {
					block.Decrypt(plain[offset:offset+aes.BlockSize], encrypted[offset:offset+aes.BlockSize])
				}
				if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
					plain = unpadded
				}
				if nativeIsCoverImage(plain) {
					return plain
				}
			}
		}
	}
	plain := append([]byte(nil), data...)
	key := []byte("2019ysapp7527")
	for index := 0; index < min(100, len(plain)); index++ {
		plain[index] ^= key[index%len(key)]
	}
	if nativeIsCoverImage(plain) {
		return plain
	}
	return data
}

func nativeDecodeTextCover(data []byte) ([]byte, bool) {
	if len(data) < 16 {
		return nil, false
	}
	for index, char := range []byte("data:") {
		if data[index]^18 != char {
			return nil, false
		}
	}
	decoded := append([]byte(nil), data...)
	for index := 0; index < min(4096, len(decoded)); index++ {
		decoded[index] ^= 18
	}
	text := string(decoded)
	comma := strings.IndexByte(text, ',')
	if comma < 0 {
		return nil, false
	}
	header := strings.ToLower(text[:comma])
	if !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") {
		return nil, false
	}
	payload := strings.Map(func(char rune) rune {
		switch char {
		case ' ', '\t', '\r', '\n':
			return -1
		}
		return char
	}, text[comma+1:])
	image, err := base64.StdEncoding.DecodeString(payload)
	if err != nil {
		image, err = base64.RawStdEncoding.DecodeString(payload)
	}
	if err != nil || !nativeIsCoverImage(image) {
		return nil, false
	}
	return image, true
}

func nativeIsCoverImage(data []byte) bool {
	if isHEICImage(data) {
		return true
	}
	if bytes.HasPrefix(data, []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}) ||
		bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) || bytes.HasPrefix(data, []byte("GIF87a")) || bytes.HasPrefix(data, []byte("GIF89a")) {
		return true
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return true
	}
	if len(data) >= 16 && string(data[4:8]) == "ftyp" {
		switch string(data[8:12]) {
		case "avif", "avis", "heic", "heix", "hevc", "hevx", "mif1":
			return true
		}
	}
	return false
}

func (cache *nativeCoverCache) prune(keep string) {
	if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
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
		if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
			break
		}
		if err := os.Remove(filepath.Join(cache.directory, key+".img")); err == nil || errors.Is(err, os.ErrNotExist) {
			cache.size -= cache.entries[key].size
			delete(cache.entries, key)
		}
	}
}
