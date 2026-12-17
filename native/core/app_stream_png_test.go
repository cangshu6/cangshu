package core

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

// pngWrappedSegment 砌一個含 roUd chunk（flag 0 = 原始位元組）嘅 PNG，
// 模擬部分來源將 TS 分片包喺 PNG 入面嘅格式。
func pngWrappedSegment(payload []byte) []byte {
	var out bytes.Buffer
	out.Write(nativePNGSignature)
	writeChunk := func(kind string, data []byte) {
		var size [4]byte
		binary.BigEndian.PutUint32(size[:], uint32(len(data)))
		out.Write(size[:])
		out.WriteString(kind)
		out.Write(data)
		out.Write([]byte{0, 0, 0, 0}) // CRC，解包唔驗
	}
	writeChunk("IHDR", make([]byte, 13))
	writeChunk("roUd", append([]byte{0}, payload...))
	writeChunk("IEND", nil)
	return out.Bytes()
}

func tsPayload(packets int) []byte {
	data := make([]byte, packets*188)
	for i := 0; i < packets; i++ {
		data[i*188] = 0x47
		for j := 1; j < 188; j++ {
			data[i*188+j] = byte(i)
		}
	}
	return data
}

type rangeRecorder struct {
	mu     sync.Mutex
	ranges []string
}

func (recorder *rangeRecorder) handler(body []byte, contentType string) http.HandlerFunc {
	return func(writer http.ResponseWriter, request *http.Request) {
		recorder.mu.Lock()
		recorder.ranges = append(recorder.ranges, request.Header.Get("Range"))
		recorder.mu.Unlock()
		writer.Header().Set("Content-Type", contentType)
		http.ServeContent(writer, request, "segment", time.Time{}, bytes.NewReader(body))
	}
}

func (recorder *rangeRecorder) seen() []string {
	recorder.mu.Lock()
	defer recorder.mu.Unlock()
	return append([]string{}, recorder.ranges...)
}

func openSegmentURL(t *testing.T, stream *nativeStreamServer, playlist string) string {
	t.Helper()
	local, token := stream.nativeOpen("", ProviderMedia{
		URL:      "https://media.example/video/index.m3u8",
		Playlist: playlist,
	}, false)
	t.Cleanup(func() { stream.nativeRelease(token) })
	response, err := http.Get(local)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(response.Body)
	_ = response.Body.Close()
	for _, line := range strings.Split(string(body), "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "http://") && !strings.HasSuffix(line, ".m3u8") {
			return line
		}
	}
	t.Fatalf("播放列表冇分片行：%s", body)
	return ""
}

func getRange(t *testing.T, address, rangeHeader string) (int, http.Header, []byte) {
	t.Helper()
	request, err := http.NewRequest(http.MethodGet, address, nil)
	if err != nil {
		t.Fatal(err)
	}
	if rangeHeader != "" {
		request.Header.Set("Range", rangeHeader)
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, _ := io.ReadAll(response.Body)
	return response.StatusCode, response.Header, body
}

// 播放器（mpv/media_kit）攞 HLS 分片會帶 Range: bytes=0-。上游回 206
// PNG 切片嗰陣代理唔可以原樣透傳，否則播放器收到 PNG bytes 解唔到
// TS，會逐片跳過、一播就跳到尾。代理要全量重攞、解包，再按播放器
// 嘅 Range 派解包後嘅 TS。
func TestStreamPNGSegmentRangeRequest(t *testing.T) {
	payload := tsPayload(10)
	recorder := &rangeRecorder{}
	upstream := httptest.NewServer(recorder.handler(pngWrappedSegment(payload), "image/png"))
	defer upstream.Close()

	stream, err := newNativeStreamServer(&Downloader{client: &http.Client{}})
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	segment := openSegmentURL(t, stream,
		"#EXTM3U\n#EXTINF:4,\n"+upstream.URL+"/seg1.png\n#EXT-X-ENDLIST")

	status, header, body := getRange(t, segment, "bytes=0-")
	if status != http.StatusPartialContent {
		t.Fatalf("bytes=0- 狀態 %d，body %q", status, body[:min(len(body), 32)])
	}
	if !bytes.Equal(body, payload) {
		t.Fatalf("bytes=0- 回嘅唔係解包 TS：頭 8 bytes % x，長 %d，期望長 %d",
			body[:min(len(body), 8)], len(body), len(payload))
	}
	if header.Get("Content-Type") != "video/MP2T" {
		t.Fatalf("Content-Type %q", header.Get("Content-Type"))
	}
	wantRange := fmt.Sprintf("bytes 0-%d/%d", len(payload)-1, len(payload))
	if header.Get("Content-Range") != wantRange {
		t.Fatalf("Content-Range %q，期望 %q", header.Get("Content-Range"), wantRange)
	}

	// 之後嘅中段 Range（seek）一樣要派解包 TS 嘅切片，唔可以派 PNG
	// 中段切片（嗰段連 PNG 簽名都冇，靠 peek 認唔出）。
	status, header, body = getRange(t, segment, "bytes=100-199")
	if status != http.StatusPartialContent || !bytes.Equal(body, payload[100:200]) {
		t.Fatalf("bytes=100-199 狀態 %d，body 長 %d，期望 TS[100:200]", status, len(body))
	}
	wantRange = fmt.Sprintf("bytes 100-199/%d", len(payload))
	if header.Get("Content-Range") != wantRange {
		t.Fatalf("Content-Range %q，期望 %q", header.Get("Content-Range"), wantRange)
	}
}

// 普通 TS 分片唔受影響：Range 照轉發上游、切片原樣回，唔好因為
// PNG 修復變成全量緩衝或者重攞兩次。
func TestStreamPlainSegmentRangePassThrough(t *testing.T) {
	payload := tsPayload(10)
	recorder := &rangeRecorder{}
	upstream := httptest.NewServer(recorder.handler(payload, "video/MP2T"))
	defer upstream.Close()

	stream, err := newNativeStreamServer(&Downloader{client: &http.Client{}})
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	segment := openSegmentURL(t, stream,
		"#EXTM3U\n#EXTINF:4,\n"+upstream.URL+"/seg1.ts\n#EXT-X-ENDLIST")

	status, _, body := getRange(t, segment, "bytes=10-19")
	if status != http.StatusPartialContent || !bytes.Equal(body, payload[10:20]) {
		t.Fatalf("普通分片 Range 狀態 %d，body % x", status, body)
	}
	// 預取可能順手攞同一分片（無 Range），但帶 Range 嘅上游請求
	// 應該只有播放器嗰一次原樣轉發。
	ranged := 0
	for _, value := range recorder.seen() {
		if value == "bytes=10-19" {
			ranged++
		}
	}
	if ranged != 1 {
		t.Fatalf("上游收到 Range 請求 %v", recorder.seen())
	}
}
