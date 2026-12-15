package core

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// fix12：官網探測短預算 HEAD、網絡唔通即冷卻跳過、
// 劇照封面層第二重改寫、template 學習持久化。
type dmmMockTransport struct {
	headCount  atomic.Int32
	getCount   atomic.Int32
	networkErr bool
}

func (transport *dmmMockTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	if transport.networkErr {
		if request.Method == http.MethodHead {
			transport.headCount.Add(1)
		} else {
			transport.getCount.Add(1)
		}
		return nil, errors.New("network unreachable")
	}
	real := strings.Contains(request.URL.Path, "/1start00690/")
	switch request.Method {
	case http.MethodHead:
		transport.headCount.Add(1)
		if !real {
			return &http.Response{
				StatusCode:    http.StatusFound,
				Header:        http.Header{"Location": []string{"https://pics.dmm.com/mono/movie/n/now_printing/now_printing.jpg"}},
				Body:          io.NopCloser(bytes.NewReader(nil)),
				ContentLength: 142,
				Request:       request,
			}, nil
		}
		return &http.Response{
			StatusCode:    http.StatusOK,
			Header:        http.Header{},
			Body:          io.NopCloser(bytes.NewReader(nil)),
			ContentLength: 150000,
			Request:       request,
		}, nil
	default:
		transport.getCount.Add(1)
		if !real {
			return &http.Response{
				StatusCode:    http.StatusFound,
				Header:        http.Header{"Location": []string{"https://pics.dmm.com/mono/movie/n/now_printing/now_printing.jpg"}},
				Body:          io.NopCloser(bytes.NewReader(nil)),
				ContentLength: 142,
				Request:       request,
			}, nil
		}
		data := append([]byte{0xFF, 0xD8, 0xFF, 0xE0}, make([]byte, 20000)...)
		return &http.Response{
			StatusCode:    http.StatusOK,
			Header:        http.Header{},
			Body:          io.NopCloser(bytes.NewReader(data)),
			ContentLength: int64(len(data)),
			Request:       request,
		}, nil
	}
}

func resetDmmGlobals(t *testing.T) {
	t.Helper()
	markDmmUp()
	dmmPrefixTemplateMu.Lock()
	dmmPrefixTemplate = map[string]int{}
	dmmPrefixTemplateMu.Unlock()
	t.Cleanup(func() {
		markDmmUp()
		dmmPrefixTemplateMu.Lock()
		dmmPrefixTemplate = map[string]int{}
		dmmPrefixTemplateMu.Unlock()
	})
}

func dmmTestCache(t *testing.T, transport http.RoundTripper) *nativeCoverCache {
	t.Helper()
	downloader := &Downloader{client: &http.Client{Transport: transport}}
	return newNativeCoverCache(t.TempDir(), downloader)
}

func TestFix12OfficialCoverHeadProbe(t *testing.T) {
	resetDmmGlobals(t)
	transport := &dmmMockTransport{}
	cache := dmmTestCache(t, transport)
	drama := LibraryDrama{
		ID: "javbus:START-690", Source: "javbus", SourceID: "START-690|v:abc",
		Cover: "https://c0.jdbstatic.com/covers/xx/abc.jpg",
	}
	data, err := cache.downloadOfficialCover(context.Background(), drama)
	if err != nil || len(data) <= 10000 {
		t.Fatalf("official cover err=%v len=%d", err, len(data))
	}
	// 第一候選直接 GET 命中：0 HEAD + 1 GET，
	// 列表唔爆打探測。
	if transport.headCount.Load() != 0 || transport.getCount.Load() != 1 {
		t.Fatalf("head=%d get=%d", transport.headCount.Load(), transport.getCount.Load())
	}
}

func TestFix12OfficialStillRewrite(t *testing.T) {
	resetDmmGlobals(t)
	transport := &dmmMockTransport{}
	cache := dmmTestCache(t, transport)
	// JS 跌返 JavDB 水印劇照，封面層按 :still: index
	// 改寫 DMM jp-<n>。
	drama := LibraryDrama{
		ID: "javbus:START-690:still:2", Source: "javbus",
		SourceID: "START-690|v:abc",
		Cover:    "https://c0.jdbstatic.com/samples/xx/abc_s_3.jpg",
	}
	data, err := cache.downloadOfficialCover(context.Background(), drama)
	if err != nil || len(data) <= 10000 {
		t.Fatalf("official still err=%v len=%d", err, len(data))
	}
}

func TestFix12DmmDownSkipsProbes(t *testing.T) {
	resetDmmGlobals(t)
	transport := &dmmMockTransport{networkErr: true}
	cache := dmmTestCache(t, transport)
	drama := LibraryDrama{
		ID: "javbus:START-690", Source: "javbus", SourceID: "START-690|v:abc",
		Cover: "https://c0.jdbstatic.com/covers/xx/abc.jpg",
	}
	start := time.Now()
	if _, err := cache.downloadOfficialCover(context.Background(), drama); err == nil {
		t.Fatal("network down must fall back")
	}
	// 直 GET 網絡失敗即停，唔試其餘候選。
	if transport.getCount.Load() != 1 || transport.headCount.Load() != 0 {
		t.Fatalf("get=%d head=%d, want 1/0", transport.getCount.Load(), transport.headCount.Load())
	}
	if time.Since(start) > 3*time.Second {
		t.Fatalf("fallback took %v", time.Since(start))
	}
	// 冷卻期間第二張封面零探測直接後備。
	if _, err := cache.downloadOfficialCover(context.Background(), drama); err == nil {
		t.Fatal("cooldown must fall back")
	}
	if transport.getCount.Load() != 1 {
		t.Fatalf("cooldown get=%d, want 1", transport.getCount.Load())
	}
}

func TestFix12DmmTemplatePersist(t *testing.T) {
	resetDmmGlobals(t)
	dir := t.TempDir()
	downloader := &Downloader{client: &http.Client{Transport: &dmmMockTransport{}}}
	cache := newNativeCoverCache(dir, downloader)
	rememberDmmTemplate("START-690", "1start00690")
	cache.saveDmmTemplates()
	dmmPrefixTemplateMu.Lock()
	dmmPrefixTemplate = map[string]int{}
	dmmPrefixTemplateMu.Unlock()
	reloaded := newNativeCoverCache(dir, downloader)
	_ = reloaded
	dmmPrefixTemplateMu.Lock()
	index, ok := dmmPrefixTemplate["start"]
	dmmPrefixTemplateMu.Unlock()
	if !ok || dmmCidTemplates[index].prefix != "1" || dmmCidTemplates[index].pad != 5 {
		t.Fatalf("persisted template start=%d ok=%v", index, ok)
	}
}
