package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"net/http"
	"net/http/httptest"
	"testing"
)

func aesTestPNG(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 96, 96))
	for y := 0; y < 96; y++ {
		for x := 0; x < 96; x++ {
			img.Set(x, y, color.RGBA{uint8(x*37 + y*17), uint8(x*11 ^ y*53), uint8(x*x + y*29), 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func encryptECBForTest(t *testing.T, plain, key []byte, pad bool) []byte {
	t.Helper()
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	data := append([]byte{}, plain...)
	if pad {
		data = Pkcs7Pad(data, aes.BlockSize)
	}
	if len(data)%aes.BlockSize != 0 {
		t.Fatalf("fixture not block aligned: %d", len(data))
	}
	encrypted := make([]byte, len(data))
	for offset := 0; offset < len(data); offset += aes.BlockSize {
		block.Encrypt(encrypted[offset:offset+aes.BlockSize], data[offset:offset+aes.BlockSize])
	}
	return encrypted
}

func encryptCBCForTest(t *testing.T, plain, key, iv []byte) []byte {
	t.Helper()
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	data := Pkcs7Pad(append([]byte{}, plain...), aes.BlockSize)
	encrypted := make([]byte, len(data))
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(encrypted, data)
	return encrypted
}

// AES-128-ECB：已知 key 加密真 PNG，解密還原，hash 一致；
// 同義詞 aes-ecb／aes128ecb 正規化；utf8／base64 key 都認。
func TestImageDecryptAES128ECBRealPNG(t *testing.T) {
	plain := aesTestPNG(t)
	key := []byte("0123456789abcdef")
	encrypted := encryptECBForTest(t, plain, key, true)
	if isPlainImageHead(encrypted) || nativeIsCoverImage(encrypted) {
		t.Fatal("encrypted fixture must not look like an image")
	}
	for _, decl := range []*ImageDecrypt{
		{Algorithm: "aes-128-ecb", Key: hex.EncodeToString(key), KeyEncoding: "hex"},
		{Algorithm: "aes128ecb", Key: string(key), KeyEncoding: "utf8"},
		{Algorithm: "AES-ECB", Key: "MDEyMzQ1Njc4OWFiY2RlZg==", KeyEncoding: "base64"},
	} {
		decrypt := normalizeImageDecrypt(decl)
		if decrypt == nil {
			t.Fatalf("valid ECB declaration rejected: %+v", decl)
		}
		got := applyImageDecrypt(append([]byte{}, encrypted...), decrypt)
		if sha256.Sum256(got) != sha256.Sum256(plain) || !bytes.Equal(got, plain) {
			t.Fatalf("ECB decrypt mismatch for %q: got %d bytes want %d", decl.Algorithm, len(got), len(plain))
		}
		if decoded, ok := decodeDownloadedImage(append([]byte{}, encrypted...), decrypt); !ok || !bytes.Equal(decoded, plain) {
			t.Fatalf("decodeDownloadedImage ECB failed for %q ok=%v", decl.Algorithm, ok)
		}
	}
	if got := normalizeImageDecrypt(&ImageDecrypt{Algorithm: "aes-ecb", Key: hex.EncodeToString(key), KeyEncoding: "hex"}); got == nil || got.Algorithm != "aes-ecb" || got.Padding != "pkcs7" {
		t.Fatalf("aes-ecb synonym not normalized: %+v", got)
	}
	for _, bad := range []*ImageDecrypt{
		{Algorithm: "aes-128-ecb", Key: "short", KeyEncoding: "utf8"},
		{Algorithm: "aes-128-ecb", Key: hex.EncodeToString(make([]byte, 32)), KeyEncoding: "hex"},
		{Algorithm: "aes-ecb", Key: hex.EncodeToString(make([]byte, 15)), KeyEncoding: "hex"},
		{Algorithm: "aes", Key: string(key), KeyEncoding: "utf8"},
		{Algorithm: "aes-128-ecb", Key: hex.EncodeToString(key), KeyEncoding: "hex", Padding: "zero"},
		{Algorithm: "aes-cbc", Key: hex.EncodeToString(key), KeyEncoding: "hex"},
		{Algorithm: "aes-cbc", Key: hex.EncodeToString(key), KeyEncoding: "hex", IV: "00", IVEncoding: "hex"},
	} {
		if normalizeImageDecrypt(bad) != nil {
			t.Fatalf("invalid AES declaration accepted: %+v", bad)
		}
	}
}

// 明文圖有 ECB 申報都唔郁（PNG／JPEG／HEIC 檔頭）；
// 錯 key 解唔出真圖：回原加密數據、驗證失敗、download 報錯唔入快取路。
func TestImageDecryptAESPlainUntouchedAndWrongKey(t *testing.T) {
	plain := aesTestPNG(t)
	key := []byte("0123456789abcdef")
	decrypt := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "aes-128-ecb", Key: hex.EncodeToString(key), KeyEncoding: "hex",
	})
	plains := [][]byte{
		plain,
		append([]byte{0xFF, 0xD8, 0xFF, 0xE0}, bytes.Repeat([]byte{0x41}, 196)...),
		append([]byte{0, 0, 0, 24}, append([]byte("ftypheic"), bytes.Repeat([]byte{0x42}, 64)...)...),
	}
	for _, p := range plains {
		if got := applyImageDecrypt(append([]byte{}, p...), decrypt); !bytes.Equal(got, p) {
			t.Fatalf("plain image corrupted by ECB declaration: % x", got[:8])
		}
	}
	encrypted := encryptECBForTest(t, plain, key, true)
	wrong := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "aes-128-ecb", Key: hex.EncodeToString([]byte("fedcba9876543210")), KeyEncoding: "hex",
	})
	if got := applyImageDecrypt(append([]byte{}, encrypted...), wrong); !bytes.Equal(got, encrypted) {
		t.Fatal("wrong key must return original encrypted data")
	}
	if _, ok := decodeDownloadedImage(append([]byte{}, encrypted...), wrong); ok {
		t.Fatal("wrong key must fail image validation (not cached)")
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/octet-stream")
		_, _ = w.Write(encrypted)
	}))
	defer server.Close()
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: &http.Client{}})
	if _, err := cache.download(context.Background(), server.URL+"/cover.png", "", wrong); err == nil {
		t.Fatal("wrong-key cover download must fail, not return/cache garbage")
	}
	got, err := cache.download(context.Background(), server.URL+"/cover.png", "", decrypt)
	if err != nil || !bytes.Equal(got, plain) {
		t.Fatalf("ECB cover full download path failed: err=%v equal=%v", err, bytes.Equal(got, plain))
	}
}

