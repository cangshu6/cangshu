package core

import (
	"context"
	"strings"
	"testing"
)

type plainProvider struct{}

func (plainProvider) Descriptor() SourceDescriptor { return SourceDescriptor{} }
func (plainProvider) Categories(context.Context, bool) ([]Category, error) {
	return nil, nil
}
func (plainProvider) CatalogPage(context.Context, int, string) ([]Drama, bool, error) {
	return nil, false, nil
}
func (plainProvider) Detail(context.Context, string) (Drama, []Chapter, error) {
	return Drama{}, nil, nil
}
func (plainProvider) ResolveMedia(context.Context, Task) (ProviderMedia, error) {
	return ProviderMedia{}, nil
}

type catalogFilteredProvider struct{ plainProvider }

func (catalogFilteredProvider) CatalogPageFiltered(
	context.Context, int, string, map[string]string,
) ([]Drama, bool, error) {
	return nil, false, nil
}

type searchFilteredProvider struct{ plainProvider }

func (searchFilteredProvider) SearchFiltered(
	context.Context, int, string, map[string]string,
) ([]Drama, bool, error) {
	return nil, false, nil
}

type bothFilteredProvider struct{ plainProvider }

func (bothFilteredProvider) CatalogPageFiltered(
	context.Context, int, string, map[string]string,
) ([]Drama, bool, error) {
	return nil, false, nil
}
func (bothFilteredProvider) SearchWithWarningFiltered(
	context.Context, int, string, map[string]string,
) ([]Drama, bool, string, error) {
	return nil, false, "", nil
}

func TestNativeProviderSupportsFilters(t *testing.T) {
	cases := []struct {
		name     string
		provider Provider
		search   bool
		want     bool
	}{
		{"plain catalog", plainProvider{}, false, false},
		{"plain search", plainProvider{}, true, false},
		{"catalog only, catalog", catalogFilteredProvider{}, false, true},
		{"catalog only, search", catalogFilteredProvider{}, true, false},
		{"search only, catalog", searchFilteredProvider{}, false, false},
		{"search only, search", searchFilteredProvider{}, true, true},
		{"both, catalog", bothFilteredProvider{}, false, true},
		{"both, search", bothFilteredProvider{}, true, true},
		{"nil provider", nil, false, false},
	}
	for _, tc := range cases {
		if got := nativeProviderSupportsFilters(tc.provider, tc.search); got != tc.want {
			t.Errorf("%s: got %v want %v", tc.name, got, tc.want)
		}
	}
}

func TestNativeHasFilterPicks(t *testing.T) {
	if nativeHasFilterPicks(nil) || nativeHasFilterPicks(map[string]string{}) {
		t.Error("empty filters must not count as picks")
	}
	if nativeHasFilterPicks(map[string]string{"folder": "abc"}) {
		t.Error("folder navigation key must not count as a filter pick")
	}
	if nativeHasFilterPicks(map[string]string{"year": "  "}) {
		t.Error("blank pick must not count")
	}
	if !nativeHasFilterPicks(map[string]string{"folder": "abc", "year": "2024"}) {
		t.Error("real pick next to folder must count")
	}
	if !strings.Contains(errFiltersUnsupported.Error(), "不支持筛选") {
		t.Errorf("unsupported error must say so plainly: %v", errFiltersUnsupported)
	}
}
