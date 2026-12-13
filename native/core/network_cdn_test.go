package core

import (
	"context"
	"crypto/tls"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestCoverBadRequestOnlyForCovers(t *testing.T) {
	response := &http.Response{StatusCode: http.StatusBadRequest}
	plain := httptest.NewRequest(http.MethodGet, "https://cdn.example/cover.bnc", nil)
	if coverBadRequest(plain, response) {
		t.Fatal("non-cover request must not be treated as cover 400")
	}
	cover := plain.WithContext(context.WithValue(plain.Context(), nativeCoverNetworkKey{}, true))
	if !coverBadRequest(cover, response) {
		t.Fatal("cover 400 must be retryable")
	}
	if coverBadRequest(cover, &http.Response{StatusCode: http.StatusOK}) {
		t.Fatal("cover 200 must not be retryable")
	}
}

func TestCoverPlainRetryUsesHTTP1(t *testing.T) {
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.ProtoMajor != 1 {
			t.Errorf("proto = %s, want HTTP/1.1", r.Proto)
		}
		w.WriteHeader(http.StatusOK)
	}))
	server.EnableHTTP2 = true
	server.StartTLS()
	defer server.Close()
	base := http.DefaultTransport.(*http.Transport).Clone()
	base.TLSClientConfig = &tls.Config{InsecureSkipVerify: true} //nolint:gosec // test server
	transport := newCDNTransport(base, nil)
	request, err := http.NewRequest(http.MethodGet, server.URL+"/cover.bnc", nil)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.WithValue(request.Context(), nativeCoverNetworkKey{}, true)
	ctx = context.WithValue(ctx, nativeCoverPlainKey{}, true)
	response, err := transport.RoundTrip(request.WithContext(ctx))
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatalf("status = %d", response.StatusCode)
	}
}
