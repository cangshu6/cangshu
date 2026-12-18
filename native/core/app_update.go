package core

import (
	"context"
	"errors"
	"regexp"
	"strconv"
)

// 更新檢查已改經同步伺服器（Dart StoreGate.checkUpdate，登入與否
// 都行伺服器 release 代理）。核心唔再直連倉庫查 Releases：
// repo 已轉私有，未登入直連必 404，寫死地址亦會洩露帳號路徑。
// 呢度只留版本比較純函數同退役入口，dispatch 形狀不變。

var nativeAppVersionPattern = regexp.MustCompile(`^v?(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?$`)

type nativeUpdateAsset struct {
	Name   string `json:"name"`
	URL    string `json:"url"`
	Size   int64  `json:"size"`
	Digest string `json:"digest,omitempty"`
}

type nativeUpdate struct {
	Available bool                `json:"available"`
	Version   string              `json:"version,omitempty"`
	URL       string              `json:"url,omitempty"`
	Assets    []nativeUpdateAsset `json:"assets,omitempty"`
}

type nativeAppVersion struct {
	major, minor, patch, build int
}

func parseNativeAppVersion(version string) (nativeAppVersion, bool) {
	match := nativeAppVersionPattern.FindStringSubmatch(version)
	if match == nil {
		return nativeAppVersion{}, false
	}
	parts := make([]int, 4)
	for i := 0; i < 3; i++ {
		n, err := strconv.Atoi(match[i+1])
		if err != nil {
			return nativeAppVersion{}, false
		}
		parts[i] = n
	}
	if match[4] != "" {
		n, err := strconv.Atoi(match[4])
		if err != nil {
			return nativeAppVersion{}, false
		}
		parts[3] = n
	}
	return nativeAppVersion{parts[0], parts[1], parts[2], parts[3]}, true
}

// compareNativeAppVersions 以 (major, minor, patch, build) 字典序
// 比較，build 缺失當 0；任一格式壞回 ok=false。
func compareNativeAppVersions(a, b string) (int, bool) {
	left, okLeft := parseNativeAppVersion(a)
	right, okRight := parseNativeAppVersion(b)
	if !okLeft || !okRight {
		return 0, false
	}
	leftParts := [4]int{left.major, left.minor, left.patch, left.build}
	rightParts := [4]int{right.major, right.minor, right.patch, right.build}
	for i := 0; i < 4; i++ {
		if leftParts[i] != rightParts[i] {
			if leftParts[i] < rightParts[i] {
				return -1, true
			}
			return 1, true
		}
	}
	return 0, true
}

func nativeAppBuildNumber(version string) (int, bool) {
	parsed, ok := parseNativeAppVersion(version)
	return parsed.build, ok
}

// checkUpdate 退役：永遠回通用錯誤，唔上網、唔帶任何地址。
// 真更新檢查行 Dart StoreGate 經同步伺服器。
func (engine *nativeEngine) checkUpdate(ctx context.Context, version string) (nativeUpdate, error) {
	if _, ok := parseNativeAppVersion(version); !ok {
		return nativeUpdate{}, errors.New("应用版本号无效")
	}
	return nativeUpdate{}, errors.New("检查更新失败，请稍后再试")
}
