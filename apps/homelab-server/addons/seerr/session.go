package seerr

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

// A session belongs to one incoming request. Seerr may rotate its cookie
// between calls, including during optional recommendation lookups.
type session struct {
	client
	token  string
	rotate func(string)
}

// visit keeps the caller's session up to date as Seerr rotates it.
func (provider client) visit(visitor *media.Session) *session {
	return &session{client: provider, token: visitor.Token, rotate: func(token string) { visitor.Token = token }}
}

type rejection struct {
	status int
	body   []byte
}

func (failure rejection) Error() string { return http.StatusText(failure.status) }

func (session *session) get(ctx context.Context, route string, target any) error {
	return session.call(ctx, http.MethodGet, route, nil, target)
}

func (session *session) call(ctx context.Context, method, route string, body, target any) error {
	var data []byte
	if body != nil {
		encoded, err := json.Marshal(body)
		if err != nil {
			return err
		}
		data = encoded
	}
	outbound, err := http.NewRequestWithContext(
		ctx,
		method,
		session.Origin+"/api/v1/"+route,
		bytes.NewReader(data),
	)
	if err != nil {
		return err
	}
	outbound.Header.Set("Cookie", mediaCookie(session.token))
	outbound.Header.Set("Accept", "application/json")
	outbound.Header.Set("Content-Type", "application/json")
	result, err := session.Transport.RoundTrip(outbound)
	if err != nil {
		return err
	}
	defer func() {
		if err := result.Body.Close(); err != nil {
			slog.WarnContext(ctx, "failed to close Seerr response")
		}
	}()
	session.acceptCookies(result)
	if result.StatusCode >= 400 {
		message, err := io.ReadAll(io.LimitReader(result.Body, 1<<16))
		if err != nil {
			return err
		}
		return rejection{result.StatusCode, message}
	}
	if result.StatusCode < 200 || result.StatusCode >= 300 {
		return errors.New("unexpected Seerr response")
	}
	if target == nil {
		return nil
	}
	return json.NewDecoder(io.LimitReader(result.Body, 16<<20)).Decode(target)
}

func (session *session) acceptCookies(response *http.Response) {
	for _, cookie := range response.Cookies() {
		if cookie.Name == "connect.sid" {
			session.token = cookie.Value
			session.rotate(cookie.Value)
		}
	}
}
