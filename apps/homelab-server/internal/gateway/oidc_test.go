package gateway

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/sessionfile"
	"github.com/go-jose/go-jose/v4"
	"golang.org/x/oauth2"
)

func TestBrowserLogin(test *testing.T) {
	cfg, _ := fixture(test)
	dir := test.TempDir()
	test.Setenv("HOMELAB_STATE_DIR", dir)
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		test.Fatal(err)
	}
	signer, err := jose.NewSigner(jose.SigningKey{Algorithm: jose.RS256, Key: key}, nil)
	if err != nil {
		test.Fatal(err)
	}
	var issuer string
	var auth url.Values
	mux := http.NewServeMux()
	mux.HandleFunc(
		"/.well-known/openid-configuration",
		func(response http.ResponseWriter, incoming *http.Request) {
			respond(
				response,
				map[string]string{
					"issuer":                 issuer,
					"authorization_endpoint": issuer + "/authorize",
					"token_endpoint":         issuer + "/token",
					"jwks_uri":               issuer + "/keys",
					"userinfo_endpoint":      issuer + "/userinfo",
				},
			)
		},
	)
	mux.HandleFunc("/keys", func(response http.ResponseWriter, incoming *http.Request) {
		respond(
			response,
			jose.JSONWebKeySet{Keys: []jose.JSONWebKey{{Key: &key.PublicKey, Use: "sig", Algorithm: "RS256"}}},
		)
	})
	mux.HandleFunc("/token", browserTokenHandler(test, cfg.config.ClientID, &issuer, &auth, signer))
	mux.HandleFunc("/userinfo", browserUserinfoHandler())
	provider := httptest.NewServer(mux)
	defer provider.Close()
	issuer = provider.URL
	cfg.config.Issuer = issuer
	handler, err := New(context.Background(), cfg.config)
	if err != nil {
		test.Fatal(err)
	}
	creds := startBrowserSession(test, handler, cfg.config.Origin, &auth)
	handler, err = New(context.Background(), cfg.config)
	if err != nil {
		test.Fatal(err)
	}
	if !strings.Contains(
		request(handler, "GET", "/v1/manifest", creds.Token, "").Body.String(),
		`"isAdmin":true`,
	) {
		test.Fatal("missing admin role")
	}
	if request(handler, "GET", "/v1/manifest", creds.WidgetToken, "").Code != 200 {
		test.Fatal("widget unavailable")
	}
	checkBrowserRefresh(test, cfg.config, dir, handler, creds)
}

func browserTokenHandler(test *testing.T, clientID string, issuer *string, auth *url.Values, signer jose.Signer) http.HandlerFunc {
	return func(response http.ResponseWriter, incoming *http.Request) {
		if incoming.FormValue("grant_type") == "refresh_token" {
			if incoming.FormValue("refresh_token") != "rotating" {
				response.Header().Set("Content-Type", "application/json")
				response.WriteHeader(400)
				respond(response, map[string]string{"error": "invalid_grant"})
				return
			}
			respond(
				response,
				map[string]string{
					"access_token":  "refreshed",
					"refresh_token": "rotated",
					"token_type":    "Bearer",
				},
			)
			return
		}
		if incoming.FormValue("code") != "demo" ||
			oauth2.S256ChallengeFromVerifier(
				incoming.FormValue("code_verifier"),
			) != auth.Get(
				"code_challenge",
			) {
			response.WriteHeader(400)
			return
		}
		claims, err := json.Marshal(
			map[string]any{
				"iss":   *issuer,
				"aud":   clientID,
				"sub":   "test-person",
				"nonce": auth.Get("nonce"),
				"exp":   time.Now().Add(time.Minute).Unix(),
			},
		)
		if err != nil {
			test.Error(err)
			return
		}
		token, err := signer.Sign(claims)
		if err != nil {
			test.Error(err)
			return
		}
		serialized, err := token.CompactSerialize()
		if err != nil {
			test.Error(err)
			return
		}
		respond(
			response,
			map[string]string{
				"id_token":      serialized,
				"token_type":    "Bearer",
				"access_token":  "for-userinfo",
				"refresh_token": "rotating",
			},
		)
	}
}

