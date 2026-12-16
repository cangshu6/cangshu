package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func rowImage(width, height int) *image.NRGBA {
	img := image.NewNRGBA(image.Rect(0, 0, width, height))
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			img.SetNRGBA(x, y, color.NRGBA{R: uint8(y * 20), G: uint8(y * 20), B: uint8(y * 20), A: 255})
		}
	}
	return img
}

func rowOrder(img image.Image) []int {
	bounds := img.Bounds()
	order := make([]int, bounds.Dy())
	for y := 0; y < bounds.Dy(); y++ {
		r, _, _, _ := img.At(bounds.Min.X, bounds.Min.Y+y).RGBA()
		order[y] = int(r>>8) / 20
	}
	return order
}

func TestDescrambleBandsWithRemainder(t *testing.T) {
	src := rowImage(4, 10)
	out := descrambleBands(src, 3)
	want := []int{6, 7, 8, 9, 3, 4, 5, 0, 1, 2}
	got := rowOrder(out)
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("row %d: got src row %d, want %d (order %v)", i, got[i], want[i], got)
		}
	}
}

func TestDescrambleBandsEven(t *testing.T) {
	src := rowImage(4, 8)
	out := descrambleBands(src, 4)
	want := []int{6, 7, 4, 5, 2, 3, 0, 1}
	got := rowOrder(out)
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("row %d: got src row %d, want %d (order %v)", i, got[i], want[i], got)
		}
	}
}

func TestDescrambleBandsNoop(t *testing.T) {
	src := rowImage(4, 8)
	if out := descrambleBands(src, 1); out != image.Image(src) {
		t.Fatal("bands=1 should return source unchanged")
	}
	if out := descrambleBands(src, 0); out != image.Image(src) {
		t.Fatal("bands=0 should return source unchanged")
	}
}

func TestExpandLimitedRange(t *testing.T) {
	img := image.NewNRGBA(image.Rect(0, 0, 5, 1))
	values := []uint8{16, 235, 128, 0, 255}
	for x, v := range values {
		img.SetNRGBA(x, 0, color.NRGBA{R: v, G: v, B: v, A: 255})
	}
	expandLimitedRange(img)
	want := []uint8{0, 255, 130, 0, 255}
	for x, w := range want {
		got := img.NRGBAAt(x, 0)
		if got.R != w || got.G != w || got.B != w || got.A != 255 {
			t.Fatalf("pixel %d (in %d): got %+v, want gray %d alpha 255", x, values[x], got, w)
		}
	}
}

func TestProcessComicImagePNG(t *testing.T) {
	var buf bytes.Buffer
	if err := png.Encode(&buf, rowImage(4, 8)); err != nil {
		t.Fatal(err)
	}
	out, width, height, err := processComicImage(buf.Bytes(), 4)
	if err != nil {
		t.Fatal(err)
	}
	if width != 4 || height != 8 {
		t.Fatalf("dimensions %dx%d, want 4x8", width, height)
	}
	if len(out) < 2 || out[0] != 0xff || out[1] != 0xd8 {
		t.Fatal("output is not JPEG")
	}
}

func TestProcessComicImageKeepsOriginalWithoutBands(t *testing.T) {
	var buf bytes.Buffer
	if err := png.Encode(&buf, rowImage(4, 8)); err != nil {
		t.Fatal(err)
	}
	for _, bands := range []int{0, 1} {
		out, width, height, err := processComicImage(buf.Bytes(), bands)
		if err != nil {
			t.Fatal(err)
		}
		if width != 4 || height != 8 {
			t.Fatalf("bands=%d dimensions %dx%d, want 4x8", bands, width, height)
		}
		if !bytes.Equal(out, buf.Bytes()) {
			t.Fatalf("bands=%d should keep original bytes", bands)
		}
	}
	if _, _, _, err := processComicImage([]byte("not an image"), 0); err == nil {
		t.Fatal("invalid image should fail")
	}
}

func TestProcessComicImageWebPKeepsOriginalWithoutBands(t *testing.T) {
	data, err := os.ReadFile(filepath.Join("testdata", "test_500001_00001.webp"))
	if err != nil {
		t.Skipf("sample missing: %v", err)
	}
	out, width, height, err := processComicImage(data, 0)
	if err != nil {
		t.Fatal(err)
	}
	if width != 960 || height != 1343 {
		t.Fatalf("dimensions %dx%d, want 960x1343", width, height)
	}
	if !bytes.Equal(out, data) {
		t.Fatal("webp without bands should keep original bytes")
	}
	path := filepath.Join(t.TempDir(), "page.jpg")
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	width, height, err = nativeComicDimensions(path)
	if err != nil {
		t.Fatal(err)
	}
	if width != 960 || height != 1343 {
		t.Fatalf("cached dimensions %dx%d, want 960x1343", width, height)
	}
}

