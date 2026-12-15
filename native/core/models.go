package core

import (
	"encoding/json"
	"strconv"
	"strings"
)

type Drama struct {
	VIP               *bool              `json:"vip,omitempty"`
	ID                string             `json:"id"`
	Source            string             `json:"source,omitempty"`
	SourceID          string             `json:"sourceId,omitempty"`
	Title             string             `json:"title"`
	Name              string             `json:"name"`
	Desc              string             `json:"desc"`
	Intro             string             `json:"intro"`
	Cover             any                `json:"cover"`
	CoverURL          any                `json:"coverUrl"`
	CoverURLSnake     any                `json:"cover_url"`
	Image             any                `json:"image"`
	ImageURL          any                `json:"imageUrl"`
	ImageURLSnake     any                `json:"image_url"`
	Img               any                `json:"img"`
	Pic               any                `json:"pic"`
	Picture           any                `json:"picture"`
	Poster            any                `json:"poster"`
	Thumb             any                `json:"thumb"`
	Thumbnail         any                `json:"thumbnail"`
	TotalEpisode      any                `json:"totalEpisode"`
	TotalEpisodeSnake any                `json:"total_episode"`
	ChapterCount      any                `json:"chapterCount"`
	ChapterCountSnake any                `json:"chapter_count"`
	EpisodeCount      any                `json:"episodeCount"`
	EpisodeCountSnake any                `json:"episode_count"`
	Total             any                `json:"total"`
	Episodes          any                `json:"episodes"`
	Duration          any                `json:"duration"`
	ChannelName       string             `json:"channelName"`
	Category          string             `json:"category"`
	CategoryName      string             `json:"categoryName"`
	CategoryNameSnake string             `json:"category_name"`
	TypeName          string             `json:"typeName"`
	TypeNameSnake     string             `json:"type_name"`
	SortName          string             `json:"sortName"`
	SortNameSnake     string             `json:"sort_name"`
	Remark            string             `json:"remark,omitempty"`
	Badge             string             `json:"badge,omitempty"`
	// Badges 由模組在目錄/搜尋項目上申報（可選）：版本標籤短字串
	// （例如中文字幕、無碼流出），前端喺封面左上角以小 pill 顯示，
	// 方便用戶唔入詳情頁就分辨同一部片嘅唔同版本。邊啲 tag 算
	// 版本標籤完全由模組決定，app 唔寫死任何關鍵字。未申報時為空。
	Badges []string `json:"badges,omitempty"`
	Score             string             `json:"score,omitempty"`
	Views             string             `json:"views,omitempty"`
	Heat              string             `json:"heat,omitempty"`
	OnlineDate        string             `json:"onlineDate,omitempty"`
	Tags              []string           `json:"tags,omitempty"`
	ReleaseStatus     string             `json:"releaseStatus,omitempty"`
	// OpenAsSearch 由模組在目錄項目上申報：前端撳入此項目時改開搜尋頁
	//（以標題為搜尋詞），不入詳情頁。用於女優列表等「撳入即搜尋」項目。
	OpenAsSearch bool `json:"openAsSearch,omitempty"`
	// Folder 由模組在目錄項目上申報：前端撳入此項目時開文件夾目錄頁
	//（經 catalogPage 第三參數 opts.folder 傳文件夾 id，見
	// CatalogPageFiltered），不入詳情頁。文件夾嘅 sourceId 慣例係
	// "folder:<id>"，app 剝走前綴傳 id 俾模組。未申報時為 false。
	Folder bool `json:"folder,omitempty"`
	// Comic 由模組在目錄／詳情項目上申報：呢部係漫畫，前端詳情頁
	// 開漫畫閱讀器（唔入播放器），下載時當漫畫任務處理。同一模組
	// 可以同時有影片同漫畫項目（例如 WebDAV：影片文件夾同漫畫書
	// 文件夾並存）；未申報時為 false，沿用站源級 comic 設定。
	Comic bool `json:"comic,omitempty"`
	// Novel 由模組在目錄／詳情項目上申報：呢部係小說，前端詳情頁
	// 開小說閱讀器（唔入播放器）。同一模組可以同時有影片同小說
	// 項目（例如 WebDAV：影片文件夾同 .epub 書並存）；未申報時為
	// false，沿用站源級 novel 設定。
	Novel bool `json:"novel,omitempty"`
	// SeriesID/SeriesTitle 由模組在目錄/搜尋項目上申報：同一系列
	// （例如同一部劇嘅多季）共用同一 SeriesID，前端搜尋結果會將
	// 同 SeriesID 嘅項目合併成一張卡（標題用 SeriesTitle，顯示
	// 共 N 季），撳入詳情頁照常由模組自己合併多季。未申報時為空。
	SeriesID    string `json:"seriesId,omitempty"`
	SeriesTitle string `json:"seriesTitle,omitempty"`
	// Cast 由模組在 detail() 回傳的 drama 上申報（可選）：主演陣容，
	// 前端詳情頁在選集上方顯示。目錄/搜尋項目不帶此欄。
	Cast         []CastMember       `json:"cast,omitempty"`
	// Images 由模組在 detail() 回傳的 drama 上申報（可選）：劇照
	// URL 列表，前端詳情頁封面下橫碌顯示、撳入全屏左右滑。
	Images []string `json:"images,omitempty"`
	// TrailerURL 由模組在 detail() 回傳的 drama 上申報（可選）：
	// 站方公開預告片直鏈（mp4/m3u8），前端詳情頁有先出
	// 「預告片」掣。未申報/登入牆攞唔到時為空，唔出掣。
	TrailerURL string `json:"trailerUrl,omitempty"`
	// Diagnostic 由模組在 detail() 回傳的 drama 上申報（可選）：
	// 分類 token 字串（來源域名／頁面狀態／直鏈來源等），
	// 前端詳情頁解析成人話顯示俾用戶截圖診斷。唔含 cookie
	// 內容／帳號資料；NativeNormalize 清洗長度同字元集。
	Diagnostic string `json:"diagnostic,omitempty"`
	SortMetadata *sortMetadataState `json:"sortMetadata,omitempty"`
}

