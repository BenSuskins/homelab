package gateway

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"sync"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/authelia"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/eventstore"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/sessionfile"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/telemetry"
	"github.com/go-chi/chi/v5"
	chimiddleware "github.com/go-chi/chi/v5/middleware"
	"golang.org/x/oauth2"
)

type grant struct {
	user                session.Identity
	refreshToken        string
	challenge, verifier string
	expires             time.Time
}

type tickets struct {
	mu    sync.Mutex
	items map[[32]byte]grant
}

func (pool *tickets) issue(ticket grant) string {
	pool.mu.Lock()
	defer pool.mu.Unlock()
	if pool.items == nil {
		pool.items = make(map[[32]byte]grant)
	}
	for key, value := range pool.items {
		if time.Now().After(value.expires) {
			delete(pool.items, key)
		}
	}
	key := rand.Text()
	pool.items[sha256.Sum256([]byte(key))] = ticket
	return key
}

func (pool *tickets) consume(key string) (grant, bool) {
	pool.mu.Lock()
	defer pool.mu.Unlock()
	hash := sha256.Sum256([]byte(key))
	ticket, ok := pool.items[hash]
	delete(pool.items, hash)
	return ticket, ok && time.Now().Before(ticket.expires)
}

type loginProvider interface {
	LoginURL(state, verifier string) string
	Exchange(ctx context.Context, code, verifier, state string) (session.Identity, string, error)
}

type server struct {
	config         Config
	pending, codes tickets
	sessions       *session.Service
	events         *eventstore.Store
	provider       loginProvider
}

func New(ctx context.Context, config Config) (http.Handler, error) {
	provider, err := authelia.Discover(ctx, config.Issuer, config.ClientID, config.Secret, config.Origin)
	if err != nil {
		return nil, err
	}
	store := new(sessionfile.Store)
	err = store.Open(
		os.Getenv("HOMELAB_STATE_DIR"),
		config.Secret,
		config.Issuer,
		config.ClientID,
		config.Origin,
	)
	if err != nil {
		return nil, err
	}
	service := session.New(store, provider, config.Groups, store.Records)
	gateway := server{config: config, provider: provider, sessions: service}
	if config.DataDir != "" {
		gateway.events, err = eventstore.Open(ctx, config.DataDir)
		if err != nil {
			return nil, err
		}
		if config.EventsToken == "" {
			slog.WarnContext(ctx, "no events will be accepted", "missing", "HOMELAB_EVENTS_TOKEN")
		}
	}
	return gateway.routes(), nil
}

func respond(response http.ResponseWriter, value any) {
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Error("response encoding failed")
	}
}

func (gateway *server) routes() http.Handler {
	router := chi.NewRouter()
	// Gatus calls the bootstrap route to check that the server is up.
	router.Use(telemetry.Middleware("/v1/bootstrap"), guard, chimiddleware.GetHead)
	router.Group(func(router chi.Router) {
		router.Use(decodePathValues)
		router.HandleFunc("GET /v1/bootstrap", func(response http.ResponseWriter, request *http.Request) {
			respond(response, map[string]any{"version": 1, "issuer": gateway.config.Issuer})
		})
		router.HandleFunc("GET /v1/login", gateway.login)
		router.HandleFunc("GET /v1/callback", gateway.callback)
		router.HandleFunc("POST /v1/session", gateway.exchange)
		if gateway.events != nil {
			router.HandleFunc("POST /v1/events/{addon}", gateway.receive)
		}
		gateway.protectedRoutes(router)
	})
	return router
}

func guard(next http.Handler) http.Handler {
	return http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		response.Header().Set("Cache-Control", "no-store")
		response.Header().Set("X-Content-Type-Options", "nosniff")
		response.Header().Set("Referrer-Policy", "no-referrer")
		request.Body = http.MaxBytesReader(response, request.Body, 1<<20)
		next.ServeHTTP(response, request)
	})
}

