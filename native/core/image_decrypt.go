package core

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"net"
	"net/url"
	"strings"
)

// ImageDecrypt 是模組在 manifest 申報的圖片解密方式（泛用）：
//
//	"imageDecrypt": {"algorithm":"xor","key":"...","keyEncoding":"utf8","limit":100}
//	"imageDecrypt": {"algorithm":"aes-128-ecb","key":"<32 hex>","keyEncoding":"hex"}
//	"imageDecrypt": {"algorithm":"aes-cbc","key":"<hex>","keyEncoding":"hex","iv":"<32 hex>","ivEncoding":"hex","padding":"pkcs7"}
//
// 亦接受 HGhubX 形狀 "media": {"imageDecrypt": {...}}，同上游
// guoapp 形狀 "coverDecrypt": {"type":"aes-cbc","key":"<hex>",
// "iv":"<hex>","padding":"pkcs7"}（key/iv 十六進制，見
// coverDecryptDecl）。優先序：頂層 imageDecrypt > media.imageDecrypt
// > 頂層 coverDecrypt > media.coverDecrypt，逐個試，頭一個合法嘅生效；
// 全部唔合法／未申報照舊原圖，普通圖唔受影響。
//
// 多條規則（唔同圖床唔同加密方式）：imageDecrypt／coverDecrypt
// 都可以寫陣列，每條規則帶 "hosts" 申報適用封面 host，核心按
// 封面 URL host 分流，唔使 api 2 函數：
//
//	"imageDecrypt": [
//	  {"hosts":["img-a.example.com"],"algorithm":"aes-cbc","key":"<hex>","keyEncoding":"hex","iv":"<32 hex>","ivEncoding":"hex"},
//	  {"hosts":["*.img-b.example.com"],"algorithm":"xor","key":"...","limit":100},
//	  {"algorithm":"aes-ecb","key":"<hex>","keyEncoding":"hex"}
//	]
//
// hosts 寫法：完整 host（"img.example.com"）、萬用子域
// （"*.example.com" 或 ".example.com"，配任何子域）、可帶
// scheme／port（正規化時剝走）。冇 hosts 嘅規則係兜底，
// 冇 host 規則命中先用；多條命中用頭一條。最多認 16 條，
// 唔合法嘅規則逐條跳過。舊單條物件寫法照舊，行為不變。
//
// algorithm 同義詞正規化：xor；aes-128-ecb（aes128ecb 同義，key 必須
// 16 bytes）；aes-ecb（key 16/24/32 bytes）；aes-cbc／aes-128-cbc
// （後者 key 必須 16 bytes，iv 必須 16 bytes）。keyEncoding／
// ivEncoding 認 utf8／hex／base64，ivEncoding 未寫跟 keyEncoding。
//
// limit：xor 係頭 limit bytes（0 = 全圖）；AES 係頭 limit bytes
// 加密、其餘明文（0 = 全圖加密），limit 必須係 16 嘅倍數，唔係
// 就忽略 limit 當全圖。padding：pkcs7（預設，解密後試去填充，
// 填充唔啱就保留未去填充嘅明文，圖頭啱先接受——NoPadding 站源
// 唔會整爛）；none 唔去填充。coverDecrypt aes-ecb 未寫 padding
// 跟上游預設 none，其餘 AES 預設 pkcs7。
type ImageDecrypt struct {
	Algorithm string `json:"algorithm"`
	// Type 是 coverDecrypt 形狀嘅 algorithm 別名（申報寫喺
	// imageDecrypt 入面都認）；正規化後清空，統一用 Algorithm。
	Type        string `json:"type,omitempty"`
	Key         string `json:"key"`
	KeyEncoding string `json:"keyEncoding"`
	Limit       int    `json:"limit"`
	IV          string `json:"iv,omitempty"`
	IVEncoding  string `json:"ivEncoding,omitempty"`
	Padding     string `json:"padding,omitempty"`
	// Hosts 是呢條規則適用嘅封面 host（多條規則分流用）；
	// 空 = 兜底規則，任何 host 都配。Host 是單數別名，
	// 正規化時併入 Hosts。
	Hosts []string `json:"hosts,omitempty"`
	Host  string   `json:"host,omitempty"`
}