// CastMember 是 detail() 可選回傳的一位演員：name 必填，avatar
// （頭像 URL）與 role（飾演角色）可選；前端冇頭像時以首字佔位。
// actor 為模組自知的演員參照（例如女優 slug）：前端撳演員時，
// 有 actor 就以特殊分類 "actor:<actor>" 開該演員作品目錄
// （模組 catalogPage 須認得呢個前綴），冇就退回以名搜尋。
type CastMember struct {
	Name   string `json:"name"`
	Avatar string `json:"avatar,omitempty"`
	Role   string `json:"role,omitempty"`
	Actor  string `json:"actor,omitempty"`
}

func (d Drama) DisplayTitle() string {
	if strings.TrimSpace(d.Title) != "" {
		return d.Title
	}
	if strings.TrimSpace(d.Name) != "" {
		return d.Name
	}
	return "短剧"
}

type Chapter struct {
	VIP            bool            `json:"vip,omitempty"`
	ID             string          `json:"id"`
	Source         string          `json:"source,omitempty"`
	Title          string          `json:"title"`
	VideoURL       string          `json:"videoUrl"`
	CurrentEpisode json.RawMessage `json:"currentEpisode"`
	MediaSize      int64           `json:"mediaSize"`
	PageURL        string          `json:"pageUrl,omitempty"`
	Referer        string          `json:"referer,omitempty"`
	Vertical       *bool           `json:"vertical,omitempty"`
	MediaType      string          `json:"mediaType,omitempty"`
}

func (c Chapter) EpisodeString(fallback int) string {
	if len(c.CurrentEpisode) > 0 && string(c.CurrentEpisode) != "null" {
		var s string
		if err := json.Unmarshal(c.CurrentEpisode, &s); err == nil && strings.TrimSpace(s) != "" {
			return strings.TrimSpace(s)
		}
		var n int
		if err := json.Unmarshal(c.CurrentEpisode, &n); err == nil && n > 0 {
			return strconv.Itoa(n)
		}
		var f float64
		if err := json.Unmarshal(c.CurrentEpisode, &f); err == nil && f > 0 {
			return strconv.Itoa(int(f))
		}
	}
	return strconv.Itoa(fallback)
}

type Task struct {
	DramaID         string  `json:"dramaId"`
	DramaTitle      string  `json:"dramaTitle"`
	Chapter         Chapter `json:"chapter"`
	Index           int     `json:"index"`
	Total           int     `json:"total"`
	OutPath         string  `json:"outPath"`
	ReleaseStatus   string  `json:"releaseStatus,omitempty"`
	DownloadQuality int     `json:"downloadQuality,omitempty"`
}
