package core

type nativeSourceInfo struct {
	ID              string               `json:"id"`
	Name            string               `json:"name"`
	Description     string               `json:"description"`
	Group           string               `json:"group"`
	GroupName       string               `json:"groupName"`
	EntryName       string               `json:"entryName"`
	Available       bool                 `json:"available"`
	Search          bool                 `json:"search"`
	Suggestions     bool                 `json:"suggestions"`
	Recommendations bool                 `json:"recommendations"`
	Danmaku         bool                 `json:"danmaku"`
	Devices         bool                 `json:"devices"`
	Account         bool                 `json:"account"`
	Metadata        bool                 `json:"metadata"`
	Library         bool                 `json:"library"`
	Adult           bool                 `json:"adult"`
	VIPPrompt       bool                 `json:"vipPrompt"`
	CoverAlign      string               `json:"coverAlign,omitempty"`
	ImageDecrypt    *ImageDecrypt        `json:"imageDecrypt,omitempty"`
	ImageDecrypts   []*ImageDecrypt      `json:"imageDecrypts,omitempty"`
	AuthURL         string               `json:"authUrl,omitempty"`
	LibraryKinds    []LibraryKind        `json:"libraryKinds,omitempty"`
	BaseURL         string               `json:"baseUrl,omitempty"`
	Hosts           []string             `json:"hosts,omitempty"`
	Auth            *ModuleAuth          `json:"auth,omitempty"`
	Settings        []ModuleSetting      `json:"settings,omitempty"`
	DetailActions   []ModuleDetailAction `json:"detailActions,omitempty"`
	BrowserFetch    bool                 `json:"browserFetch,omitempty"`
	VerifyURL       string               `json:"verifyUrl,omitempty"`
	CoverAspect     string               `json:"coverAspect,omitempty"`
	Live            bool                 `json:"live,omitempty"`
	LivePublic      bool                 `json:"livePublic,omitempty"`
	Comic           bool                 `json:"comic,omitempty"`
	Image           bool                 `json:"image,omitempty"`
	Novel           bool                 `json:"novel,omitempty"`
	ShortDrama      bool                 `json:"shortDrama,omitempty"`
	HasShortDrama   bool                 `json:"hasShortDrama,omitempty"`
	ShortVideo      bool                 `json:"shortVideo,omitempty"`
	// SameCodeVersions 是模組申報「同一番號有多個版本」
	// （manifest sameCodeVersions）：前端詳情頁據此決定係咪
	// 經 relatedVersions 查同一模組嘅其他版本。
	SameCodeVersions bool `json:"sameCodeVersions,omitempty"`
	// Download 是模組申報可唔可以下載（manifest download，
	// 未申報預設 true）；false 時前端隱藏下載入口。
	Download bool `json:"download"`
	// Origin 是安裝來源（store/builtin/local，空=舊安裝未記錄）。
	Origin string `json:"origin,omitempty"`
	// MacCms 標記伺服器管理嘅 MacCMS 通用源（影視庫）：前端用嚟
	// 同伺服器清單快取取聯集做影視庫範圍，快取過時/部分都唔會
	// 令已註冊嘅源喺選擇器消失。
	MacCms bool `json:"maccms,omitempty"`
	// TabOnly 標記只喺專屬 tab 出現嘅核心內建源（JavBus 日本AV）：
	// 前端唔將佢放入探索頁來源清單/模組頁。
	TabOnly bool `json:"tabOnly,omitempty"`
	// Scope 是子软件命名空间（video/comic/...）。
	Scope string `json:"scope,omitempty"`
}

func (engine *nativeEngine) sourceList() []nativeSourceInfo {
	registered := registeredDescriptors()
	list := make([]nativeSourceInfo, 0, len(registered))
	for _, descriptor := range registered {
		id := descriptor.ID
		p, ok := engine.downloader.provider(id)
		if !ok {
			continue
		}
		origin := engine.downloader.moduleOrigin(id)
		// MacCMS 伺服器站源唔係模組，但屬第一方管理：來源當
		// builtin，前端篩選等 store/builtin 限定功能照常可用。
		// 仓鼠：内置/服务器源已停用注册，这里只剩用户导入模块。
		info := nativeSourceInfo{
			ID: id, Name: descriptor.Name, Description: descriptor.Description,
			Group: descriptor.Group, GroupName: descriptor.GroupName, EntryName: descriptor.EntryName,
			Available: nativeSourceAvailable(id), VIPPrompt: !descriptor.SkipVIPPrompt, Adult: descriptor.Adult,
			CoverAlign: descriptor.CoverAlign, ImageDecrypt: descriptor.ImageDecrypt, ImageDecrypts: descriptor.ImageDecrypts, AuthURL: descriptor.AuthURL, LibraryKinds: descriptor.LibraryKinds,
			BaseURL: descriptor.BaseURL, Hosts: descriptor.Hosts, Auth: descriptor.Auth, Settings: descriptor.Settings,
			DetailActions: descriptor.DetailActions, BrowserFetch: descriptor.BrowserFetch, VerifyURL: descriptor.VerifyURL,
			CoverAspect: descriptor.CoverAspect, Live: descriptor.Live, LivePublic: descriptor.LivePublic, Comic: descriptor.Comic, Image: descriptor.Image, Novel: descriptor.Novel, ShortDrama: descriptor.ShortDrama, HasShortDrama: descriptor.HasShortDrama, ShortVideo: descriptor.ShortVideo, SameCodeVersions: descriptor.SameCodeVersions,
			Download: !descriptor.NoDownload,
			Origin:   origin,
			MacCms:   isMacCmsSource(id),
			TabOnly:  descriptor.TabOnly,
			Scope:    engine.downloader.moduleScopeOf(id),
		}
		_, search := providerAs[Searcher](p)
		_, warningSearch := providerAs[WarningSearcher](p)
		info.Search = search || warningSearch
		_, info.Suggestions = providerAs[Suggester](p)
		_, info.Recommendations = providerAs[Recommender](p)
		_, info.Danmaku = providerAs[DanmakuProvider](p)
		_, info.Devices = providerAs[DeviceProvider](p)
		_, info.Account = providerAs[AccountProvider](p)
		_, info.Metadata = providerAs[MetadataEnricher](p)
		_, info.Library = providerAs[LibraryProvider](p)
		list = append(list, info)
	}
	return list
}
