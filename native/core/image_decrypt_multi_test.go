package core

import (
	"encoding/json"
	"strings"
	"testing"
)

// 多條規則：manifest 陣列申報、按封面 host 分流、兜底、
// 萬用子域、唔合法規則跳過、舊單條寫法兼容。
func TestImageDecryptMultiRuleManifest(t *testing.T) {
	manifestJSON := `{"imageDecrypt":[
		{"hosts":["img-a.example.com"],"algorithm":"xor","key":"a","limit":10},
		{"hosts":["*.img-b.example.com"],"algorithm":"aes-128-ecb","key":"00112233445566778899aabbccddeeff","keyEncoding":"hex"},
		{"algorithm":"bogus","key":"x"},
		{"algorithm":"xor","key":"fallback","limit":5}
	]}`
	var manifest ModuleManifest
	if err := json.Unmarshal([]byte(manifestJSON), &manifest); err != nil {
		t.Fatal(err)
	}
	rules := manifest.effectiveImageDecrypts()
	if len(rules) != 3 {
		t.Fatalf("rules = %d, want 3 (bogus skipped)", len(rules))
	}
	if got := selectImageDecrypt(rules, "https://img-a.example.com/c/1.jpg"); got == nil || got.Key != "a" {
		t.Fatalf("exact host select = %+v", got)
	}
	if got := selectImageDecrypt(rules, "https://cdn1.img-b.example.com:8443/c/1.jpg"); got == nil || got.Algorithm != "aes-128-ecb" {
		t.Fatalf("wildcard host select = %+v", got)
	}
	if got := selectImageDecrypt(rules, "https://img-b.example.com/c/1.jpg"); got == nil || got.Key != "fallback" {
		t.Fatalf("wildcard must not match bare domain, got %+v", got)
	}
	if got := selectImageDecrypt(rules, "https://other.example.net/c/1.jpg"); got == nil || got.Key != "fallback" {
		t.Fatalf("fallback select = %+v", got)
	}
	if got := selectImageDecrypt(rules, "not a url"); got == nil || got.Key != "fallback" {
		t.Fatalf("bad url fallback = %+v", got)
	}
	// 舊單條入口回第一條。
	if first := manifest.effectiveImageDecrypt(); first == nil || first.Key != "a" {
		t.Fatalf("effectiveImageDecrypt = %+v", first)
	}
}

func TestImageDecryptMultiRuleCoverDecryptArray(t *testing.T) {
	manifestJSON := `{"coverDecrypt":[
		{"hosts":["https://IMG-C.example.com:8443/x"],"type":"aes-cbc","key":"00112233445566778899aabbccddeeff","iv":"ffeeddccbbaa99887766554433221100"},
		{"host":".img-d.example.com","type":"xor","key":"ff","limit":8}
	]}`
	var manifest ModuleManifest
	if err := json.Unmarshal([]byte(manifestJSON), &manifest); err != nil {
		t.Fatal(err)
	}
	rules := manifest.effectiveImageDecrypts()
	if len(rules) != 2 {
		t.Fatalf("rules = %d, want 2", len(rules))
	}
	if got := selectImageDecrypt(rules, "https://img-c.example.com/a.jpg"); got == nil || got.Algorithm != "aes-cbc" {
		t.Fatalf("coverDecrypt host normalize select = %+v", got)
	}
	if got := selectImageDecrypt(rules, "https://x.img-d.example.com/a.jpg"); got == nil || got.Algorithm != "xor" {
		t.Fatalf("singular host wildcard select = %+v", got)
	}
	if got := selectImageDecrypt(rules, "https://nowhere.example.org/a.jpg"); got != nil {
		t.Fatalf("no fallback must be nil, got %+v", got)
	}
}

func TestImageDecryptSingleRuleCompatAndCacheTag(t *testing.T) {
	var manifest ModuleManifest
	if err := json.Unmarshal([]byte(`{"imageDecrypt":{"algorithm":"xor","key":"k","limit":100}}`), &manifest); err != nil {
		t.Fatal(err)
	}
	rules := manifest.effectiveImageDecrypts()
	if len(rules) != 1 || len(rules[0].Hosts) != 0 {
		t.Fatalf("single rule = %+v", rules)
	}
	if got := selectImageDecrypt(rules, "https://any.example.com/a.jpg"); got == nil || got.Key != "k" {
		t.Fatalf("single catch-all = %+v", got)
	}
	// 單條冇 hosts 沿用舊 v2 tag，舊快取唔作廢。
	if tag := imageDecryptCacheTagForRules(rules); !strings.Contains(tag, "imageDecrypt:v2:") {
		t.Fatalf("single tag = %q", tag)
	}
	multi := []*ImageDecrypt{
		normalizeImageDecrypt(&ImageDecrypt{Algorithm: "xor", Key: "a", Hosts: []string{"a.example.com"}}),
		normalizeImageDecrypt(&ImageDecrypt{Algorithm: "xor", Key: "b", Hosts: []string{"b.example.com"}}),
	}
	if tag := imageDecryptCacheTagForRules(multi); !strings.Contains(tag, "imageDecrypt:v4:") ||
		!strings.Contains(tag, "a.example.com") || !strings.Contains(tag, "b.example.com") {
		t.Fatalf("multi tag = %q", tag)
	}
	if tag := imageDecryptCacheTagForRules(nil); tag != "" {
		t.Fatalf("empty tag = %q", tag)
	}
}

func TestImageDecryptMultiRuleCapAndGroupPriority(t *testing.T) {
	// 第一組全唔合法先試下一組；組內唔跨組混合。
	manifestJSON := `{"imageDecrypt":[{"algorithm":"bogus","key":"x"}],
		"coverDecrypt":{"type":"xor","key":"cd","limit":3}}`
	var manifest ModuleManifest
	if err := json.Unmarshal([]byte(manifestJSON), &manifest); err != nil {
		t.Fatal(err)
	}
	rules := manifest.effectiveImageDecrypts()
	if len(rules) != 1 || rules[0].KeyEncoding != "hex" {
		t.Fatalf("group fallthrough = %+v", rules)
	}
	// 上限 16 條。
	var b strings.Builder
	b.WriteString(`{"imageDecrypt":[`)
	for i := 0; i < 20; i++ {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"algorithm":"xor","key":"k"}`)
	}
	b.WriteString(`]}`)
	var capped ModuleManifest
	if err := json.Unmarshal([]byte(b.String()), &capped); err != nil {
		t.Fatal(err)
	}
	if got := len(capped.effectiveImageDecrypts()); got != maxImageDecryptRules {
		t.Fatalf("capped rules = %d, want %d", got, maxImageDecryptRules)
	}
}
