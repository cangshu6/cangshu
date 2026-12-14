package core

import (
	"reflect"
	"testing"
)

func TestNativeBadgesCleansModuleBadges(t *testing.T) {
	got := NativeBadges([]string{" 中文字幕 ", "", "中文字幕", "无码流出", "  ", "英语字幕", "高清", "多余"})
	want := []string{"中文字幕", "无码流出", "英语字幕", "高清"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("NativeBadges = %v, want %v", got, want)
	}
	if got := NativeBadges(nil); len(got) != 0 {
		t.Fatalf("NativeBadges(nil) = %v, want empty", got)
	}
}

func TestNativeNormalizePassesBadges(t *testing.T) {
	drama := Drama{ID: "missav:abc-123", Title: "Test", Badges: []string{"中文字幕", "无码流出"}}
	got := NativeNormalize(drama)
	if !reflect.DeepEqual(got.Badges, []string{"中文字幕", "无码流出"}) {
		t.Fatalf("NativeNormalize Badges = %v", got.Badges)
	}
}

// 劇照接線：detail() 回傳 drama.images 必須經 NativeNormalize
// 入 LibraryDrama，合併時目錄刷新唔可以洗走（fix6 漏接 Go 層，
// 真機詳情頁見唔到劇照）。
func TestNativeNormalizePassesImages(t *testing.T) {
	drama := Drama{ID: "javbus:SIRO-5687", Title: "Test", Images: []string{
		"https://c0.jdbstatic.com/samples/dr/DRPMga_l_0.jpg",
		" https://c0.jdbstatic.com/samples/dr/DRPMga_l_1.jpg ",
		"https://c0.jdbstatic.com/samples/dr/DRPMga_l_0.jpg",
		"javascript:alert(1)",
		"//c0.jdbstatic.com/samples/dr/DRPMga_l_2.jpg",
	}}
	got := NativeNormalize(drama)
	want := []string{
		"https://c0.jdbstatic.com/samples/dr/DRPMga_l_0.jpg",
		"https://c0.jdbstatic.com/samples/dr/DRPMga_l_1.jpg",
		"https://c0.jdbstatic.com/samples/dr/DRPMga_l_2.jpg",
	}
	if !reflect.DeepEqual(got.Images, want) {
		t.Fatalf("NativeNormalize Images = %v, want %v", got.Images, want)
	}
	merged := MergeNativeDrama(got, LibraryDrama{ID: got.ID, Title: "Test"})
	if !reflect.DeepEqual(merged.Images, want) {
		t.Fatalf("MergeNativeDrama Images = %v, want %v", merged.Images, want)
	}
}
