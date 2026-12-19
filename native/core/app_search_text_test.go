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
		{"演員名喺演員欄", LibraryDrama{Title: "某劇", ActorNames: []string{"張三", "李四"}}, "張三", true},
		{"演員名唔對唔通過", LibraryDrama{Title: "某劇", ActorNames: []string{"張三"}}, "王五", false},
		{"分類名命中", LibraryDrama{Title: "某劇", Category: "都市情感"}, "都市", true},
		{"分類名唔對唔通過", LibraryDrama{Title: "某劇", Category: "都市情感"}, "武俠", false},
		{"標題加演員多詞", LibraryDrama{Title: "慶餘年", ActorNames: []string{"張若昀"}}, "慶餘年 張若昀", true},
		{"標題加分類多詞欠一詞", LibraryDrama{Title: "慶餘年", Category: "古裝"}, "慶餘年 都市", false},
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

func TestTagSearchSkipsKeywordFilter(t *testing.T) {
	engine := &nativeEngine{}
	items := []LibraryDrama{{Title: "上司的伪装"}, {Title: "都市日常大作战"}}
	if got := engine.nativeMaybeFilterSearchKeywords(items, "都市日常", true); len(got) != 2 {
		t.Fatalf("標籤搜尋唔應套關鍵字過濾: got %d items", len(got))
	}
	if got := engine.nativeMaybeFilterSearchKeywords(items, "都市日常", false); len(got) != 1 {
		t.Fatalf("普通搜尋照舊過濾: got %d items", len(got))
	}
}

func TestNativeNormalizeCarriesActorNamesForKeywordFilter(t *testing.T) {
	item := NativeNormalize(Drama{
		ID:    "src:1",
		Title: "某劇",
		Cast: []CastMember{
			{Name: " 張三 "},
			{Name: "李四"},
			{Name: "張三"},
			{Name: "  "},
		},
	})
	if len(item.ActorNames) != 2 || item.ActorNames[0] != "張三" || item.ActorNames[1] != "李四" {
		t.Fatalf("ActorNames = %v, want [張三 李四]", item.ActorNames)
	}
	engine := &nativeEngine{}
	if got := engine.nativeMaybeFilterSearchKeywords([]LibraryDrama{item}, "李四", false); len(got) != 1 {
		t.Fatalf("按演員名搜尋唔應被關鍵字過濾誤殺: got %d items", len(got))
	}
}
