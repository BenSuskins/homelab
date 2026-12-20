package gateway

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"regexp"
	"sync"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"github.com/coreos/go-oidc/v3/oidc"
	"golang.org/x/oauth2"
)

type grant struct {
	login                        string
	widget                       bool
	groups                       []string
	token                        oauth2.Token
	challenge, verifier, subject string
	role                         access.Role
	expires                      time.Time
}
type tickets struct {
	mu    sync.Mutex
	items map[[32]byte]grant
}

func (t *tickets) issue(g grant) string {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.items == nil {
		t.items = make(map[[32]byte]grant)
	}
	for key, v := range t.items {
		if time.Now().After(v.expires) {
			delete(t.items, key)
		}
	}
	key := rand.Text()
	t.items[sha256.Sum256([]byte(key))] = g
	return key
}
func (t *tickets) lookup(key string, consume bool) (grant, bool) {
	t.mu.Lock()
	defer t.mu.Unlock()
	hash := sha256.Sum256([]byte(key))
	g, ok := t.items[hash]
	if consume {
		delete(t.items, hash)
	}
	return g, ok && time.Now().Before(g.expires)
}

type server struct {
	config         Config
	pending, codes tickets
	sessions       sessions
	provider       *oidc.Provider
	oauth          oauth2.Config
}

func New(ctx context.Context, c Config) (http.Handler, error) {
	p, err := oidc.NewProvider(ctx, c.Issuer)
	if err != nil {
		return nil, fmt.Errorf("OIDC discovery: %w", err)
	}
	s := &server{config: c, provider: p, oauth: oauth2.Config{
		ClientID: c.ClientID, ClientSecret: c.Secret, Endpoint: p.Endpoint(), RedirectURL: c.Origin + "/v1/callback",
		Scopes: []string{oidc.ScopeOpenID, "groups", "profile", "offline_access"},
	}}
	if err := s.sessions.open(os.Getenv("HOMELAB_STATE_DIR"), c); err != nil {
		return nil, err
	}
	return s.routes(), nil
}
func respond(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}
func (s *server) routes() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /v1/bootstrap", func(w http.ResponseWriter, r *http.Request) {
		respond(w, map[string]any{"version": 1, "issuer": s.config.Issuer})
	})
	m.HandleFunc("GET /v1/login", s.login)
	m.HandleFunc("GET /v1/callback", s.callback)
	m.HandleFunc("POST /v1/session", s.exchange)
	m.HandleFunc("/v1/", s.authorized)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		m.ServeHTTP(w, r)
	})
}

var challengePattern = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)

func (s *server) login(w http.ResponseWriter, r *http.Request) {
	challenge := r.URL.Query().Get("challenge")
	if !challengePattern.MatchString(challenge) {
		w.WriteHeader(400)
		return
	}
	verifier := oauth2.GenerateVerifier()
	state := s.pending.issue(grant{challenge: challenge, verifier: verifier, expires: time.Now().Add(5 * time.Minute)})
	http.SetCookie(w, &http.Cookie{Name: "__Host-login", Path: "/", Value: state, Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode, MaxAge: 300})
	http.Redirect(w, r, s.oauth.AuthCodeURL(state, oauth2.S256ChallengeOption(verifier), oidc.Nonce(state), oauth2.SetAuthURLParam("prompt", "consent")), 302)
}
func (s *server) callback(w http.ResponseWriter, r *http.Request) {
	state := r.URL.Query().Get("state")
	cookie, err := r.Cookie("__Host-login")
	if err != nil || cookie.Value != state {
		w.WriteHeader(403)
		return
	}
	g, ok := s.pending.lookup(state, true)
	if !ok {
		w.WriteHeader(403)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()
	token, err := s.oauth.Exchange(ctx, r.URL.Query().Get("code"), oauth2.VerifierOption(g.verifier))
	if err != nil {
		w.WriteHeader(401)
		return
	}
	raw, _ := token.Extra("id_token").(string)
	id, err := s.provider.Verifier(&oidc.Config{ClientID: s.config.ClientID}).Verify(ctx, raw)
	if err != nil || id.Nonce != state || id.Subject == "" {
		w.WriteHeader(401)
		return
	}
	info, err := s.provider.UserInfo(ctx, oauth2.StaticTokenSource(token))
	var user identity
	if err != nil || info.Subject != id.Subject || info.Claims(&user) != nil {
		w.WriteHeader(401)
		return
	}
	g.role = s.config.Groups.Role(user.Groups)
	if g.role == access.Denied {
		http.Error(w, "No Homelab group assigned", 403)
		return
	}
	if token.RefreshToken == "" {
		http.Error(w, "Authelia must grant offline_access", 403)
		return
	}
	g.groups = user.Groups
	g.token.RefreshToken = token.RefreshToken
	g.subject = id.Subject
	g.login = user.Login
	if g.login == "" {
		g.login = "Authelia"
	}
	g.verifier = ""
	g.expires = time.Now().Add(time.Minute)
	http.Redirect(w, r, "homelab://login?code="+s.codes.issue(g), 302)
}
func (s *server) exchange(w http.ResponseWriter, r *http.Request) {
	var in struct{ Code, Verifier string }
	if json.NewDecoder(r.Body).Decode(&in) != nil {
		w.WriteHeader(400)
		return
	}
	g, ok := s.codes.lookup(in.Code, true)
	hash := sha256.Sum256([]byte(in.Verifier))
	if !ok || g.challenge != base64.RawURLEncoding.EncodeToString(hash[:]) {
		w.WriteHeader(401)
		return
	}
	app, widget, err := s.sessions.start(g)
	if err != nil {
		w.WriteHeader(500)
		return
	}
	respond(w, map[string]string{"token": app, "widgetToken": widget})
}
