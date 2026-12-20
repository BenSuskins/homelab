package gateway

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"golang.org/x/oauth2"
)

// The app and its widget share one rotating OIDC grant. Only hashes of
// the independently generated device tokens are persisted.
type sessionRecord struct {
	App, Widget    string
	Subject, Login string
	Groups         []string
	Token          oauth2.Token
	Checked        time.Time
}
type device struct {
	mu      sync.Mutex
	record  sessionRecord
	revoked bool
}
type sessions struct {
	mu      sync.Mutex
	devices map[string]*device
	dir     string
	seal    cipher.AEAD
}

func digest(token string) string {
	h := sha256.Sum256([]byte(token))
	return hex.EncodeToString(h[:])
}
func (s *sessions) add(record sessionRecord) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.devices == nil {
		s.devices = make(map[string]*device)
	}
	d := &device{record: record}
	s.devices[record.App] = d
	s.devices[record.Widget] = d
}
func (s *sessions) open(dir string, c Config) error {
	if dir == "" {
		return nil
	}
	s.dir = dir
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	key, err := hkdf.Key(sha256.New, []byte(c.Secret), nil, "homelab sessions v1 "+c.Issuer+" "+c.ClientID+" "+c.Origin, 32)
	if err != nil {
		return err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return err
	}
	s.seal, err = cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return err
	}
	files, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, f := range files {
		if filepath.Ext(f.Name()) != ".session" {
			continue
		}
		b, err := os.ReadFile(filepath.Join(dir, f.Name()))
		if err != nil {
			return err
		}
		if len(b) < s.seal.Overhead() {
			continue
		}
		payload, err := s.seal.Open(nil, nil, b, []byte(f.Name()))
		var r sessionRecord
		if err != nil || json.Unmarshal(payload, &r) != nil || r.App+".session" != f.Name() || r.Widget == "" || r.Subject == "" {
			continue
		}
		s.add(r)
	}
	return nil
}
func (s *sessions) persist(r sessionRecord) error {
	if s.dir == "" {
		return nil
	}
	payload, err := json.Marshal(r)
	if err != nil {
		return err
	}
	name := r.App + ".session"
	data := s.seal.Seal(nil, nil, payload, []byte(name))
	file, err := os.CreateTemp(s.dir, ".pending-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err = file.Write(data); err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(file.Name(), filepath.Join(s.dir, name))
}
func (s *sessions) start(g grant) (string, string, error) {
	app, widget := rand.Text(), rand.Text()
	r := sessionRecord{App: digest(app), Widget: digest(widget), Subject: g.subject, Login: g.login, Groups: g.groups, Token: g.token, Checked: time.Now()}
	if err := s.persist(r); err != nil {
		return "", "", err
	}
	s.add(r)
	return app, widget, nil
}
func (s *sessions) revoke(d *device) error {
	d.revoked = true
	r := d.record
	s.mu.Lock()
	delete(s.devices, r.App)
	delete(s.devices, r.Widget)
	s.mu.Unlock()
	if s.dir != "" {
		if err := os.Remove(filepath.Join(s.dir, r.App+".session")); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return nil
}

type identity struct {
	Groups []string `json:"groups"`
	Login  string   `json:"preferred_username"`
}

// Serialize refreshes for one device, including requests from its widget.
// Temporary provider failures fail closed without deleting the session.
func (s *server) session(ctx context.Context, key string, logout bool) (grant, int) {
	hash := digest(key)
	store := &s.sessions
	store.mu.Lock()
	d := store.devices[hash]
	store.mu.Unlock()
	if d == nil {
		return grant{}, 401
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.revoked {
		return grant{}, 401
	}
	r := &d.record
	if logout {
		if err := store.revoke(d); err != nil {
			return grant{}, 500
		}
		return grant{}, 204
	}
	if time.Since(r.Checked) >= time.Hour {
		ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		token, err := s.oauth.TokenSource(ctx, &oauth2.Token{RefreshToken: r.Token.RefreshToken}).Token()
		if err != nil {
			var failed *oauth2.RetrieveError
			if errors.As(err, &failed) && failed.ErrorCode == "invalid_grant" {
				_ = store.revoke(d)
				return grant{}, 401
			}
			return grant{}, 503
		}
		// Save a rotated refresh token even if UserInfo is temporarily down.
		r.Token = *token
		if store.persist(*r) != nil {
			return grant{}, 503
		}
		info, err := s.provider.UserInfo(ctx, oauth2.StaticTokenSource(token))
		var user identity
		if err != nil || info.Claims(&user) != nil {
			return grant{}, 503
		}
		if info.Subject != r.Subject {
			_ = store.revoke(d)
			return grant{}, 401
		}
		r.Groups = user.Groups
		if user.Login != "" {
			r.Login = user.Login
		}
		r.Checked = time.Now()
		if err := store.persist(*r); err != nil {
			r.Checked = time.Time{}
			return grant{}, 503
		}
	}
	role := s.config.Groups.Role(r.Groups)
	if role == access.Denied {
		_ = store.revoke(d)
		return grant{}, 401
	}
	widget := hash == r.Widget
	if widget {
		role = access.User
	}
	return grant{login: r.Login, role: role, widget: widget, subject: r.Subject}, 200
}
