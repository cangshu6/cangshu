package core

import "testing"

func TestNativeSearchKeywordFilter(t *testing.T) {
	cases := []struct {
		name  string
		item  LibraryDrama
		query string
		want  bool
	}{
		{"標題含關鍵字", LibraryDrama{Title: "庆余年第二季"}, "庆余年", true},
		{"標題唔含關鍵字", LibraryDrama{Title: "热门推荐"}, "庆余年", false},
		{"繁簡互通（查詢繁體、標題簡體）", LibraryDrama{Title: "庆余年"}, "慶餘年", true},
		{"繁簡互通（查詢簡體、標題繁體）", LibraryDrama{Title: "慶餘年"}, "庆余年", true},
		{"多詞全部命中", LibraryDrama{Title: "庆余年 第二季"}, "庆余年 第二季", true},
		{"多詞欠一詞", LibraryDrama{Title: "庆余年 第二季"}, "庆余年 第三季", false},
		{"系列標題命中", LibraryDrama{Title: "第2季", SeriesTitle: "庆余年"}, "庆余年", true},
		{"標籤命中", LibraryDrama{Title: "某劇", Tags: []string{"庆余年"}}, "庆余年", true},
		{"大小寫同標點歸一", LibraryDrama{Title: "Doctor-X 外科醫"}, "doctor x", true},
		{"純標點查詢視為通過", LibraryDrama{Title: "任何標題"}, "！！", true},
		{"番號喺 remark（JavBus 小寫查詢）", LibraryDrama{Title: "日文片名", Remark: "ABW-001", Badge: "ABW-001"}, "abw-001", true},
		{"番號喺 remark（JavBus 大寫查詢）", LibraryDrama{Title: "日文片名", Remark: "ABW-001"}, "ABW-001", true},
		{"番號前綴查詢", LibraryDrama{Title: "日文片名", Remark: "ABW-366"}, "abw", true},
		{"番號唔對唔通過", LibraryDrama{Title: "日文片名", Remark: "ABW-001"}, "xyz-999", false},
		{"女優名喺標題", LibraryDrama{Title: "三上悠亜"}, "三上悠亜", true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			tokens := nativeSearchKeywordTokens(tc.query)
			if got := nativeSearchMatchesKeywords(tc.item, tokens); got != tc.want {
				t.Fatalf("query %q item %+v: got %v want %v", tc.query, tc.item, got, tc.want)
			}
		})
	}
}

func TestSearchKeywordFilterEnabledDefault(t *testing.T) {
	if !(nativeResourceSettings{}).searchKeywordFilterEnabled() {
		t.Fatal("未設定時應預設開啟")
	}
	off := false
	if (nativeResourceSettings{SearchKeywordFilter: &off}).searchKeywordFilterEnabled() {
		t.Fatal("明確關閉時應回報關閉")
	}
	if !defaultResourceSettings().searchKeywordFilterEnabled() {
		t.Fatal("預設設定應開啟")
	}
}
