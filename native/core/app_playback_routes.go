package core

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"sort"
	"strings"
	"time"
)

type nativePlaybackChoice struct {
	source        string
	danmakuSource string
	danmakuSeries string
	danmakuVideo  string
	media         []ProviderMedia
	index         int
	qualities     []int
	qualityLabels map[int]string
	streamSession string
	created       time.Time
	adBlock       bool
}

var errPlaybackCredentialExpired = errors.New("播放凭证已过期，请重新解析播放")

func nativePlaybackChoices(media ProviderMedia, quality int) nativePlaybackChoice {
	choice := nativePlaybackChoice{qualities: []int{}, adBlock: true}
	seen := map[string]bool{}
	qualities := map[int]bool{}
	labels := map[int][]string{}
	for _, option := range append([]ProviderMedia{media}, media.Variants...) {
		if !IsProviderHTTPMediaURL(option.URL) {
			continue
		}
		identity := option.URL + "\x00" + option.Referer + "\x00" + hex.EncodeToString(option.CENCKey) + "\x00" + hex.EncodeToString(option.HLSKey)
		if seen[identity] {
			continue
		}
		seen[identity] = true
		option.Variants = nil
		// 副線路未自帶字幕時沿用主線路申報嘅字幕（字幕同內容
		// 一致，與畫質線路無關）。
		if len(option.Subtitles) == 0 {
			option.Subtitles = media.Subtitles
		}
		choice.media = append(choice.media, option)
		if option.Quality > 0 {
			qualities[option.Quality] = true
			if label := strings.TrimSpace(option.Label); label != "" {
				found := false
				for _, existing := range labels[option.Quality] {
					if existing == label {
						found = true
						break
					}
				}
				if !found {
					labels[option.Quality] = append(labels[option.Quality], label)
				}
			}
		}
	}
	if len(labels) > 0 {
		choice.qualityLabels = map[int]string{}
		for value, names := range labels {
			choice.qualityLabels[value] = strings.Join(names, " / ")
		}
	}
	sort.SliceStable(choice.media, func(i, j int) bool { return choice.media[i].Quality > choice.media[j].Quality })
	for value := range qualities {
		choice.qualities = append(choice.qualities, value)
	}
	sort.Sort(sort.Reverse(sort.IntSlice(choice.qualities)))
	if quality > 0 && qualities[quality] {
		filtered := make([]ProviderMedia, 0, len(choice.media))
		for _, option := range choice.media {
			if option.Quality == quality {
				filtered = append(filtered, option)
			}
		}
		choice.media = filtered
	}
	return choice
}

func (engine *nativeEngine) streamServer() (*nativeStreamServer, error) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if engine.stream == nil {
		stream, err := newNativeStreamServer(engine.downloader)
		if err != nil {
			return nil, err
		}
		engine.stream = stream
	}
	return engine.stream, nil
}

func (engine *nativeEngine) nativeOpenPlayback(ctx context.Context, choice nativePlaybackChoice) (nativePlan, error) {
	if err := ctx.Err(); err != nil {
		return nativePlan{}, err
	}
	if choice.index < 0 || choice.index >= len(choice.media) {
		return nativePlan{}, errors.New("该集没有其他可用的播放线路")
	}
	media := choice.media[choice.index]
	if !IsProviderHTTPMediaURL(media.URL) {
		return nativePlan{}, errors.New("站源未返回有效的播放地址")
	}
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		return nativePlan{}, errors.New("无法初始化播放会话")
	}
	plan := nativePlan{
		DanmakuID: choice.danmakuVideo,
		URL:       media.URL, Headers: map[string]string{"User-Agent": UserAgent, "Referer": media.Referer},
		Key: hex.EncodeToString(media.CENCKey), Quality: media.Quality, Qualities: choice.qualities,
		Label: media.Label, QualityLabels: choice.qualityLabels,
		RouteIndex: choice.index, RouteCount: len(choice.media), Session: hex.EncodeToString(tokenBytes),
	}
	if media.Credentials != nil && !media.Credentials.Expires.IsZero() {
		if !time.Now().Before(media.Credentials.Expires) {
			return nativePlan{}, errPlaybackCredentialExpired
		}
		plan.ExpiresAt = media.Credentials.Expires.UnixMilli()
	}
	stream, err := engine.streamServer()
	if err != nil {
		return nativePlan{}, err
	}
	if err := stream.ensureLoopback(ctx); err != nil {
		return nativePlan{}, err
	}
	plan.URL, choice.streamSession = stream.nativeOpen(choice.source, media, choice.adBlock)
	choice.created = time.Now()
	engine.mu.Lock()
	if engine.playbacks == nil {
		engine.playbacks = map[string]nativePlaybackChoice{}
	}
	var expired []string
	for token, old := range engine.playbacks {
		if time.Since(old.created) > 12*time.Hour {
			expired = append(expired, old.streamSession)
			delete(engine.playbacks, token)
		}
	}
	if len(engine.playbacks) >= 8 {
		oldest := ""
		for token, old := range engine.playbacks {
			if oldest == "" || old.created.Before(engine.playbacks[oldest].created) {
				oldest = token
			}
		}
		expired = append(expired, engine.playbacks[oldest].streamSession)
		delete(engine.playbacks, oldest)
	}
	engine.playbacks[plan.Session] = choice
	engine.mu.Unlock()
	for _, token := range expired {
		stream.nativeRelease(token)
	}
	if err := ctx.Err(); err != nil {
		engine.nativeReleasePlayback(plan.Session)
		return nativePlan{}, err
	}
	// 外掛字幕：模組申報咗就下載成本地檔（帶媒體授權），失敗
	// 嗰條跳過，唔阻播放；前端經 SubtitleTrack.uri 載入。
	plan.Subtitles = engine.subtitles.fetchAll(ctx, media.Subtitles, media.Referer)
	return plan, nil
}

func (engine *nativeEngine) nativeNextPlayback(ctx context.Context, session string) (nativePlan, error) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[session]
	engine.mu.Unlock()
	if !exists {
		return nativePlan{}, errors.New("播放线路已失效，请重新解析播放")
	}
	choice.index++
	return engine.nativeOpenPlayback(ctx, choice)
}

func (engine *nativeEngine) nativeReleasePlayback(session string) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[session]
	delete(engine.playbacks, session)
	stream := engine.stream
	engine.mu.Unlock()
	if exists && stream != nil && choice.streamSession != "" {
		stream.nativeRelease(choice.streamSession)
	}
}