// limit：頭 limit bytes 加密、其餘明文；limit 唔係 16 倍數忽略當全圖。
// padding none 唔去填充；pkcs7 填充唔啱保留明文、圖頭把關。
func TestImageDecryptAESLimitAndPadding(t *testing.T) {
	plain := aesTestPNG(t)
	key := []byte("0123456789abcdef")
	head := encryptECBForTest(t, plain[:256], key, false)
	partial := append(append([]byte{}, head...), plain[256:]...)
	decrypt := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "aes-128-ecb", Key: hex.EncodeToString(key), KeyEncoding: "hex", Limit: 256,
	})
	if got := applyImageDecrypt(append([]byte{}, partial...), decrypt); !bytes.Equal(got, plain) {
		t.Fatal("partial-limit ECB decrypt did not restore plain image")
	}
	ignored := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "aes-128-ecb", Key: hex.EncodeToString(key), KeyEncoding: "hex", Limit: 100,
	})
	if ignored == nil || ignored.Limit != 0 {
		t.Fatalf("non-multiple limit must be ignored (0): %+v", ignored)
	}
	whole := encryptECBForTest(t, plain, key, true)
	if got := applyImageDecrypt(append([]byte{}, whole...), ignored); !bytes.Equal(got, plain) {
		t.Fatal("ignored-limit ECB must decrypt whole image")
	}
	// NoPadding：明文補零至 block 倍數加密，padding none 原樣還原。
	padded := append([]byte{}, plain...)
	for len(padded)%aes.BlockSize != 0 {
		padded = append(padded, 0)
	}
	noPad := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "aes-128-ecb", Key: hex.EncodeToString(key), KeyEncoding: "hex", Padding: "none",
	})
	if got := applyImageDecrypt(encryptECBForTest(t, padded, key, false), noPad); !bytes.Equal(got, padded) {
		t.Fatal("padding none must not strip trailing bytes")
	}
	// pkcs7 申報但實際 NoPadding（尾 byte 唔係合法填充）：保留明文。
	if got := applyImageDecrypt(encryptECBForTest(t, padded, key, false), decryptWithLimit(decrypt, 0)); !bytes.Equal(got, padded) {
		t.Fatal("bad pkcs7 padding must keep plaintext when header is an image")
	}
}