func browserUserinfoHandler() http.HandlerFunc {
	return func(response http.ResponseWriter, incoming *http.Request) {
		if incoming.Header.Get("Authorization") == "Bearer refreshed" {
			respond(response, map[string]any{"sub": "test-person", "groups": []string{"household"}})
			return
		}
		if incoming.Header.Get("Authorization") != "Bearer for-userinfo" {
			response.WriteHeader(401)
			return
		}
		respond(response, map[string]any{"sub": "test-person", "groups": []string{"operators"}})
	}
}

type browserCredentials struct{ Token, WidgetToken string }

func checkBrowserRefresh(test *testing.T, config Config, dir string, handler http.Handler, creds browserCredentials) {
	var err error
	// Force periodic revalidation and simulate a group change.
	expire := func(expected string) {
		var store sessionfile.Store
		if err := store.Open(dir, config.Secret, config.Issuer, config.ClientID, config.Origin); err != nil {
			test.Fatal(err)
		}
		record := store.Records[0]
		if record.Token.RefreshToken != expected {
			test.Fatal("unexpected refresh credential")
		}
		record.Checked = time.Now().Add(-2 * time.Hour)
		if err := store.Save(record); err != nil {
			test.Fatal(err)
		}
		handler, err = New(context.Background(), config)
		if err != nil {
			test.Fatal(err)
		}
	}
	expire("rotating")
	if request(handler, "GET", "/v1/manifest", creds.WidgetToken, "").Code != 200 {
		test.Fatal("widget failed to refresh")
	}
	if !strings.Contains(
		request(handler, "GET", "/v1/manifest", creds.Token, "").Body.String(),
		`"isAdmin":false`,
	) {
		test.Fatal("admin access survived group change")
	}
	expire("rotated")
	if request(handler, "GET", "/v1/manifest", creds.Token, "").Code != 401 {
		test.Fatal("invalid grant survived")
	}
	handler, err = New(context.Background(), config)
	if err != nil {
		test.Fatal(err)
	}
	if request(handler, "GET", "/v1/manifest", creds.WidgetToken, "").Code != 401 {
		test.Fatal("widget session survived revocation")
	}
}

func startBrowserSession(test *testing.T, handler http.Handler, origin string, auth *url.Values) browserCredentials {
	test.Helper()
	verifier := oauth2.GenerateVerifier()
	start := request(handler, "GET", "/v1/login?challenge="+oauth2.S256ChallengeFromVerifier(verifier), "", "")
	login, err := start.Result().Location()
	if err != nil {
		test.Fatal(err)
	}
	*auth = login.Query()
	if auth.Get("nonce") == "" || auth.Get("code_challenge_method") != "S256" ||
		auth.Get("redirect_uri") != origin+"/v1/callback" {
		test.Fatal("bad login parameters")
	}
	callback := "/v1/callback?code=demo&state=" + auth.Get("state")
	if request(handler, "GET", callback, "", "").Code != 403 {
		test.Fatal("accepted callback without browser cookie")
	}
	incoming := httptest.NewRequest("GET", callback, nil)
	incoming.AddCookie(start.Result().Cookies()[0])
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, incoming)
	dest, err := response.Result().Location()
	if err != nil || dest.Scheme != "homelab" || dest.Host != "login" {
		test.Fatal("callback failed", response.Code)
	}
	exchange := request(
		handler,
		"POST",
		"/v1/session",
		"",
		`{"code":"`+dest.Query().Get("code")+`","verifier":"`+verifier+`"}`,
	)
	var creds browserCredentials
	if json.Unmarshal(exchange.Body.Bytes(), &creds) != nil || creds.Token == creds.WidgetToken {
		test.Fatal("invalid credentials")
	}
	return creds
}
