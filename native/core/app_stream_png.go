package core

// PNG-wrapped HLS 解包（泛用，格式驅動，唔寫死任何模組 id）。
//
// 部分來源將 HLS 清單同分片包喺 PNG 檔入面：自訂 chunk "roUd"
// 嘅 payload 第一個 byte 係 flag，0 = 原始位元組（分片多數係
// MPEG-TS），1 = zlib 壓縮（清單多數係 m3u8 文字）。串流代理
// 偵測到 PNG 簽名 + roUd chunk 就改派 payload，播放器先收到
// 真正嘅 TS／清單而唔係 PNG bytes。偵測唔到或解包失敗一律
// 原樣透傳，行為同之前一致。

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"net/http"
)

var nativePNGSignature = []byte{0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a}

// nativeUnpackPNGHLS 若 data 係含 roUd chunk 嘅 PNG，回傳解包後
// 嘅 payload 同 true；否則回傳 nil, false。
func nativeUnpackPNGHLS(data []byte) ([]byte, bool) {
	if len(data) < len(nativePNGSignature)+8 || !bytes.HasPrefix(data, nativePNGSignature) {
		return nil, false
	}
	offset := len(nativePNGSignature)
	for offset+8 <= len(data) {
		length := int(binary.BigEndian.Uint32(data[offset : offset+4]))
		chunkType := string(data[offset+4 : offset+8])
		start := offset + 8
		if length < 0 || start+length+4 > len(data) {
			return nil, false
		}
		if chunkType == "roUd" {
			payload := data[start : start+length]
			if len(payload) < 1 {
				return nil, false
			}
			switch payload[0] {
			case 0:
				return payload[1:], true
			case 1:
				reader, err := zlib.NewReader(bytes.NewReader(payload[1:]))
				if err != nil {
					return nil, false
				}
				defer reader.Close()
				out, err := io.ReadAll(io.LimitReader(reader, 64<<20))
				if err != nil {
					return nil, false
				}
				return out, true
			default:
				return nil, false
			}
		}
		offset = start + length + 4
	}
	return nil, false
}

// markPNGWrapped 記低呢個 session 嘅分片係 PNG 包裝。之後分片
// 請求唔再轉發播放器嘅 Range 去上游（嗰個偏移係對解包後 TS，
// 攞返嚟嘅 PNG 中段切片連簽名都冇，peek 認唔出），改為全量
// 攞、解包、ServeContent 按 Range 派切片。
func (session *nativeStreamSession) markPNGWrapped() {
	session.mu.Lock()
	session.pngWrappedSegments = true
	session.mu.Unlock()
}

func (session *nativeStreamSession) pngWrapped() bool {
	session.mu.Lock()
	defer session.mu.Unlock()
	return session.pngWrappedSegments
}

// nativeFetchSegmentFull 唔帶 Range 全量攞一個分片。帶 Range 嘅
// 分片請求 peek 見 PNG 簽名嗰陣，手上嘅 206 切片解唔到包，要
// 全量重攞先解到 roUd chunk。
func (stream *nativeStreamServer) nativeFetchSegmentFull(ctx context.Context, session *nativeStreamSession, asset nativeStreamAsset) ([]byte, error) {
	upstream, err := http.NewRequestWithContext(ctx, http.MethodGet, asset.address, nil)
	if err != nil {
		return nil, err
	}
	upstream.Header.Set("User-Agent", UserAgent)
	upstream.Header.Set("Referer", session.referer)
	response, err := stream.nativeRequest(upstream)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, errors.New("分片全量读取失败")
	}
	body, err := io.ReadAll(io.LimitReader(response.Body, 32<<20+1))
	if err != nil || len(body) > 32<<20 {
		return nil, errors.New("分片过大或读取失败")
	}
	return body, nil
}