// coverDecryptDecl 是上游 guoapp manifest coverDecrypt 申報形狀：
// {"type":"aes-cbc","key":"<hex>","iv":"<hex>","padding":"pkcs7"|"none"}
// （dfad402 加入；其後上游改 api 2 capability 函數，規則 type 另有
// aes-ecb／xor，呢度一併映射）。key/iv 未寫 encoding 當 hex。
// 亦容忍作者將 imageDecrypt 形狀（algorithm/keyEncoding/limit）
// 寫入 coverDecrypt。
type coverDecryptDecl struct {
	Type        string   `json:"type"`
	Algorithm   string   `json:"algorithm"`
	Key         string   `json:"key"`
	KeyEncoding string   `json:"keyEncoding"`
	IV          string   `json:"iv"`
	IVEncoding  string   `json:"ivEncoding"`
	Padding     string   `json:"padding"`
	Limit       int      `json:"limit"`
	Hosts       []string `json:"hosts"`
	Host        string   `json:"host"`
}

func (decl *coverDecryptDecl) toImageDecrypt() *ImageDecrypt {
	if decl == nil {
		return nil
	}
	algorithm := strings.TrimSpace(decl.Type)
	if algorithm == "" {
		algorithm = strings.TrimSpace(decl.Algorithm)
	}
	keyEncoding := strings.TrimSpace(decl.KeyEncoding)
	if keyEncoding == "" {
		keyEncoding = "hex" // 上游 coverDecrypt key/iv 係十六進制
	}
	ivEncoding := strings.TrimSpace(decl.IVEncoding)
	if ivEncoding == "" {
		ivEncoding = keyEncoding
	}
	padding := strings.TrimSpace(decl.Padding)
	if padding == "" {
		// 跟上游預設：aes-ecb 規則 padding 預設 none，
		// aes-cbc 預設 pkcs7。
		switch canonicalImageDecryptAlgorithm(algorithm) {
		case "aes-ecb", "aes-128-ecb":
			padding = "none"
		case "aes-cbc":
			padding = "pkcs7"
		}
	}
	return &ImageDecrypt{
		Algorithm:   algorithm,
		Key:         decl.Key,
		KeyEncoding: keyEncoding,
		Limit:       decl.Limit,
		IV:          decl.IV,
		IVEncoding:  ivEncoding,
		Padding:     padding,
		Hosts:       decl.Hosts,
		Host:        decl.Host,
	}
}

// imageDecryptDecls 接受單條物件或多條陣列兩種申報形狀。
type imageDecryptDecls []*ImageDecrypt

func (decls *imageDecryptDecls) UnmarshalJSON(data []byte) error {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || string(trimmed) == "null" {
		*decls = nil
		return nil
	}
	if trimmed[0] == '[' {
		var list []*ImageDecrypt
		if err := json.Unmarshal(trimmed, &list); err != nil {
			return err
		}
		*decls = list
		return nil
	}
	var single ImageDecrypt
	if err := json.Unmarshal(trimmed, &single); err != nil {
		return err
	}
	*decls = []*ImageDecrypt{&single}
	return nil
}

// coverDecryptDecls 同 imageDecryptDecls，接受物件或陣列。
type coverDecryptDecls []*coverDecryptDecl

func (decls *coverDecryptDecls) UnmarshalJSON(data []byte) error {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 || string(trimmed) == "null" {
		*decls = nil
		return nil
	}
	if trimmed[0] == '[' {
		var list []*coverDecryptDecl
		if err := json.Unmarshal(trimmed, &list); err != nil {
			return err
		}
		*decls = list
		return nil
	}
	var single coverDecryptDecl
	if err := json.Unmarshal(trimmed, &single); err != nil {
		return err
	}
	*decls = []*coverDecryptDecl{&single}
	return nil
}

func (decls coverDecryptDecls) toImageDecrypts() []*ImageDecrypt {
	rules := make([]*ImageDecrypt, 0, len(decls))
	for _, decl := range decls {
		rules = append(rules, decl.toImageDecrypt())
	}
	return rules
}

// manifestMedia 是 manifest "media" 段（只取 imageDecrypt／coverDecrypt）。
type manifestMedia struct {
	ImageDecrypt imageDecryptDecls `json:"imageDecrypt"`
	CoverDecrypt coverDecryptDecls `json:"coverDecrypt"`
}

