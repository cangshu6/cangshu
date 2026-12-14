package core

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

type cdnRoute struct {
	address string
	expires time.Time
}

type cdnTransport struct {
	base       *http.Transport
	resolver   *dnsResolver
	mu         sync.Mutex
	transports map[string]*http.Transport
	preferred  map[string]cdnRoute
}

func newCDNTransport(base *http.Transport, resolver *dnsResolver) *cdnTransport {
	return &cdnTransport{base: base, resolver: resolver, transports: map[string]*http.Transport{}, preferred: map[string]cdnRoute{}}
}

// nativeCoverPlainKey marks a cover retry that must go direct on a
// plain HTTP/1.1 transport: no preferred/pinned CDN address and no
// HTTP/2. Some cover CDNs answer Go's HTTP/2 (or a pinned edge node
// serving the wrong vhost) with HTTP 400 while plain clients such as
// PowerShell/.NET (HTTP/1.1, system DNS) get 200 for the same URL
// and headers.
type nativeCoverPlainKey struct{}

// nativeCoverFastFailKey marks plain cover attempts that must not
// sweep alternate DNS addresses after an HTTP 400: a CDN rejecting
// Go's TLS fingerprint answers 400 from every edge address, and
// sweeping them only delays the fingerprint route that works.
// Connection errors still fall through to alternate addresses.
type nativeCoverFastFailKey struct{}

func coverFastFail(request *http.Request) bool {
	return request.Context().Value(nativeCoverFastFailKey{}) == true
}

func coverBadRequest(request *http.Request, response *http.Response) bool {
	return request.Context().Value(nativeCoverNetworkKey{}) == true &&
		response != nil && response.StatusCode == http.StatusBadRequest
}

func drainResponse(response *http.Response) {
	if response != nil && response.Body != nil {
		_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 64<<10))
		response.Body.Close()
	}
}

func (transport *cdnTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	if request.Context().Value(nativeCoverPlainKey{}) == true {
		plain := transport.base.Clone()
		plain.ForceAttemptHTTP2 = false
		plain.TLSNextProto = map[string]func(string, *tls.Conn) http.RoundTripper{}
		if plain.TLSClientConfig != nil {
			plain.TLSClientConfig = plain.TLSClientConfig.Clone()
			plain.TLSClientConfig.NextProtos = []string{"http/1.1"}
		}
		return plain.RoundTrip(request)
	}
	if request.URL.Scheme != "https" || (!protectedCDNHost(request.URL.Hostname()) && request.Context().Value(nativeCoverNetworkKey{}) != true) || (request.Method != http.MethodGet && request.Method != http.MethodHead) {
		response, err := transport.base.RoundTrip(request)
		if err == nil || !blockedHostLookup(request, err) {
			return response, err
		}
		if transport.base.Proxy != nil {
			if proxyURL, proxyErr := transport.base.Proxy(request); proxyErr != nil || proxyURL != nil {
				return nil, err
			}
		}
		return transport.roundTripResolved(request, nil, request.URL.Host, []string{""}, map[string]bool{}, err)
	}
	var proxyURL *url.URL
	var err error
	if transport.base.Proxy != nil {
		proxyURL, err = transport.base.Proxy(request)
		if err != nil {
			return nil, err
		}
	}
	routeKey := request.URL.Host
	if proxyURL != nil {
		routeKey += "|" + proxyURL.String()
	}
	transport.mu.Lock()
	preferred := transport.preferred[routeKey]
	transport.mu.Unlock()
	tried := map[string]bool{}
	var response *http.Response
	if preferred.address != "" && time.Now().Before(preferred.expires) {
		tried[preferred.address] = true
		response, err = transport.roundTripAddress(request, proxyURL, routeKey, preferred.address)
		if err == nil && !coverBadRequest(request, response) {
			return response, nil
		}
		if coverBadRequest(request, response) && coverFastFail(request) {
			transport.mu.Lock()
			delete(transport.preferred, routeKey)
			transport.mu.Unlock()
			return response, nil
		}
		if coverBadRequest(request, response) {
			// Pinned edge node answered 400 (wrong vhost/node for
			// this cover host): forget it and try the plain route.
			drainResponse(response)
			transport.mu.Lock()
			delete(transport.preferred, routeKey)
			transport.mu.Unlock()
			response, err = transport.base.RoundTrip(request)
			if err == nil && !coverBadRequest(request, response) {
				return response, nil
			}
			if coverBadRequest(request, response) {
				drainResponse(response)
				err = errors.New("cover CDN HTTP 400")
			}
		}
	} else {
		response, err = transport.base.RoundTrip(request)
		if err == nil && !coverBadRequest(request, response) {
			return response, nil
		}
		if coverBadRequest(request, response) {
			drainResponse(response)
			err = errors.New("cover CDN HTTP 400")
		}
	}
	if request.Context().Err() != nil {
		return nil, request.Context().Err()
	}
	return transport.roundTripResolved(request, proxyURL, routeKey, []string{dnsAlternateSubnet, ""}, tried, err)
}

