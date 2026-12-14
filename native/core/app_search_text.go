package core

import (
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

func NativeSearchText(text string) string {
	normalized := strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) || unicode.IsPunct(r) {
			return -1
		}
		return unicode.ToLower(r)
	}, norm.NFKC.String(text))
	if normalized == "" {
		return strings.ToLower(strings.TrimSpace(text))
	}
	return normalized
}

// nativeSearchKeywordTokens 將查詢按空白拆詞，逐詞做繁簡歸一＋NativeSearchText。
// 純標點嘅詞歸一後為空，直接略過。
func nativeSearchKeywordTokens(query string) []string {
	tokens := []string{}
	for _, word := range strings.Fields(query) {
		token := NativeSearchText(nativeZhCanonical(word))
		// NativeSearchText 對純標點詞會退回原文，呢度再擋一次：冇實字就略過。
		if strings.TrimFunc(token, func(r rune) bool {
			return unicode.IsSpace(r) || unicode.IsPunct(r)
		}) == "" {
			continue
		}
		tokens = append(tokens, token)
	}
	return tokens
}

// nativeSearchMatchesKeywords 檢查項目嘅標題（連系列標題、標籤、
// remark、badge）係咪含晒全部關鍵字詞。冇有效關鍵字詞時視為
// 全部通過。remark/badge 要計：JavBus 等源標題係日文片名、
// 番號放 remark/badge，淨查標題會將 abw-001 搜尋結果全部誤殺。
func nativeSearchMatchesKeywords(item LibraryDrama, tokens []string) bool {
	if len(tokens) == 0 {
		return true
	}
	text := NativeSearchText(nativeZhCanonical(
		item.Title + " " + item.SeriesTitle + " " + item.Remark + " " +
			item.Badge + " " + strings.Join(item.Badges, " ") + " " +
			strings.Join(item.Tags, " ")))
	for _, token := range tokens {
		if !strings.Contains(text, token) {
			return false
		}
	}
	return true
}

// nativeFilterSearchKeywords 按設定過濾在線搜尋結果：
// 開關關閉或查詢冇有效詞時原樣回傳；過濾後為空就係空，唔會退回未過濾結果。
func (engine *nativeEngine) nativeFilterSearchKeywords(items []LibraryDrama, query string) []LibraryDrama {
	if !engine.resourceSettings().searchKeywordFilterEnabled() {
		return items
	}
	tokens := nativeSearchKeywordTokens(query)
	if len(tokens) == 0 {
		return items
	}
	filtered := make([]LibraryDrama, 0, len(items))
	for _, item := range items {
		if nativeSearchMatchesKeywords(item, tokens) {
			filtered = append(filtered, item)
		}
	}
	return filtered
}