// effectiveImageDecrypt 取申報，優先序見 ImageDecrypt 說明；
// 唔合法嘅申報跳過試下一個，全部唔合法回 nil，照舊唔解密。
// maxImageDecryptRules 多條規則上限，防申報失控；正常模組
// 幾個圖床幾條夠用（上游 api 2 最多 4 條，呢度俾足）。
const maxImageDecryptRules = 16

// effectiveImageDecrypts 取全部規則：按優先序逐組試，頭一組
// 有合法規則就用晒嗰組（唔跨組混合，避免兩套申報打架）；
// 組內唔合法嘅規則逐條跳過。全部唔合法回 nil。
func (manifest ModuleManifest) effectiveImageDecrypts() []*ImageDecrypt {
	groups := [][]*ImageDecrypt{manifest.ImageDecrypt}
	if manifest.Media != nil {
		groups = append(groups, manifest.Media.ImageDecrypt)
	}
	groups = append(groups, manifest.CoverDecrypt.toImageDecrypts())
	if manifest.Media != nil {
		groups = append(groups, manifest.Media.CoverDecrypt.toImageDecrypts())
	}
	for _, group := range groups {
		rules := make([]*ImageDecrypt, 0, len(group))
		for _, candidate := range group {
			if len(rules) >= maxImageDecryptRules {
				break
			}
			if normalized := normalizeImageDecrypt(candidate); normalized != nil {
				rules = append(rules, normalized)
			}
		}
		if len(rules) > 0 {
			return rules
		}
	}
	return nil
}

func (manifest ModuleManifest) effectiveImageDecrypt() *ImageDecrypt {
	if rules := manifest.effectiveImageDecrypts(); len(rules) > 0 {
		return rules[0]
	}
	return nil
}

// normalizeImageDecryptHosts 正規化規則 hosts：細階、剝 scheme／
// port／path、去重；"*.example.com"／".example.com" 保留萬用
// 前綴。認唔到嘅條目丟棄。
func normalizeImageDecryptHosts(hosts []string, single string) []string {
	raw := append([]string{}, hosts...)
	if strings.TrimSpace(single) != "" {
		raw = append(raw, single)
	}
	seen := map[string]bool{}
	out := []string{}
	for _, entry := range raw {
		host := strings.ToLower(strings.TrimSpace(entry))
		if host == "" {
			continue
		}
		if idx := strings.Index(host, "://"); idx >= 0 {
			host = host[idx+3:]
		}
		if idx := strings.IndexAny(host, "/?#"); idx >= 0 {
			host = host[:idx]
		}
		wildcard := strings.HasPrefix(host, "*.") || strings.HasPrefix(host, ".")
		host = strings.TrimPrefix(host, "*.")
		host = strings.TrimPrefix(host, ".")
		if h, _, err := net.SplitHostPort(host); err == nil {
			host = h
		}
		host = strings.Trim(host, ".")
		if host == "" || strings.ContainsAny(host, " \t") {
			continue
		}
		if wildcard {
			host = "*." + host
		}
		if seen[host] {
			continue
		}
		seen[host] = true
		out = append(out, host)
	}
	return out
}

// imageDecryptHostMatches 規則 host 形狀配封面 host：完整相等，
// 或 "*.example.com" 配任何子域（唔配 example.com 本身）。
func imageDecryptHostMatches(pattern, host string) bool {
	if strings.HasPrefix(pattern, "*.") {
		return strings.HasSuffix(host, pattern[1:])
	}
	return pattern == host
}

// selectImageDecrypt 按封面 URL host 揀規則：頭一條 hosts 命中
// 嘅優先；冇命中用頭一條冇 hosts 嘅兜底規則；都冇回 nil
// （照舊原圖，唔好亂解）。URL 解唔到 host 淨係兜底配。
func selectImageDecrypt(rules []*ImageDecrypt, rawURL string) *ImageDecrypt {
	if len(rules) == 0 {
		return nil
	}
	host := ""
	if parsed, err := url.Parse(strings.TrimSpace(rawURL)); err == nil {
		host = strings.ToLower(parsed.Hostname())
	}
	var fallback *ImageDecrypt
	for _, rule := range rules {
		if rule == nil {
			continue
		}
		if len(rule.Hosts) == 0 {
			if fallback == nil {
				fallback = rule
			}
			continue
		}
		if host == "" {
			continue
		}
		for _, pattern := range rule.Hosts {
			if imageDecryptHostMatches(pattern, host) {
				return rule
			}
		}
	}
	return fallback
}