func decryptWithLimit(decrypt *ImageDecrypt, limit int) *ImageDecrypt {
	clone := *decrypt
	clone.Limit = limit
	return &clone
}

// 上游 coverDecrypt 映射：aes-cbc hex key/iv、aes-ecb 預設 padding
// none、xor hex key；優先序 imageDecrypt > media.imageDecrypt >
// coverDecrypt > media.coverDecrypt，唔合法申報跳過試下一個。
func TestCoverDecryptManifestMapping(t *testing.T) {
	plain := aesTestPNG(t)
	key := []byte("0123456789abcdef")
	iv := []byte("fedcba9876543210")
	cbcEncrypted := encryptCBCForTest(t, plain, key, iv)
	ecbEncrypted := encryptECBForTest(t, plain, key, true)

	parse := func(raw string) *ImageDecrypt {
		t.Helper()
		var manifest ModuleManifest
		if err := json.Unmarshal([]byte(raw), &manifest); err != nil {
			t.Fatal(err)
		}
		return manifest.effectiveImageDecrypt()
	}
	// 上游 dfad402 形狀：coverDecrypt aes-cbc，key/iv hex，padding pkcs7。
	decrypt := parse(`{"coverDecrypt":{"type":"aes-cbc","key":"30313233343536373839616263646566","iv":"66656463626139383736353433323130","padding":"pkcs7"}}`)
	if decrypt == nil || decrypt.Algorithm != "aes-cbc" || decrypt.KeyEncoding != "hex" {
		t.Fatalf("upstream coverDecrypt aes-cbc not mapped: %+v", decrypt)
	}
	if got := applyImageDecrypt(append([]byte{}, cbcEncrypted...), decrypt); !bytes.Equal(got, plain) {
		t.Fatal("coverDecrypt aes-cbc decrypt mismatch")
	}
	// Salted__ 頭容忍（上游 aes-cbc 規則）。
	salted := append(append([]byte("Salted__12345678"), cbcEncrypted...))
	if got := applyImageDecrypt(salted, decrypt); !bytes.Equal(got, plain) {
		t.Fatal("Salted__ aes-cbc decrypt mismatch")
	}
	// coverDecrypt aes-ecb：未寫 padding 跟上游預設 none，
	// 所以 pkcs7 填充唔會剝走；寫明 pkcs7 先還原原圖。
	decrypt = parse(`{"coverDecrypt":{"type":"aes-ecb","key":"30313233343536373839616263646566"}}`)
	if decrypt == nil || decrypt.Padding != "none" {
		t.Fatalf("coverDecrypt aes-ecb default padding must be none: %+v", decrypt)
	}
	if got := applyImageDecrypt(append([]byte{}, ecbEncrypted...), decrypt); bytes.Equal(got, plain) || !bytes.HasPrefix(got, plain) {
		t.Fatal("coverDecrypt aes-ecb none must keep padding bytes")
	}
	decrypt = parse(`{"media":{"coverDecrypt":{"type":"aes-ecb","key":"30313233343536373839616263646566","padding":"pkcs7"}}}`)
	if got := applyImageDecrypt(append([]byte{}, ecbEncrypted...), decrypt); !bytes.Equal(got, plain) {
		t.Fatal("media.coverDecrypt aes-ecb pkcs7 decrypt mismatch")
	}
	// coverDecrypt xor：hex key + limit。
	xorPlain := append([]byte{0xFF, 0xD8, 0xFF, 0xE0}, bytes.Repeat([]byte{0x41}, 196)...)
	xorEncrypted := append([]byte{}, xorPlain...)
	for i := 0; i < 100; i++ {
		xorEncrypted[i] ^= 0x5A
	}
	decrypt = parse(`{"coverDecrypt":{"type":"xor","key":"5a","limit":100}}`)
	if got := applyImageDecrypt(xorEncrypted, decrypt); !bytes.Equal(got, xorPlain) {
		t.Fatal("coverDecrypt xor decrypt mismatch")
	}
	// 優先序：imageDecrypt 贏 coverDecrypt；imageDecrypt 唔合法
	// 跳過用 coverDecrypt。
	decrypt = parse(`{"imageDecrypt":{"algorithm":"xor","key":"k","limit":100},"coverDecrypt":{"type":"aes-cbc","key":"30313233343536373839616263646566","iv":"66656463626139383736353433323130"}}`)
	if decrypt == nil || decrypt.Algorithm != "xor" {
		t.Fatalf("imageDecrypt must win over coverDecrypt: %+v", decrypt)
	}
	decrypt = parse(`{"imageDecrypt":{"algorithm":"aes","key":"k"},"coverDecrypt":{"type":"aes-ecb","key":"30313233343536373839616263646566","padding":"pkcs7"}}`)
	if decrypt == nil || decrypt.Algorithm != "aes-ecb" {
		t.Fatalf("invalid imageDecrypt must fall back to coverDecrypt: %+v", decrypt)
	}
	if parse(`{"coverDecrypt":{"type":"text-xor","key":"12"}}`) != nil {
		t.Fatal("unsupported coverDecrypt type must stay undeclared")
	}
}

