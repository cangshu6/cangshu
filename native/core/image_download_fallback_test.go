package core

import (
	"bytes"
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
)

// 跨 host redirect（同 hostname 唔同 port 都算）：模組授權頭
// 連同 Authorization／Cookie／X-Preview-Token 一齊剝走，
// Referer 保留（防盜鏈靠佢）。Go 標準庫呢種情況乜都唔剝，
// 自訂頭名跨 hostname 都唔剝，guard 係唯一防線。
func TestRedirectAuthGuardStripsCrossHost(t *testing.T) {
	var seen http.Header
	dst := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen = r.Header.Clone()
		_, _ = w.Write([]byte("ok"))
	}))
	defer dst.Close()
	src := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, dst.URL+"/img.jpg", http.StatusFound)
	}))
	defer src.Close()

	origin, err := url.Parse(src.URL + "/img.jpg")
	if err != nil {
		t.Fatal(err)
	}
	guard := newRedirectAuthGuard(origin, "X-Token", "secret")
	request, err := http.NewRequest(http.MethodGet, src.URL+"/img.jpg", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("X-Token", "secret")
	request.Header.Set("Authorization", "Bearer secret")
	request.Header.Set("Cookie", "session=secret")
	request.Header.Set("X-Preview-Token", "secret")
	client := &http.Client{CheckRedirect: func(next *http.Request, via []*http.Request) error {
		guard.apply(next)
		next.Header.Set("Referer", "https://example.com/")
		return nil
	}}
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	for _, name := range []string{"X-Token", "Authorization", "Cookie", "X-Preview-Token"} {
		if got := seen.Get(name); got != "" {
			t.Fatalf("cross-host redirect leaked %s: %q", name, got)
		}
	}
	if got := seen.Get("Referer"); got != "https://example.com/" {
		t.Fatalf("referer must survive redirect, got %q", got)
	}
}

// 同 host redirect 保留授權頭；中途去第三方再返原 host，
// 授權頭補返，第三方嗰程冇帶。
func TestRedirectAuthGuardSameHostAndReturn(t *testing.T) {
	var dstSeen, finalSeen http.Header
	var src *httptest.Server
	dst := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		dstSeen = r.Header.Clone()
		http.Redirect(w, r, src.URL+"/final.jpg", http.StatusFound)
	}))
	defer dst.Close()
	src = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/start.jpg":
			http.Redirect(w, r, dst.URL+"/mid.jpg", http.StatusFound)
		case "/same.jpg":
			http.Redirect(w, r, "/final.jpg", http.StatusFound)
		default:
			finalSeen = r.Header.Clone()
			_, _ = w.Write([]byte("ok"))
		}
	}))
	defer src.Close()

	run := func(path string) {
		t.Helper()
		origin, err := url.Parse(src.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		guard := newRedirectAuthGuard(origin, "X-Token", "secret")
		request, err := http.NewRequest(http.MethodGet, src.URL+path, nil)
		if err != nil {
			t.Fatal(err)
		}
		request.Header.Set("X-Token", "secret")
		client := &http.Client{CheckRedirect: func(next *http.Request, via []*http.Request) error {
			guard.apply(next)
			return nil
		}}
		response, err := client.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
	}

	run("/same.jpg")
	if got := finalSeen.Get("X-Token"); got != "secret" {
		t.Fatalf("same-host redirect must keep auth header, got %q", got)
	}
	run("/start.jpg")
	if got := dstSeen.Get("X-Token"); got != "" {
		t.Fatalf("third-party hop leaked auth header: %q", got)
	}
	if got := finalSeen.Get("X-Token"); got != "secret" {
		t.Fatalf("return to origin host must restore auth header, got %q", got)
	}
}

// https 降級 http（同 host 都剝）同子域（跨 host 剝）單元驗證。
func TestRedirectAuthGuardDowngradeAndSubdomain(t *testing.T) {
	origin, err := url.Parse("https://img.example.com/cover.jpg")
	if err != nil {
		t.Fatal(err)
	}
	guard := newRedirectAuthGuard(origin, "X-Token", "secret")
	for _, target := range []string{
		"http://img.example.com/cover.jpg",
		"https://cdn.img.example.com/cover.jpg",
		"https://img.example.com:8443/cover.jpg",
	} {
		request, err := http.NewRequest(http.MethodGet, target, nil)
		if err != nil {
			t.Fatal(err)
		}
		request.Header.Set("X-Token", "secret")
		request.Header.Set("Cookie", "session=secret")
		guard.apply(request)
		if request.Header.Get("X-Token") != "" || request.Header.Get("Cookie") != "" {
			t.Fatalf("redirect to %s must strip auth headers, got %v", target, request.Header)
		}
	}
	request, err := http.NewRequest(http.MethodGet, "https://img.example.com/other.jpg", nil)
	if err != nil {
		t.Fatal(err)
	}
	guard.apply(request)
	if got := request.Header.Get("X-Token"); got != "secret" {
		t.Fatalf("same host https must keep/restore auth header, got %q", got)
	}
}