// canonicalImageDecryptAlgorithm 將 algorithm／type 同義詞正規化；
// 唔認得回 ""。aes-128-ecb 同 aes-ecb 分開保留，因為前者限定
// 16-byte key；aes-128-cbc 併入 aes-cbc（key 長度喺 normalize 查）。
func canonicalImageDecryptAlgorithm(raw string) string {
	compact := strings.NewReplacer("-", "", "_", "", " ", "").
		Replace(strings.ToLower(strings.TrimSpace(raw)))
	switch compact {
	case "xor":
		return "xor"
	case "aes128ecb":
		return "aes-128-ecb"
	case "aesecb":
		return "aes-ecb"
	case "aescbc", "aes128cbc":
		return "aes-cbc"
	}
	return ""
}

func normalizeImageDecrypt(decrypt *ImageDecrypt) *ImageDecrypt {
	if decrypt == nil || decrypt.Key == "" {
		return nil
	}
	rawAlgorithm := decrypt.Algorithm
	if strings.TrimSpace(rawAlgorithm) == "" {
		rawAlgorithm = decrypt.Type
	}
	algorithm := canonicalImageDecryptAlgorithm(rawAlgorithm)
	if algorithm == "" {
		return nil
	}
	normalized := *decrypt
	normalized.Algorithm = algorithm
	normalized.Type = ""
	normalized.Hosts = normalizeImageDecryptHosts(decrypt.Hosts, decrypt.Host)
	normalized.Host = ""
	normalized.KeyEncoding = strings.ToLower(strings.TrimSpace(decrypt.KeyEncoding))
	if normalized.KeyEncoding == "" {
		normalized.KeyEncoding = "utf8"
	}
	if normalized.Limit < 0 {
		normalized.Limit = 0
	}
	key, ok := normalized.keyBytes()
	if !ok {
		return nil
	}
	switch algorithm {
	case "xor":
		normalized.IV, normalized.IVEncoding, normalized.Padding = "", "", ""
	case "aes-128-ecb":
		if len(key) != 16 {
			return nil
		}
		normalized.IV, normalized.IVEncoding = "", ""
	case "aes-ecb":
		if len(key) != 16 && len(key) != 24 && len(key) != 32 {
			return nil
		}
		normalized.IV, normalized.IVEncoding = "", ""
	case "aes-cbc":
		if len(key) != 16 && len(key) != 24 && len(key) != 32 {
			return nil
		}
		compact := strings.NewReplacer("-", "", "_", "", " ", "").
			Replace(strings.ToLower(strings.TrimSpace(rawAlgorithm)))
		if compact == "aes128cbc" && len(key) != 16 {
			return nil
		}
		normalized.IVEncoding = strings.ToLower(strings.TrimSpace(decrypt.IVEncoding))
		if normalized.IVEncoding == "" {
			normalized.IVEncoding = normalized.KeyEncoding
		}
		iv, ok := decodeImageDecryptBytes(normalized.IV, normalized.IVEncoding)
		if !ok || len(iv) != aes.BlockSize {
			return nil
		}
	}
	if algorithm != "xor" {
		switch strings.ToLower(strings.TrimSpace(decrypt.Padding)) {
		case "", "pkcs7", "pkcs-7", "pkcs#7":
			normalized.Padding = "pkcs7"
		case "none", "nopadding", "no-padding", "no_padding":
			normalized.Padding = "none"
		default:
			return nil
		}
		// AES limit 唔係 16 倍數解唔到半個 block，忽略當全圖。
		if normalized.Limit%aes.BlockSize != 0 {
			normalized.Limit = 0
		}
	}
	return &normalized
}

