// Package session manages the shared login behind an app and its read-only widget.
package session

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"sync"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
)

var (
	ErrRevoked     = errors.New("session revoked")
	ErrUnavailable = errors.New("session temporarily unavailable")
)

type Identity struct {
	Subject string   `json:"sub"`
	Login   string   `json:"preferred_username"`
	Groups  []string `json:"groups"`
}

type Credentials struct{ AccessToken, RefreshToken string }

type Provider interface {
	Refresh(context.Context, string) (Credentials, error)
	User(context.Context, string) (Identity, error)
}

type Store interface {
	Save(Record) error
	Delete(string) error
}

type Record struct {
	App, Widget    string
	Subject, Login string
	Groups         []string
	Token          struct {
		RefreshToken string `json:"refresh_token"`
	}
	Checked time.Time
}

type Principal struct {
	Login  string
	Role   access.Role
	Widget bool
}

type device struct {
	mutex   sync.Mutex
	record  Record
	revoked bool
}

type Service struct {
	mutex    sync.Mutex
	devices  map[string]*device
	store    Store
	provider Provider
	policy   access.Groups
}

func New(store Store, provider Provider, policy access.Groups, records []Record) *Service {
	service := &Service{store: store, provider: provider, policy: policy, devices: make(map[string]*device)}
	for _, record := range records {
		service.add(record)
	}
	return service
}

func digest(token string) string {
	hash := sha256.Sum256([]byte(token))
	return hex.EncodeToString(hash[:])
}

func (service *Service) add(record Record) {
	service.mutex.Lock()
	defer service.mutex.Unlock()
	shared := &device{record: record}
	service.devices[record.App] = shared
	service.devices[record.Widget] = shared
}

func (service *Service) Start(user Identity, refreshToken string) (string, string, error) {
	app, widget := rand.Text(), rand.Text()
	record := Record{
		App: digest(app), Widget: digest(widget), Subject: user.Subject, Login: user.Login,
		Groups: user.Groups, Checked: time.Now(),
	}
	record.Token.RefreshToken = refreshToken
	if err := service.store.Save(record); err != nil {
		return "", "", err
	}
	service.add(record)
	return app, widget, nil
}

func (service *Service) find(key string) *device {
	service.mutex.Lock()
	defer service.mutex.Unlock()
	return service.devices[key]
}

func (service *Service) Logout(token string) error {
	key := digest(token)
	shared := service.find(key)
	if shared == nil {
		return ErrRevoked
	}
	shared.mutex.Lock()
	defer shared.mutex.Unlock()
	if key != shared.record.App {
		return ErrRevoked
	}
	return service.revoke(shared)
}

func (service *Service) revoke(shared *device) error {
	shared.revoked = true
	record := shared.record
	if err := service.store.Delete(record.App); err != nil {
		return ErrUnavailable
	}
	service.mutex.Lock()
	defer service.mutex.Unlock()
	delete(service.devices, record.App)
	delete(service.devices, record.Widget)
	return nil
}

// Serialize refreshes per device so simultaneous widget requests cannot reuse a rotated token.
func (service *Service) Authenticate(ctx context.Context, token string) (Principal, error) {
	key := digest(token)
	shared := service.find(key)
	if shared == nil {
		return Principal{}, ErrRevoked
	}
	shared.mutex.Lock()
	defer shared.mutex.Unlock()
	if shared.revoked {
		return Principal{}, ErrRevoked
	}
	record := &shared.record
	if time.Since(record.Checked) >= time.Hour {
		if err := service.revalidateSession(ctx, shared); err != nil {
			return Principal{}, err
		}
	}
	role := service.policy.Role(record.Groups)
	if role == access.Denied {
		if err := service.revoke(shared); err != nil {
			return Principal{}, err
		}
		return Principal{}, ErrRevoked
	}
	widget := key == record.Widget
	if widget {
		role = access.User
	}
	return Principal{Login: record.Login, Role: role, Widget: widget}, nil
}

func (service *Service) revalidateSession(ctx context.Context, shared *device) error {
	err := service.revalidate(ctx, &shared.record)
	if errors.Is(err, ErrRevoked) {
		if failure := service.revoke(shared); failure != nil {
			return failure
		}
	}
	return err
}

func (service *Service) revalidate(ctx context.Context, record *Record) error {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	tokens, err := service.provider.Refresh(ctx, record.Token.RefreshToken)
	if err != nil {
		return err
	}
	// Save rotation before calling UserInfo, which can fail independently.
	record.Token.RefreshToken = tokens.RefreshToken
	if err := service.store.Save(*record); err != nil {
		return ErrUnavailable
	}
	user, err := service.provider.User(ctx, tokens.AccessToken)
	if err != nil {
		return ErrUnavailable
	}
	if user.Subject != record.Subject {
		return ErrRevoked
	}
	record.Groups = user.Groups
	if user.Login != "" {
		record.Login = user.Login
	}
	record.Checked = time.Now()
	if err := service.store.Save(*record); err != nil {
		record.Checked = time.Time{}
		return ErrUnavailable
	}
	return nil
}
