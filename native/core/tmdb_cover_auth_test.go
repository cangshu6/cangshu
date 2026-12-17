package core

import "testing"

func TestTmdbCoverAuthorization(t *testing.T) {
	movie := LibraryDrama{ID: "tmdb:movie:603", Source: "tmdb"}
	tv := LibraryDrama{ID: "tmdb:tv:1399", Source: "tmdb"}
	for _, drama := range []LibraryDrama{movie, tv} {
		for _, action := range []string{"cover", "prepareCover"} {
			if err := nativeAuthorizeInput(nativeInput{Action: action, Drama: drama}); err != nil {
				t.Fatalf("%s %s: %v", action, drama.ID, err)
			}
		}
		for _, action := range []string{"detail", "resolve", "followCheck", "relatedVersions"} {
			if err := nativeAuthorizeInput(nativeInput{Action: action, Drama: drama}); err == nil {
				t.Fatalf("%s %s should stay blocked", action, drama.ID)
			}
		}
	}
	bad := []LibraryDrama{
		{ID: "tmdb:person:1", Source: "tmdb"},
		{ID: "tmdb:movie:603", Source: "hongguo"},
		{ID: "evil:movie:603", Source: "evil"},
		{ID: "603", Source: "tmdb"},
	}
	for _, drama := range bad {
		if err := nativeAuthorizeInput(nativeInput{Action: "cover", Drama: drama}); err == nil {
			t.Fatalf("cover %s/%s should be blocked", drama.ID, drama.Source)
		}
	}
	if got := nativeCoverReferer(&Downloader{}, "tmdb", "https://image.tmdb.org/t/p/w500/x.jpg"); got != "https://www.themoviedb.org/" {
		t.Fatalf("referer = %q", got)
	}
}
