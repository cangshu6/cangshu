package core

import (
	"encoding/base64"
	"encoding/hex"
	"strings"
)

// ImageDecrypt 是模組在 manifest 申報的圖片解密方式（泛用）：
//
//	"imageDecrypt": {"algorithm":"xor","key":"...","keyEncoding":"utf8","limit":100}
//
// 亦接受 HGhubX 形狀 "media": {"imageDecrypt": {...}}。
// 核心下載封面後，將頭 limit bytes 逐 byte 同 key 循環 XOR
// 解密先入快取；未申報／申報唔合法照舊原圖，普通圖唔受影響。
type ImageDecrypt struct {
	Algorithm   string `json:"algorithm"`
	Key         string `json:"key"`
	KeyEncoding string `json:"keyEncoding"`
	Limit       int    `json:"limit"`
}

// manifestMedia 是 manifest "media" 段（只取 imageDecrypt）。
type manifestMedia struct {
	ImageDecrypt *ImageDecrypt `json:"imageDecrypt"`
}

// effectiveImageDecrypt 取申報：頂層優先，其次 media 段；
// 唔合法（非 xor／冇 key）回 nil，照舊唔解密。
func (manifest ModuleManifest) effectiveImageDecrypt() *ImageDecrypt {
	decrypt := manifest.ImageDecrypt
	if decrypt == nil && manifest.Media != nil {
		decrypt = manifest.Media.ImageDecrypt
	}
	return normalizeImageDecrypt(decrypt)
}

func normalizeImageDecrypt(decrypt *ImageDecrypt) *ImageDecrypt {
	if decrypt == nil {
		return nil
	}
	if !strings.EqualFold(strings.TrimSpace(decrypt.Algorithm), "xor") {
		return nil
	}
	if decrypt.Key == "" {
		return nil
	}
	normalized := *decrypt
	normalized.Algorithm = "xor"
	normalized.KeyEncoding = strings.ToLower(strings.TrimSpace(decrypt.KeyEncoding))
	if normalized.KeyEncoding == "" {
		normalized.KeyEncoding = "utf8"
	}
	if normalized.Limit < 0 {
		normalized.Limit = 0
	}
	if _, ok := normalized.keyBytes(); !ok {
		return nil
	}
	return &normalized
}

func (decrypt *ImageDecrypt) keyBytes() ([]byte, bool) {
	switch decrypt.KeyEncoding {
	case "utf8", "utf-8", "text", "":
		return []byte(decrypt.Key), true
	case "hex":
		raw, err := hex.DecodeString(strings.TrimSpace(decrypt.Key))
		return raw, err == nil && len(raw) > 0
	case "base64":
		raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(decrypt.Key))
		return raw, err == nil && len(raw) > 0
	}
	return nil, false
}

// isPlainImageHead 認圖片檔頭：部分封面經 proxy 已解密係
// 明文圖、部分先 XOR 加密。明文再 XOR 會整爛，所以先認
// 檔頭，明文原封不動，唔係明文先解密。
func isPlainImageHead(data []byte) bool {
	switch {
	case len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF:
		return true // JPEG
	case len(data) >= 8 && data[0] == 0x89 && string(data[1:4]) == "PNG":
		return true // PNG
	case len(data) >= 6 && (string(data[:6]) == "GIF87a" || string(data[:6]) == "GIF89a"):
		return true // GIF
	case len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP":
		return true // WebP
	case len(data) >= 2 && string(data[:2]) == "BM":
		return true // BMP
	case len(data) >= 12 && string(data[4:8]) == "ftyp" &&
		(string(data[8:12]) == "avif" || string(data[8:12]) == "avis"):
		return true // AVIF
	}
	return false
}

// applyImageDecrypt 原地 XOR 解密頭 limit bytes（limit 0 = 全圖）。
// decrypt nil／明文圖（檔頭認到）時乜都唔做。
func applyImageDecrypt(data []byte, decrypt *ImageDecrypt) []byte {
	if decrypt == nil || len(data) == 0 || isPlainImageHead(data) {
		return data
	}
	key, ok := decrypt.keyBytes()
	if !ok || len(key) == 0 {
		return data
	}
	limit := decrypt.Limit
	if limit <= 0 || limit > len(data) {
		limit = len(data)
	}
	for i := 0; i < limit; i++ {
		data[i] ^= key[i%len(key)]
	}
	return data
}

// decodeDownloadedImage 三條下載路（封面 downloadOnce 包普通／
// 指紋／縮圖後備、官網圖、漫畫頁圖）共用：先按申報解密，
// 先驗證檔頭。次序唔可以掉轉——加密圖檔頭本身唔係圖片，
// 先驗證會喺解密之前就俾人擋走，申報咗都永遠 load 唔到。
// 明文圖 applyImageDecrypt 認到檔頭唔郁，proxy 已解密嗰啲
// 照出；解密後再行 nativeDecodeCover 同檔頭驗證。
func decodeDownloadedImage(data []byte, decrypt *ImageDecrypt) ([]byte, bool) {
	data = applyImageDecrypt(data, decrypt)
	data = nativeDecodeCover(data)
	return data, nativeIsCoverImage(data)
}

// imageDecryptForSource 按來源 id 查已登記模組申報；冇申報回 nil。
func imageDecryptForSource(source string) *ImageDecrypt {
	for _, descriptor := range registeredDescriptors() {
		if descriptor.ID == source {
			return descriptor.ImageDecrypt
		}
	}
	return nil
}

// imageDecryptCacheTag 令封面快取 key 區分解密申報：模組加／改
// 申報後舊加密快取自動作廢重新攞圖。冇申報回空，舊 key 不變。
func imageDecryptCacheTag(decrypt *ImageDecrypt) string {
	if decrypt == nil {
		return ""
	}
	// v2：解密移去驗證檔頭之前，舊版驗證擋走／誤解密寫入
	// 嘅快取一律作廢重新攞圖。
	return "\x00imageDecrypt:v2:" + decrypt.Algorithm + ":" + decrypt.KeyEncoding +
		":" + decrypt.Key + ":" + itoa(decrypt.Limit)
}

func itoa(value int) string {
	if value == 0 {
		return "0"
	}
	negative := value < 0
	if negative {
		value = -value
	}
	digits := []byte{}
	for value > 0 {
		digits = append([]byte{byte('0' + value%10)}, digits...)
		value /= 10
	}
	if negative {
		return "-" + string(digits)
	}
	return string(digits)
}
