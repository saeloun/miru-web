package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func loginInput(t *testing.T, value string) *os.File {
	t.Helper()
	path := filepath.Join(t.TempDir(), "stdin")
	if err := os.WriteFile(path, []byte(value), 0600); err != nil {
		t.Fatal(err)
	}
	file, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { file.Close() })
	return file
}

func TestLoginSecondFactor(t *testing.T) {
	for _, code := range []string{"123456", "abcd-efgh-ijkl"} {
		t.Run(code, func(t *testing.T) {
			t.Setenv("HOME", t.TempDir())
			requests := 0
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				requests++
				if r.Method != "POST" || r.Header.Get("Authorization") != "" || r.URL.RawQuery != "" {
					t.Error("unexpected authentication request")
				}
				var body map[string]any
				if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
					t.Fatal(err)
				}
				switch r.URL.Path {
				case "/api/v1/users/login":
					if body["app"] != "miru-cli" || body["user"].(map[string]any)["password"] != "synthetic-password" {
						t.Error("incorrect password request")
					}
					http.SetCookie(w, &http.Cookie{Name: "binding", Value: "synthetic-binding", Path: "/", HttpOnly: true})
					fmt.Fprint(w, `{"requires_totp":true,"pending_token":"synthetic-challenge","cli_session":{"token":"premature-token"}}`)
				case "/api/v1/users/totp/authenticate":
					cookie, err := r.Cookie("binding")
					if err != nil || cookie.Value != "synthetic-binding" {
						t.Error("missing binding cookie")
					}
					field := "recovery_code"
					if code == "123456" {
						field = "code"
					}
					if body["pending_token"] != "synthetic-challenge" || body[field] != code || len(body) != 2 {
						t.Error("incorrect factor request")
					}
					if _, err := loadConfig(); err == nil {
						t.Error("token persisted before verification")
					}
					fmt.Fprint(w, `{"user":{"email":"synthetic@example.test"},"cli_session":{"token":"verified-token","expires_at":"2030-01-01"}}`)
				default:
					t.Error("unexpected request path")
				}
			}))
			defer server.Close()
			var output bytes.Buffer
			if err := loginWithIO([]string{"--base-url", server.URL, "--email", "synthetic@example.test"}, loginInput(t, "synthetic-password\n"+code+"\n"), &output); err != nil {
				t.Fatal(err)
			}
			stored, err := loadConfig()
			if err != nil || stored.Token != "verified-token" || requests != 2 {
				t.Fatalf("login incomplete: %v, requests %d", err, requests)
			}
			for _, secret := range []string{code, "synthetic-password", "synthetic-challenge", "synthetic-binding", "verified-token", "premature-token"} {
				if strings.Contains(output.String(), secret) {
					t.Error("secret printed")
				}
			}
			data, err := os.ReadFile(mustConfigPath(t))
			if err != nil {
				t.Fatal(err)
			}
			if strings.Contains(string(data), "challenge") || strings.Contains(string(data), "binding") {
				t.Error("challenge persisted")
			}
		})
	}
}

func mustConfigPath(t *testing.T) string {
	t.Helper()
	path, err := configFilePath()
	if err != nil {
		t.Fatal(err)
	}
	return path
}

func TestLoginOrdinary(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"user":{"email":"synthetic@example.test"},"cli_session":{"token":"verified-token"}}`)
	}))
	defer server.Close()
	var output bytes.Buffer
	if err := loginWithIO([]string{"--base-url", server.URL, "--email", "synthetic@example.test"}, loginInput(t, "synthetic-password\n"), &output); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(output.String(), "Authenticator") {
		t.Error("ordinary login prompted for factor")
	}
}

func TestLoginFailuresPreserveConfig(t *testing.T) {
	cases := []struct {
		name, first, second, input string
		status                     int
	}{
		{"invalid code", `{"requires_totp":true,"pending_token":"synthetic-challenge"}`, `{"error":"123456 synthetic-password synthetic-challenge"}`, "synthetic-password\n123456\n", 422},
		{"missing input", `{"requires_totp":true,"pending_token":"synthetic-challenge"}`, "", "synthetic-password\n", 200},
		{"missing challenge", `{"requires_totp":true}`, "", "synthetic-password\n", 200},
		{"passkey", `{"requires_passkey":true}`, "", "synthetic-password\n", 200},
		{"missing token", `{}`, "", "synthetic-password\n", 200},
		{"incomplete factor", `{"requires_totp":true,"pending_token":"synthetic-challenge"}`, `{"requires_totp":true,"cli_session":{"token":"bad-token"}}`, "synthetic-password\n123456\n", 200},
		{"malformed response", `{"requires_totp":true,"pending_token":"synthetic-challenge"}`, `123456 invalid json`, "synthetic-password\n123456\n", 200},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("HOME", t.TempDir())
			original := config{BaseURL: "https://original.example.test", Token: "old-token"}
			if err := saveConfig(original); err != nil {
				t.Fatal(err)
			}
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path == "/api/v1/users/login" {
					fmt.Fprint(w, tc.first)
				} else {
					w.WriteHeader(tc.status)
					fmt.Fprint(w, tc.second)
				}
			}))
			defer server.Close()
			var output bytes.Buffer
			err := loginWithIO([]string{"--base-url", server.URL, "--email", "synthetic@example.test"}, loginInput(t, tc.input), &output)
			if err == nil {
				t.Fatal("expected login failure")
			}
			for _, secret := range []string{"synthetic-password", "synthetic-challenge", "123456", "bad-token"} {
				if strings.Contains(output.String()+err.Error(), secret) {
					t.Error("secret printed in failure")
				}
			}
			stored, err := loadConfig()
			if err != nil || stored != original {
				t.Error("failed login changed stored credentials")
			}
		})
	}
}

func TestLoginRejectsSecretArguments(t *testing.T) {
	for _, args := range [][]string{{"--password", "synthetic-secret"}, {"--code", "123456"}, {"--recovery-code", "synthetic-secret"}, {"synthetic-secret"}, {"--email", "x", "synthetic-secret"}} {
		var output bytes.Buffer
		err := loginWithIO(args, loginInput(t, ""), &output)
		if err == nil || strings.Contains(err.Error(), "synthetic-secret") || strings.Contains(err.Error(), "123456") || output.Len() != 0 {
			t.Fatal("secret argument not safely rejected")
		}
	}
}

func TestLoginDoesNotFollowRedirects(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	forwarded := false
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { forwarded = true }))
	defer target.Close()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL, http.StatusTemporaryRedirect)
	}))
	defer server.Close()
	var output bytes.Buffer
	err := loginWithIO([]string{"--base-url", server.URL, "--email", "synthetic@example.test"}, loginInput(t, "synthetic-password\n"), &output)
	if err == nil || forwarded {
		t.Fatal("credentials followed redirect")
	}
	if _, err := loadConfig(); err == nil {
		t.Error("redirect created config")
	}
}

func TestLoginPasskeyRejection(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnprocessableEntity)
		fmt.Fprint(w, `{"error":"This account requires a passkey. Sign in from the web app to continue."}`)
	}))
	defer server.Close()
	var output bytes.Buffer
	err := loginWithIO([]string{"--base-url", server.URL, "--email", "synthetic@example.test"}, loginInput(t, "synthetic-password\n"), &output)
	if err == nil || !strings.Contains(err.Error(), "passkey") {
		t.Fatal("missing passkey guidance")
	}
	if _, err := loadConfig(); err == nil {
		t.Error("passkey rejection saved a token")
	}
}