func (transport *cdnTransport) roundTripResolved(request *http.Request, proxyURL *url.URL, routeKey string, subnets []string, tried map[string]bool, lastErr error) (*http.Response, error) {
	attempted := false
	for _, subnet := range subnets {
		entry, lookupErr := transport.resolver.lookupEntry(request.Context(), request.URL.Hostname(), subnet)
		if lookupErr != nil {
			if request.Context().Err() != nil {
				return nil, request.Context().Err()
			}
			continue
		}
		for _, address := range entry.addresses {
			if tried[address] || len(tried) >= 4 {
				continue
			}
			tried[address] = true
			attempted = true
			response, err := transport.roundTripAddress(request, proxyURL, routeKey, address)
			if err == nil && coverBadRequest(request, response) {
				if coverFastFail(request) {
					// One 400 is verdict enough for a fast-fail
					// cover attempt; do not sweep more addresses.
					return response, nil
				}
				drainResponse(response)
				lastErr = errors.New("cover CDN HTTP 400")
				continue
			}
			if err == nil {
				transport.mu.Lock()
				transport.preferred[routeKey] = cdnRoute{address: address, expires: entry.expires}
				transport.mu.Unlock()
				return response, nil
			}
			if request.Context().Err() != nil {
				return nil, request.Context().Err()
			}
			lastErr = err
		}
	}
	if !attempted {
		return nil, fmt.Errorf("资源 %s 连接失败（备用 DNS 没有查到可再尝试的地址）: %w", request.URL.Hostname(), PublicError(lastErr))
	}
	return nil, fmt.Errorf("资源 %s 连接失败（已尝试备用 DNS 地址）: %w", request.URL.Hostname(), PublicError(lastErr))
}

func (transport *cdnTransport) roundTripAddress(request *http.Request, proxyURL *url.URL, routeKey, address string) (*http.Response, error) {
	pinned := transport.pinnedTransport(request.URL.Hostname(), proxyURL, routeKey, address)
	upstream := request.Clone(request.Context())
	upstream.Host = request.Host
	if upstream.Host == "" {
		upstream.Host = request.URL.Host
	}
	upstream.URL.Host = address
	if request.Body != nil && request.Body != http.NoBody {
		body, err := request.GetBody()
		if err != nil {
			return nil, err
		}
		upstream.Body = body
	}
	if port := request.URL.Port(); port != "" {
		upstream.URL.Host = net.JoinHostPort(address, port)
	}
	response, err := pinned.RoundTrip(upstream)
	if response != nil {
		response.Request = request
	}
	return response, err
}

func (transport *cdnTransport) pinnedTransport(host string, proxyURL *url.URL, routeKey, address string) *http.Transport {
	transport.mu.Lock()
	defer transport.mu.Unlock()
	key := routeKey + "|" + address
	if existing := transport.transports[key]; existing != nil {
		return existing
	}
	pinned := transport.base.Clone()
	if pinned.TLSClientConfig == nil {
		pinned.TLSClientConfig = &tls.Config{RootCAs: bundledRootCAs()}
	}
	pinned.TLSClientConfig.ServerName = host
	pinned.Proxy = http.ProxyURL(proxyURL)
	if proxyURL != nil && proxyURL.Scheme == "https" {
		plainProxy := *proxyURL
		plainProxy.Scheme = "http"
		if plainProxy.Port() == "" {
			plainProxy.Host = net.JoinHostPort(proxyURL.Hostname(), "443")
		}
		pinned.Proxy = http.ProxyURL(&plainProxy)
		pinned.DialContext = transport.tlsProxyDialer(proxyURL.Hostname())
	}
	if len(transport.transports) >= 32 {
		for expiredKey, expiredTransport := range transport.transports {
			expiredTransport.CloseIdleConnections()
			delete(transport.transports, expiredKey)
			break
		}
	}
	transport.transports[key] = pinned
	return pinned
}

func (transport *cdnTransport) tlsProxyDialer(host string) func(context.Context, string, string) (net.Conn, error) {
	return func(ctx context.Context, network, address string) (net.Conn, error) {
		dial := transport.base.DialContext
		if dial == nil {
			dialer := &net.Dialer{Timeout: 10 * time.Second}
			dial = dialer.DialContext
		}
		connection, err := dial(ctx, network, address)
		if err != nil {
			return nil, err
		}
		config := &tls.Config{}
		if transport.base.TLSClientConfig != nil {
			config = transport.base.TLSClientConfig.Clone()
		}
		config.ServerName = host
		config.NextProtos = []string{"http/1.1"}
		secured := tls.Client(connection, config)
		if transport.base.TLSHandshakeTimeout > 0 {
			var cancel context.CancelFunc
			ctx, cancel = context.WithTimeout(ctx, transport.base.TLSHandshakeTimeout)
			defer cancel()
		}
		if err := secured.HandshakeContext(ctx); err != nil {
			connection.Close()
			return nil, err
		}
		return secured, nil
	}
}

func (transport *cdnTransport) CloseIdleConnections() {
	transport.base.CloseIdleConnections()
	transport.resolver.client.CloseIdleConnections()
	transport.mu.Lock()
	defer transport.mu.Unlock()
	for key, pinned := range transport.transports {
		pinned.CloseIdleConnections()
		delete(transport.transports, key)
	}
	transport.preferred = map[string]cdnRoute{}
}

func blockedHostLookup(request *http.Request, err error) bool {
	host := request.URL.Hostname()
	if net.ParseIP(host) != nil || strings.EqualFold(host, "localhost") {
		return false
	}
	if request.Body != nil && request.Body != http.NoBody && request.GetBody == nil {
		return false
	}
	var lookupErr *net.DNSError
	if errors.As(err, &lookupErr) {
		return lookupErr.IsNotFound
	}
	var dialErr *net.OpError
	if !errors.As(err, &dialErr) || dialErr.Op != "dial" {
		return false
	}
	address, ok := dialErr.Addr.(*net.TCPAddr)
	return ok && (address.IP.IsUnspecified() || address.IP.IsLoopback())
}
