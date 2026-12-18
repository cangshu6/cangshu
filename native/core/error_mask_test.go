package core

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

const leakURL = "https://raw.githubusercontent.com/someaccount/hopeapp/main/module-store/index.json?token=secret"

func assertNoLeak(t *testing.T, text string) {
	t.Helper()
	for _, leak := range []string{"someaccount", "hopeapp/main", "module-store", "token=secret", "index.json"} {
		if strings.Contains(text, leak) {
			t.Fatalf("leaks %q in %q", leak, text)
		}
	}
}

func TestPublicErrorHostOnly(t *testing.T) {
	err := PublicError(fmt.Errorf("Get %q: dial tcp: connection refused (HTTP 404)", leakURL))
	assertNoLeak(t, err.Error())
	if !strings.Contains(err.Error(), "https://raw.githubusercontent.com") {
		t.Fatalf("host not kept: %q", err)
	}
	if !strings.Contains(err.Error(), "HTTP 404") {
		t.Fatalf("status not kept: %q", err)
	}
	bare := PublicError(errors.New("fetch github.com/someaccount/hopeapp/releases failed"))
	assertNoLeak(t, bare.Error())
}

func TestTransportErrorCategories(t *testing.T) {
	cases := []struct {
		err  error
		want string
	}{
		{&url.Error{Op: "Get", URL: leakURL, Err: context.DeadlineExceeded}, "连接超时"},
		{&url.Error{Op: "Get", URL: leakURL, Err: &net.DNSError{IsNotFound: true}}, "无法解析"},
		{&url.Error{Op: "Get", URL: leakURL, Err: io.EOF}, "连接中断"},
		{&url.Error{Op: "Get", URL: leakURL, Err: errors.New("dial tcp: connection refused")}, "连接中断"},
		{&url.Error{Op: "Get", URL: leakURL, Err: errors.New("x509: certificate invalid")}, "安全连接失败"},
		{errors.New("boom " + leakURL), "连接失败"},
	}
	for _, tc := range cases {
		got := transportError(tc.err)
		if !strings.Contains(got.Error(), tc.want) {
			t.Fatalf("transportError(%v) = %q, want %q", tc.err, got, tc.want)
		}
		assertNoLeak(t, got.Error())
		if strings.Contains(got.Error(), "http") {
			t.Fatalf("transport error leaks URL: %q", got)
		}
	}
}

type failingTransport struct{ err error }

func (transport failingTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	return nil, &url.Error{Op: "Get", URL: request.URL.String(), Err: transport.err}
}

// 更新檢查已改經同步伺服器，核心退役入口唔上網、錯誤唔出地址。
func TestCheckUpdateTransportErrorMasked(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{client: &http.Client{
		Transport: failingTransport{err: errors.New("dial tcp: connection refused")},
	}}}
	_, err := engine.checkUpdate(context.Background(), "2.0.3+224")
	if err == nil {
		t.Fatal("expected error")
	}
	for _, leak := range []string{"github", "api.github.com", "releases", "http"} {
		if strings.Contains(err.Error(), leak) {
			t.Fatalf("update error leaks %q: %q", leak, err)
		}
	}
	if !strings.Contains(err.Error(), "检查更新失败") {
		t.Fatalf("update error = %q", err)
	}
}

// fetchLimited：HTTP status 保留、傳輸錯誤分類、都唔帶 URL。
func TestFetchLimitedMasked(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		http.Error(writer, "down", http.StatusNotFound)
	}))
	engine := &nativeEngine{downloader: &Downloader{client: server.Client()}}
	_, err := engine.fetchLimited(context.Background(), server.URL+"/someaccount/hopeapp/index.json", 1024)
	if err == nil || err.Error() != "HTTP 404" {
		t.Fatalf("status err = %v", err)
	}
	server.Close()
	_, err = engine.fetchLimited(context.Background(), server.URL+"/someaccount/hopeapp/index.json", 1024)
	if err == nil {
		t.Fatal("expected transport error")
	}
	assertNoLeak(t, err.Error())
	if strings.Contains(err.Error(), "http") {
		t.Fatalf("fetch error leaks URL: %q", err)
	}
}
