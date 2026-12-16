package core

import (
	"bytes"
	"encoding/json"
	"testing"
)

// 加密圖（頭 100 bytes XOR）解密後還原真圖，100 之後唔郁。
func TestImageDecryptXorLimit(t *testing.T) {
	plain := append([]byte{0xFF, 0xD8, 0xFF, 0xE0}, bytes.Repeat([]byte{0x41}, 196)...)
	decrypt := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "xor", Key: "2020-zq3-888", KeyEncoding: "utf8", Limit: 100,
	})
	if decrypt == nil {
		t.Fatal("valid declaration rejected")
	}
	encrypted := append([]byte{}, plain...)
	key := []byte("2020-zq3-888")
	for i := 0; i < 100; i++ {
		encrypted[i] ^= key[i%len(key)]
	}
	if bytes.Equal(encrypted[:100], plain[:100]) {
		t.Fatal("head bytes not encrypted in fixture")
	}
	if !bytes.Equal(encrypted[100:], plain[100:]) {
		t.Fatal("bytes past limit must be untouched")
	}
	decrypted := applyImageDecrypt(encrypted, decrypt)
	if !bytes.Equal(decrypted, plain) {
		t.Fatal("decrypt did not restore plain image")
	}
}

// 冇申報／唔合法申報：普通圖原封不動。
func TestImageDecryptPlainUntouched(t *testing.T) {
	plain := []byte{0x89, 'P', 'N', 'G', 0x0D, 0x0A}
	if got := applyImageDecrypt(append([]byte{}, plain...), nil); !bytes.Equal(got, plain) {
		t.Fatal("nil decrypt changed plain image")
	}
	for _, bad := range []*ImageDecrypt{
		{Algorithm: "aes", Key: "k"},
		{Algorithm: "xor", Key: ""},
		{Algorithm: "xor", Key: "zz", KeyEncoding: "hex"},
		{Algorithm: "xor", Key: "k", KeyEncoding: "rot13"},
	} {
		if normalizeImageDecrypt(bad) != nil {
			t.Fatalf("invalid declaration accepted: %+v", bad)
		}
	}
}

// manifest 兩種形狀都認：頂層同 media 段。
func TestImageDecryptManifestShapes(t *testing.T) {
	for _, raw := range []string{
		`{"imageDecrypt":{"algorithm":"xor","key":"k","limit":100}}`,
		`{"media":{"imageDecrypt":{"algorithm":"xor","key":"k","keyEncoding":"utf8","limit":100}}}`,
	} {
		var manifest ModuleManifest
		if err := json.Unmarshal([]byte(raw), &manifest); err != nil {
			t.Fatal(err)
		}
		decrypt := manifest.effectiveImageDecrypt()
		if decrypt == nil || decrypt.Key != "k" || decrypt.Limit != 100 {
			t.Fatalf("shape not parsed: %s -> %+v", raw, decrypt)
		}
	}
	var empty ModuleManifest
	if empty.effectiveImageDecrypt() != nil {
		t.Fatal("undeclared manifest must not decrypt")
	}
}

// hex key 編碼。
func TestImageDecryptHexKey(t *testing.T) {
	decrypt := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "xor", Key: "ff00", KeyEncoding: "hex", Limit: 4,
	})
	data := applyImageDecrypt([]byte{0xFF, 0x00, 0xFF, 0x00, 0xFF}, decrypt)
	if !bytes.Equal(data, []byte{0x00, 0x00, 0x00, 0x00, 0xFF}) {
		t.Fatalf("hex key xor wrong: %v", data)
	}
}

// 明文圖（proxy 已解密）有申報都唔 XOR，唔整爛；
// 加密圖先解。兩種一齊實測。
func TestImageDecryptPlainHeadUntouched(t *testing.T) {
	decrypt := normalizeImageDecrypt(&ImageDecrypt{
		Algorithm: "xor", Key: "2020-zq3-888", KeyEncoding: "utf8", Limit: 100,
	})
	plains := [][]byte{
		append([]byte{0xFF, 0xD8, 0xFF, 0xE0}, bytes.Repeat([]byte{0x41}, 196)...),
		append([]byte{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}, bytes.Repeat([]byte{0x42}, 192)...),
		append([]byte("GIF89a"), bytes.Repeat([]byte{0x43}, 194)...),
		append([]byte("RIFF....WEBP"), bytes.Repeat([]byte{0x44}, 188)...),
	}
	for _, plain := range plains {
		if got := applyImageDecrypt(append([]byte{}, plain...), decrypt); !bytes.Equal(got, plain) {
			t.Fatalf("plain image corrupted: % x", got[:8])
		}
		encrypted := append([]byte{}, plain...)
		key := []byte("2020-zq3-888")
		for i := 0; i < 100; i++ {
			encrypted[i] ^= key[i%len(key)]
		}
		if got := applyImageDecrypt(encrypted, decrypt); !bytes.Equal(got, plain) {
			t.Fatalf("encrypted image not restored: % x", got[:8])
		}
	}
}
