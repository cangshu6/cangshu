package core

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"net/url"

	"regexp"

	"strings"
)

var (
	spaceChars  = regexp.MustCompile(`\s+`)
	rePublicURL = regexp.MustCompile(`(?i)(?:https?|socks5h?)://[^\s"'<>]+`)
	// 裸寫嘅 GitHub 帳號路徑（冇 scheme）：錯誤文案／日記唔可以
	// 洩露帳號同 repo 路徑，淨留 host。
	reBareGitHubPath = regexp.MustCompile(`(?i)(raw\.githubusercontent\.com|github\.com|cdn\.jsdelivr\.net/gh)/[^\s"'<>]+`)
)

func PublicError(err error) error {
	if err == nil {
		return nil
	}
	return redactedError{cause: err}
}

type redactedError struct{ cause error }

func (err redactedError) Error() string { return redactErrorString(err.cause.Error()) }
func (err redactedError) Unwrap() error { return err.cause }

// redactErrorString 將錯誤文案入面嘅 URL 收窄到 scheme://host：
// / 路徑（帳號／repo／檔案）、query、userinfo 一律唔出街，淨留
// / host 同原文嘅 HTTP status 等分類資訊。診斷日記會俾用戶匯出
// / 分享，用戶可見錯誤亦經呢度，兩邊都唔可以洩露帳號路徑。
func redactErrorString(s string) string {
	s = rePublicURL.ReplaceAllStringFunc(s, func(raw string) string {
		u, err := url.Parse(raw)
		if err != nil || u.Host == "" {
			return "[地址]"
		}
		return u.Scheme + "://" + u.Host
	})
	return reBareGitHubPath.ReplaceAllString(s, "$1/[地址]")
}

// transportError 將傳輸層錯誤（url.Error 等）收窄做分類文案：
// / 唔原樣拋 URL／帳號路徑，淨講超時／DNS／連接中斷／證書。
// / HTTP status 由呼叫方另外保留（例如「HTTP 404」）。
func transportError(err error) error {
	if err == nil {
		return nil
	}
	var urlErr *url.Error
	if errors.As(err, &urlErr) && urlErr.Err != nil {
		err = urlErr.Err
	}
	var dnsErr *net.DNSError
	var netErr net.Error
	switch {
	case errors.Is(err, context.DeadlineExceeded),
		errors.As(err, &netErr) && netErr.Timeout():
		return errors.New("连接超时，请检查网络后重试")
	case errors.As(err, &dnsErr):
		return errors.New("无法解析服务器地址，请检查网络后重试")
	case errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF):
		return errors.New("连接中断，请检查网络后重试")
	}
	text := strings.ToLower(err.Error())
	switch {
	case strings.Contains(text, "timeout"), strings.Contains(text, "deadline"):
		return errors.New("连接超时，请检查网络后重试")
	case strings.Contains(text, "no such host"), strings.Contains(text, "dns"):
		return errors.New("无法解析服务器地址，请检查网络后重试")
	case strings.Contains(text, "certificate"), strings.Contains(text, "tls"),
		strings.Contains(text, "x509"):
		return errors.New("安全连接失败，请检查网络后重试")
	case strings.Contains(text, "refused"), strings.Contains(text, "reset"),
		strings.Contains(text, "eof"), strings.Contains(text, "broken pipe"),
		strings.Contains(text, "connection"):
		return errors.New("连接中断，请检查网络后重试")
	}
	return errors.New("连接失败，请检查网络后重试")
}

func Truncate(s string, n int) string {
	s = strings.TrimSpace(s)
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n]) + "..."
}

func Pkcs7Unpad(src []byte, blockSize int) ([]byte, error) {
	if len(src) == 0 || len(src)%blockSize != 0 {
		return nil, errors.New("invalid pkcs7 length")
	}
	pad := int(src[len(src)-1])
	if pad == 0 || pad > blockSize || pad > len(src) {
		return nil, errors.New("invalid pkcs7 padding")
	}
	for _, v := range src[len(src)-pad:] {
		if int(v) != pad {
			return nil, errors.New("invalid pkcs7 padding bytes")
		}
	}
	return src[:len(src)-pad], nil
}

func Pkcs7Pad(src []byte, blockSize int) []byte {
	pad := blockSize - len(src)%blockSize
	return append(src, bytes.Repeat([]byte{byte(pad)}, pad)...)
}

func RandomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return ""
	}
	return hex.EncodeToString(b)
}