func fallbackPlainJPEG() []byte {
	return append([]byte{0xFF, 0xD8, 0xFF, 0xE0}, bytes.Repeat([]byte{0x41}, 196)...)
}

// 內置 XOR 方案（nativeDecodeCover 尾段）加密嘅圖。
func fallbackBuiltinEncrypted(plain []byte) []byte {
	encrypted := append([]byte{}, plain...)
	key := []byte("2019ysapp7527")
	for i := 0; i < 100 && i < len(encrypted); i++ {
		encrypted[i] ^= key[i%len(key)]
	}
	return encrypted
}

// 申報規則 key 唔啱（XOR 同 AES 一樣）：原圖保留俾內置方案
// 解，唔好俾 XOR 原地改爛之後連 fallback 都冇。
func TestDecodeDownloadedImageWrongKeyFallsBackToBuiltin(t *testing.T) {
	plain := fallbackPlainJPEG()
	encrypted := fallbackBuiltinEncrypted(plain)
	rules := map[string]*ImageDecrypt{
		"xor": normalizeImageDecrypt(&ImageDecrypt{
			Algorithm: "xor", Key: "wrong-key", KeyEncoding: "utf8", Limit: 100,
		}),
		"aes-ecb": normalizeImageDecrypt(&ImageDecrypt{
			Algorithm: "aes-ecb", Key: "00112233445566778899aabbccddeeff", KeyEncoding: "hex",
		}),
	}
	for name, rule := range rules {
		if rule == nil {
			t.Fatalf("%s rule rejected", name)
		}
		got, valid := decodeDownloadedImage(append([]byte{}, encrypted...), rule)
		if !valid || !bytes.Equal(got, plain) {
			t.Fatalf("%s wrong key: valid=%v equal=%v", name, valid, bytes.Equal(got, plain))
		}
	}
}

// 解密失敗又冇 fallback：valid=false 而且回原圖，唔回垃圾，
// caller 先可以統一報錯出 placeholder、唔入快取。
func TestDecodeDownloadedImageFailureReturnsOriginal(t *testing.T) {
	original := bytes.Repeat([]byte{0x5A}, 200)
	rule := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "xor", Key: "wrong-key", KeyEncoding: "utf8", Limit: 100,
	})
	got, valid := decodeDownloadedImage(append([]byte{}, original...), rule)
	if valid {
		t.Fatal("garbage must not validate")
	}
	if !bytes.Equal(got, original) {
		t.Fatal("decrypt failure must return original bytes, not xor garbage")
	}
}

// 漫畫頁圖同封面一樣：解密失敗／唔係圖片即刻報錯（permanent，
// 唔重試），唔將壞圖當成功交出去入快取。
func TestComicDownloadRejectsInvalidImage(t *testing.T) {
	garbage := bytes.Repeat([]byte{0x5A}, 200)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/plain.jpg" {
			_, _ = w.Write(fallbackPlainJPEG())
			return
		}
		_, _ = w.Write(garbage)
	}))
	defer server.Close()
	cache := &nativeComicCache{downloader: &Downloader{client: &http.Client{}}}
	rule := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "xor", Key: "wrong-key", KeyEncoding: "utf8", Limit: 100,
	})
	data, err := cache.download(context.Background(), server.URL+"/page.jpg", "", rule)
	if err == nil || data != nil {
		t.Fatalf("invalid comic page must fail, data=%v err=%v", data, err)
	}
	if retryableComicError(err) {
		t.Fatalf("deterministic invalid image must not retry: %v", err)
	}
	data, err = cache.download(context.Background(), server.URL+"/plain.jpg", "", rule)
	if err != nil || !bytes.Equal(data, fallbackPlainJPEG()) {
		t.Fatalf("plain comic page with declaration: err=%v equal=%v", err, bytes.Equal(data, fallbackPlainJPEG()))
	}
}

// 封面路同一語義：wrong-key XOR 封面下載失敗，唔回壞圖。
func TestCoverDownloadOnceRejectsWrongKeyXor(t *testing.T) {
	garbage := bytes.Repeat([]byte{0x5A}, 200)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(garbage)
	}))
	defer server.Close()
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: &http.Client{}})
	rule := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "xor", Key: "wrong-key", KeyEncoding: "utf8", Limit: 100,
	})
	data, err := cache.downloadOnce(context.Background(), server.URL+"/cover.jpg", "", true, rule)
	if err == nil || data != nil {
		t.Fatalf("wrong-key cover must fail, data=%v err=%v", data, err)
	}
}
