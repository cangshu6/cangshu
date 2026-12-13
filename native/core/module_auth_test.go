package core

import "testing"

func TestNormalizeModuleAuthLocalStorage(t *testing.T) {
	auth := normalizeModuleAuth(&ModuleAuth{
		Type:         "browser",
		URL:          "https://example.com/login",
		LocalStorage: []string{" token ", "token", "", "refreshToken"},
	})
	if auth == nil {
		t.Fatal("expected auth, got nil")
	}
	if len(auth.LocalStorage) != 2 || auth.LocalStorage[0] != "token" ||
		auth.LocalStorage[1] != "refreshToken" {
		t.Fatalf("unexpected localStorage keys: %v", auth.LocalStorage)
	}

	// 未申報時維持 nil，JSON 不輸出 localStorage 欄位。
	plain := normalizeModuleAuth(&ModuleAuth{Type: "browser"})
	if plain == nil || plain.LocalStorage != nil {
		t.Fatalf("expected no localStorage keys, got %v", plain)
	}

	// 非 browser 型不保留 localStorage 申報。
	form := normalizeModuleAuth(&ModuleAuth{
		Type:         "form",
		Fields:       []ModuleAuthField{{ID: "user", Label: "User"}},
		LocalStorage: []string{"token"},
	})
	if form == nil || form.LocalStorage != nil {
		t.Fatalf("form auth should drop localStorage, got %v", form)
	}
}