func TestRetryableComicError(t *testing.T) {
	cases := []struct {
		err  error
		want bool
	}{
		{nil, false},
		{&comicHTTPError{status: 500}, true},
		{&comicHTTPError{status: 503}, true},
		{&comicHTTPError{status: 429}, true},
		{&comicHTTPError{status: 403}, false},
		{&comicHTTPError{status: 404}, false},
		{errComicImageTooLarge, false},
		{&comicPermanentError{err: errors.New("bad redirect")}, false},
		{fmt.Errorf("wrap: %w", &comicHTTPError{status: 502}), true},
		{errors.New("connection reset"), true},
		{context.DeadlineExceeded, true},
	}
	for _, tc := range cases {
		if got := retryableComicError(tc.err); got != tc.want {
			t.Fatalf("retryableComicError(%v) = %v, want %v", tc.err, got, tc.want)
		}
	}
}

func comicTestCache(client *http.Client) *nativeComicCache {
	return &nativeComicCache{downloader: &Downloader{comicClient: client, client: client}}
}

func fastComicBackoff(t *testing.T) {
	t.Helper()
	original := nativeComicBackoff
	nativeComicBackoff = []time.Duration{time.Millisecond, time.Millisecond}
	t.Cleanup(func() { nativeComicBackoff = original })
}

func TestComicDownloadRetriesServerErrors(t *testing.T) {
	fastComicBackoff(t)
	var hits atomic.Int32
	var pngBuf bytes.Buffer
	if err := png.Encode(&pngBuf, rowImage(4, 8)); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if hits.Add(1) < 3 {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.Write(pngBuf.Bytes())
	}))
	defer server.Close()
	cache := comicTestCache(&http.Client{Timeout: 5 * time.Second})
	data, err := cache.downloadWithRetry(context.Background(), server.URL+"/page.png", "", nil)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(data, pngBuf.Bytes()) {
		t.Fatal("downloaded bytes differ")
	}
	if got := hits.Load(); got != 3 {
		t.Fatalf("hits = %d, want 3", got)
	}
}

func TestComicDownloadDoesNotRetryForbidden(t *testing.T) {
	fastComicBackoff(t)
	var hits atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		w.WriteHeader(http.StatusForbidden)
	}))
	defer server.Close()
	cache := comicTestCache(&http.Client{Timeout: 5 * time.Second})
	_, err := cache.downloadWithRetry(context.Background(), server.URL+"/page.png", "", nil)
	if err == nil {
		t.Fatal("403 should fail")
	}
	var statusErr *comicHTTPError
	if !errors.As(err, &statusErr) || statusErr.status != http.StatusForbidden {
		t.Fatalf("error should carry HTTP 403, got %v", err)
	}
	if got := hits.Load(); got != 1 {
		t.Fatalf("hits = %d, want 1 (no retry on 403)", got)
	}
}

func TestComicDownloadReportsActualAttemptsOn404(t *testing.T) {
	fastComicBackoff(t)
	var hits atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		w.WriteHeader(http.StatusNotFound)
	}))
	defer server.Close()
	cache := comicTestCache(&http.Client{Timeout: 5 * time.Second})
	_, err := cache.downloadWithRetry(context.Background(), server.URL+"/page.png", "", nil)
	if err == nil {
		t.Fatal("404 should fail")
	}
	if got := hits.Load(); got != 1 {
		t.Fatalf("hits = %d, want 1 (no retry on 404)", got)
	}
	// 404 第一次就停：訊息要報實際次數，唔好話試咗 3 次
	// （at-home 連結過期就係呢種情況，之前誤導用戶以為重試過）。
	if !strings.Contains(err.Error(), "共尝试 1 次") {
		t.Fatalf("error should report 1 attempt, got %v", err)
	}
}

func TestComicDownloadRetriesSlowServer(t *testing.T) {
	fastComicBackoff(t)
	var hits atomic.Int32
	var pngBuf bytes.Buffer
	if err := png.Encode(&pngBuf, rowImage(4, 8)); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if hits.Add(1) == 1 {
			time.Sleep(2 * time.Second)
		}
		w.Write(pngBuf.Bytes())
	}))
	defer server.Close()
	cache := comicTestCache(&http.Client{Timeout: 300 * time.Millisecond})
	data, err := cache.downloadWithRetry(context.Background(), server.URL+"/page.png", "", nil)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(data, pngBuf.Bytes()) {
		t.Fatal("downloaded bytes differ")
	}
	if got := hits.Load(); got != 2 {
		t.Fatalf("hits = %d, want 2 (timeout then retry)", got)
	}
}

func TestProcessComicImageWebPSample(t *testing.T) {
	data, err := os.ReadFile(filepath.Join("testdata", "test_500001_00001.webp"))
	if err != nil {
		t.Skipf("sample missing: %v", err)
	}
	out, width, height, err := processComicImage(data, 4)
	if err != nil {
		t.Fatal(err)
	}
	if width != 960 || height != 1343 {
		t.Fatalf("dimensions %dx%d, want 960x1343", width, height)
	}
	if len(out) < 2 || out[0] != 0xff || out[1] != 0xd8 {
		t.Fatal("output is not JPEG")
	}
	config, _, err := image.DecodeConfig(bytes.NewReader(out))
	if err != nil {
		t.Fatal(err)
	}
	if config.Width != 960 || config.Height != 1343 {
		t.Fatalf("encoded dimensions %dx%d, want 960x1343", config.Width, config.Height)
	}
}