// decodePathValues undoes percent-encoding, which chi leaves in place. It must run after routing.
func decodePathValues(next http.Handler) http.Handler {
	return http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.URL.RawPath != "" {
			for _, name := range chi.RouteContext(request.Context()).URLParams.Keys {
				value, err := url.PathUnescape(request.PathValue(name))
				if err != nil {
					response.WriteHeader(http.StatusBadRequest)
					return
				}
				request.SetPathValue(name, value)
			}
		}
		next.ServeHTTP(response, request)
	})
}

func (gateway *server) login(response http.ResponseWriter, request *http.Request) {
	challenge := request.URL.Query().Get("challenge")
	decoded, err := base64.RawURLEncoding.Strict().DecodeString(challenge)
	if err != nil || len(decoded) != sha256.Size || len(challenge) != 43 {
		response.WriteHeader(400)
		return
	}
	verifier := oauth2.GenerateVerifier()
	state := gateway.pending.issue(
		grant{challenge: challenge, verifier: verifier, expires: time.Now().Add(5 * time.Minute)},
	)
	http.SetCookie(
		response,
		&http.Cookie{
			Name:     "__Host-login",
			Path:     "/",
			Value:    state,
			Secure:   true,
			HttpOnly: true,
			SameSite: http.SameSiteLaxMode,
			MaxAge:   300,
		},
	)
	http.Redirect(response, request, gateway.provider.LoginURL(state, verifier), http.StatusFound)
}

func (server *server) callback(response http.ResponseWriter, request *http.Request) {
	state := request.URL.Query().Get("state")
	cookie, err := request.Cookie("__Host-login")
	if err != nil || cookie.Value != state {
		refuse(response, request, http.StatusForbidden, "sign-in cookie does not match")
		return
	}
	pending, ok := server.pending.consume(state)
	if !ok {
		refuse(response, request, http.StatusForbidden, "sign-in has expired")
		return
	}

	ctx, cancel := context.WithTimeout(request.Context(), 12*time.Second)
	defer cancel()
	code := request.URL.Query().Get("code")
	user, refreshToken, err := server.provider.Exchange(ctx, code, pending.verifier, state)
	if err != nil {
		slog.WarnContext(ctx, "sign-in exchange failed", "error", err)
		refuse(response, request, http.StatusUnauthorized, "sign-in provider rejected the code")
		return
	}
	if server.config.Groups.Role(user.Groups) == access.Denied {
		telemetry.Refused(ctx, "no group assigned")
		http.Error(response, "No Homelab group assigned", http.StatusForbidden)
		return
	}
	if refreshToken == "" {
		telemetry.Refused(ctx, "offline access was not granted")
		http.Error(response, "Authelia must grant offline_access", http.StatusForbidden)
		return
	}
	if user.Login == "" {
		user.Login = "Authelia"
	}
	handoff := server.codes.issue(grant{
		user: user, refreshToken: refreshToken, challenge: pending.challenge,
		expires: time.Now().Add(time.Minute),
	})
	http.Redirect(response, request, "homelab://login?code="+handoff, http.StatusFound)
}

func (gateway *server) exchange(response http.ResponseWriter, request *http.Request) {
	var input struct{ Code, Verifier string }
	if json.NewDecoder(request.Body).Decode(&input) != nil {
		response.WriteHeader(400)
		return
	}
	ticket, ok := gateway.codes.consume(input.Code)
	hash := sha256.Sum256([]byte(input.Verifier))
	if !ok || ticket.challenge != base64.RawURLEncoding.EncodeToString(hash[:]) {
		refuse(response, request, http.StatusUnauthorized, "sign-in code is not valid")
		return
	}
	app, widget, err := gateway.sessions.Start(ticket.user, ticket.refreshToken)
	if err != nil {
		response.WriteHeader(500)
		return
	}
	respond(response, map[string]string{"token": app, "widgetToken": widget})
}