func decodeImageDecryptBytes(value, encoding string) ([]byte, bool) {
	switch encoding {
	case "utf8", "utf-8", "text", "":
		return []byte(value), len(value) > 0
	case "hex":
		raw, err := hex.DecodeString(strings.TrimSpace(value))
		return raw, err == nil && len(raw) > 0
	case "base64":
		raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(value))
		return raw, err == nil && len(raw) > 0
	}
	return nil, false
}

func (decrypt *ImageDecrypt) keyBytes() ([]byte, bool) {
	return decodeImageDecryptBytes(decrypt.Key, decrypt.KeyEncoding)
}

// isPlainImageHead 認圖片檔頭：部分封面經 proxy 已解密係
// 明文圖、部分先加密。明文再解密會整爛，所以先認檔頭，
// 明文原封不動，唔係明文先解密。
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

// applyImageDecrypt 按申報解密：xor 原地 XOR 頭 limit bytes
// （limit 0 = 全圖）；AES 解密頭 limit bytes／全圖（見
// decryptAESImage）。decrypt nil／明文圖（檔頭認到，連 HEIC）
// 時乜都唔做；AES 解唔出真圖回原數據，唔整爛、唔入快取
// （上層檔頭驗證會擋走）。
func applyImageDecrypt(data []byte, decrypt *ImageDecrypt) []byte {
	if decrypt == nil || len(data) == 0 ||
		isPlainImageHead(data) || nativeIsCoverImage(data) {
		return data
	}
	if decrypt.Algorithm != "xor" {
		if plain, ok := decryptAESImage(data, decrypt); ok {
			return plain
		}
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

// decryptAESImage AES-ECB／CBC 解密。limit 0 = 全圖加密；
// limit >0 = 頭 limit bytes 加密、其餘明文照抄（唔去填充，
// 填充只喺全圖模式尾段）。全圖模式容忍 OpenSSL "Salted__"
// 16-byte 頭（跟上游 aes-cbc 規則）。解密後必須認到圖片檔頭
// 先算成功；錯 key／長度唔係 16 倍數／圖頭唔啱回 ok=false，
// caller 保留原數據。padding pkcs7 去填充失敗唔算解密失敗，
// 保留未去填充明文（NoPadding 站源），圖頭驗證把關。
func decryptAESImage(data []byte, decrypt *ImageDecrypt) ([]byte, bool) {
	key, ok := decrypt.keyBytes()
	if !ok {
		return nil, false
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, false
	}
	encrypted := data
	segment := len(encrypted)
	partial := false
	if decrypt.Limit > 0 && decrypt.Limit <= len(encrypted) &&
		decrypt.Limit%aes.BlockSize == 0 {
		segment = decrypt.Limit
		partial = segment < len(encrypted)
	} else if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
		segment = len(encrypted)
	}
	if segment == 0 || segment%aes.BlockSize != 0 {
		return nil, false
	}
	plain := make([]byte, segment)
	if decrypt.Algorithm == "aes-cbc" {
		iv, ok := decodeImageDecryptBytes(decrypt.IV, decrypt.IVEncoding)
		if !ok || len(iv) != aes.BlockSize {
			return nil, false
		}
		cipher.NewCBCDecrypter(block, iv).CryptBlocks(plain, encrypted[:segment])
	} else {
		for offset := 0; offset < segment; offset += aes.BlockSize {
			block.Decrypt(plain[offset:offset+aes.BlockSize],
				encrypted[offset:offset+aes.BlockSize])
		}
	}
	result := plain
	if partial {
		result = append(result, encrypted[segment:]...)
	} else if decrypt.Padding == "pkcs7" {
		if unpadded, err := Pkcs7Unpad(result, aes.BlockSize); err == nil {
			result = unpadded
		}
	}
	if !isPlainImageHead(result) && !nativeIsCoverImage(result) {
		return nil, false
	}
	return result, true
}

// decodeDownloadedImage 三條下載路（封面 downloadOnce 包普通／
// 指紋／縮圖後備、官網圖、漫畫頁圖）共用：先按申報解密，
// 先驗證檔頭。次序唔可以掉轉——加密圖檔頭本身唔係圖片，
// 先驗證會喺解密之前就俾人擋走，申報咗都永遠 load 唔到。
// 明文圖 applyImageDecrypt 認到檔頭唔郁，proxy 已解密嗰啲
// 照出；解密後再行 nativeDecodeCover 同檔頭驗證。
//
// 解密失敗 fallback 三條路統一：唔回壞圖、唔入快取（caller
// 見 valid=false 報錯出 placeholder／頁圖錯誤），原圖保留
// 俾內置方案再試。AES 解唔出一向回原數據，nativeDecodeCover
// 有第二次機會；XOR 係原地改寫，key 唔啱會將原圖改爛，
// 內置方案連試都冇得試——所以 XOR 之前留一份原圖，解密
// 結果唔係圖片就用原圖行 nativeDecodeCover，都唔得就回
// 原圖加 valid=false，唔回 XOR 出嚟嘅垃圾。
func decodeDownloadedImage(data []byte, decrypt *ImageDecrypt) ([]byte, bool) {
	var original []byte
	if decrypt != nil && decrypt.Algorithm == "xor" {
		original = append([]byte(nil), data...)
	}
	data = applyImageDecrypt(data, decrypt)
	data = nativeDecodeCover(data)
	if nativeIsCoverImage(data) {
		return data, true
	}
	if original != nil {
		if fallback := nativeDecodeCover(original); nativeIsCoverImage(fallback) {
			return fallback, true
		}
		return original, false
	}
	return data, false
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

// imageDecryptsForSource 按來源 id 查全部解密規則；舊 descriptor
// 淨得單條嗰陣包返一條 list。
func imageDecryptsForSource(source string) []*ImageDecrypt {
	for _, descriptor := range registeredDescriptors() {
		if descriptor.ID == source {
			if len(descriptor.ImageDecrypts) > 0 {
				return descriptor.ImageDecrypts
			}
			if descriptor.ImageDecrypt != nil {
				return []*ImageDecrypt{descriptor.ImageDecrypt}
			}
			return nil
		}
	}
	return nil
}

// imageDecryptForSourceURL 按來源＋封面 URL host 揀啱嘅解密規則。
func imageDecryptForSourceURL(source, rawURL string) *ImageDecrypt {
	return selectImageDecrypt(imageDecryptsForSource(source), rawURL)
}

// imageDecryptCacheTagForRules 多條規則快取指紋：單條冇 hosts
// 沿用舊 tag（舊快取唔作廢）；其餘 v4 指紋含全部規則同 hosts，
// 改申報自動作廢舊快取。
func imageDecryptCacheTagForRules(rules []*ImageDecrypt) string {
	if len(rules) == 0 {
		return ""
	}
	if len(rules) == 1 && len(rules[0].Hosts) == 0 {
		return imageDecryptCacheTag(rules[0])
	}
	var b strings.Builder
	b.WriteString("\x00imageDecrypt:v4:")
	for _, rule := range rules {
		if rule == nil {
			continue
		}
		b.WriteString(rule.Algorithm + ":" + rule.KeyEncoding + ":" + rule.Key +
			":" + rule.IVEncoding + ":" + rule.IV + ":" + rule.Padding +
			":" + itoa(rule.Limit) + ":[" + strings.Join(rule.Hosts, ",") + "];")
	}
	return b.String()
}

// imageDecryptCacheTag 令封面快取 key 區分解密申報：模組加／改
// 申報後舊加密快取自動作廢重新攞圖。冇申報回空，舊 key 不變；
// xor 沿用 v2 格式，舊 XOR 模組快取唔作廢；AES 用 v3，
// 指紋含 algorithm+key+iv+padding+limit。
func imageDecryptCacheTag(decrypt *ImageDecrypt) string {
	if decrypt == nil {
		return ""
	}
	if decrypt.Algorithm == "xor" {
		// v2：解密移去驗證檔頭之前，舊版驗證擋走／誤解密寫入
		// 嘅快取一律作廢重新攞圖。
		return "\x00imageDecrypt:v2:" + decrypt.Algorithm + ":" + decrypt.KeyEncoding +
			":" + decrypt.Key + ":" + itoa(decrypt.Limit)
	}
	return "\x00imageDecrypt:v3:" + decrypt.Algorithm + ":" + decrypt.KeyEncoding +
		":" + decrypt.Key + ":" + decrypt.IVEncoding + ":" + decrypt.IV +
		":" + decrypt.Padding + ":" + itoa(decrypt.Limit)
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
