package gateway

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"github.com/go-jose/go-jose/v4"
	"golang.org/x/oauth2"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestBrowserLogin(t *testing.T) {
	cfg, _ := fixture(t)
	dir := t.TempDir()
	t.Setenv("HOMELAB_STATE_DIR", dir)
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	signer, err := jose.NewSigner(jose.SigningKey{Algorithm: jose.RS256, Key: key}, nil)
	if err != nil {
		t.Fatal(err)
	}
	var issuer string
	var auth url.Values
	mux := http.NewServeMux()
	mux.HandleFunc("/.well-known/openid-configuration", func(w http.ResponseWriter, r *http.Request) {
		respond(w, map[string]string{"issuer": issuer, "authorization_endpoint": issuer + "/authorize", "token_endpoint": issuer + "/token", "jwks_uri": issuer + "/keys", "userinfo_endpoint": issuer + "/userinfo"})
	})
	mux.HandleFunc("/keys", func(w http.ResponseWriter, r *http.Request) {
		respond(w, jose.JSONWebKeySet{Keys: []jose.JSONWebKey{{Key: &key.PublicKey, Use: "sig", Algorithm: "RS256"}}})
	})
	mux.HandleFunc("/token", func(w http.ResponseWriter, r *http.Request) {
		if r.FormValue("grant_type") == "refresh_token" {
			if r.FormValue("refresh_token") != "rotating" {
				w.Header().Set("Content-Type", "application/json")
				w.WriteHeader(400)
				respond(w, map[string]string{"error": "invalid_grant"})
				return
			}
			respond(w, map[string]string{"access_token": "refreshed", "refresh_token": "rotated", "token_type": "Bearer"})
			return
		}
		if r.FormValue("code") != "demo" || oauth2.S256ChallengeFromVerifier(r.FormValue("code_verifier")) != auth.Get("code_challenge") {
			w.WriteHeader(400)
			return
		}
		claims, _ := json.Marshal(map[string]any{"iss": issuer, "aud": cfg.config.ClientID, "sub": "test-person", "nonce": auth.Get("nonce"), "exp": time.Now().Add(time.Minute).Unix()})
		token, err := signer.Sign(claims)
		if err != nil {
			t.Error(err)
			return
		}
		serialized, err := token.CompactSerialize()
		if err != nil {
			t.Error(err)
			return
		}
		respond(w, map[string]string{"id_token": serialized, "token_type": "Bearer", "access_token": "for-userinfo", "refresh_token": "rotating"})
	})
	mux.HandleFunc("/userinfo", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") == "Bearer refreshed" {
			respond(w, map[string]any{"sub": "test-person", "groups": []string{"household"}})
			return
		}
		if r.Header.Get("Authorization") != "Bearer for-userinfo" {
			w.WriteHeader(401)
			return
		}
		respond(w, map[string]any{"sub": "test-person", "groups": []string{"operators"}})
	})
	provider := httptest.NewServer(mux)
	defer provider.Close()
	issuer = provider.URL
	cfg.config.Issuer = issuer
	h, err := New(context.Background(), cfg.config)
	if err != nil {
		t.Fatal(err)
	}
	verifier := oauth2.GenerateVerifier()
	start := request(h, "GET", "/v1/login?challenge="+oauth2.S256ChallengeFromVerifier(verifier), "", "")
	login, err := start.Result().Location()
	if err != nil {
		t.Fatal(err)
	}
	auth = login.Query()
	if auth.Get("nonce") == "" || auth.Get("code_challenge_method") != "S256" || auth.Get("redirect_uri") != cfg.config.Origin+"/v1/callback" {
		t.Fatal("bad login parameters")
	}
	callback := "/v1/callback?code=demo&state=" + auth.Get("state")
	if request(h, "GET", callback, "", "").Code != 403 {
		t.Fatal("accepted callback without browser cookie")
	}
	r := httptest.NewRequest("GET", callback, nil)
	r.AddCookie(start.Result().Cookies()[0])
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	dest, err := w.Result().Location()
	if err != nil || dest.Scheme != "homelab" || dest.Host != "login" {
		t.Fatal("callback failed", w.Code)
	}
	exchange := request(h, "POST", "/v1/session", "", `{"code":"`+dest.Query().Get("code")+`","verifier":"`+verifier+`"}`)
	var creds struct{ Token, WidgetToken string }
	if json.Unmarshal(exchange.Body.Bytes(), &creds) != nil || creds.Token == creds.WidgetToken {
		t.Fatal("invalid credentials")
	}
	h, err = New(context.Background(), cfg.config)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(request(h, "GET", "/v1/manifest", creds.Token, "").Body.String(), `"isAdmin":true`) {
		t.Fatal("missing admin role")
	}
	if request(h, "GET", "/v1/manifest", creds.WidgetToken, "").Code != 200 {
		t.Fatal("widget unavailable")
	}
	// Force periodic revalidation and simulate a group change.
	expire := func(expected string) {
		var store sessions
		if err := store.open(dir, cfg.config); err != nil {
			t.Fatal(err)
		}
		record := store.devices[digest(creds.Token)].record
		if record.Token.RefreshToken != expected {
			t.Fatal("unexpected refresh credential")
		}
		record.Checked = time.Now().Add(-2 * time.Hour)
		if err := store.persist(record); err != nil {
			t.Fatal(err)
		}
		h, err = New(context.Background(), cfg.config)
		if err != nil {
			t.Fatal(err)
		}
	}
	expire("rotating")
	if request(h, "GET", "/v1/manifest", creds.WidgetToken, "").Code != 200 {
		t.Fatal("widget failed to refresh")
	}
	if !strings.Contains(request(h, "GET", "/v1/manifest", creds.Token, "").Body.String(), `"isAdmin":false`) {
		t.Fatal("admin access survived group change")
	}
	expire("rotated")
	if request(h, "GET", "/v1/manifest", creds.Token, "").Code != 401 {
		t.Fatal("invalid grant survived")
	}
	h, err = New(context.Background(), cfg.config)
	if err != nil {
		t.Fatal(err)
	}
	if request(h, "GET", "/v1/manifest", creds.WidgetToken, "").Code != 401 {
		t.Fatal("widget session survived revocation")
	}
}