// 快取指紋：AES 含 algorithm+key（改 key／algorithm tag 必變）；
// xor 沿用 v2 格式唔變，舊模組快取唔作廢。
func TestImageDecryptCacheTagAES(t *testing.T) {
	key := hex.EncodeToString([]byte("0123456789abcdef"))
	ecb := normalizeImageDecrypt(&ImageDecrypt{Algorithm: "aes-128-ecb", Key: key, KeyEncoding: "hex"})
	otherKey := normalizeImageDecrypt(&ImageDecrypt{Algorithm: "aes-128-ecb", Key: hex.EncodeToString([]byte("fedcba9876543210")), KeyEncoding: "hex"})
	cbc := normalizeImageDecrypt(&ImageDecrypt{Algorithm: "aes-cbc", Key: key, KeyEncoding: "hex", IV: hex.EncodeToString([]byte("fedcba9876543210")), IVEncoding: "hex"})
	if imageDecryptCacheTag(ecb) == imageDecryptCacheTag(otherKey) ||
		imageDecryptCacheTag(ecb) == imageDecryptCacheTag(cbc) {
		t.Fatal("AES cache tag must distinguish algorithm and key")
	}
	xor := normalizeImageDecrypt(&ImageDecrypt{Algorithm: "xor", Key: "k", KeyEncoding: "utf8", Limit: 100})
	if tag := imageDecryptCacheTag(xor); tag != "\x00imageDecrypt:v2:xor:utf8:k:100" {
		t.Fatalf("xor cache tag changed: %q", tag)
	}
}
