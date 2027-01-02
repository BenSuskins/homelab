package authelia

import (
	"context"
	"errors"
	"fmt"
	"net/http"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/telemetry"
	"github.com/coreos/go-oidc/v3/oidc"
	"golang.org/x/oauth2"
)

type Client struct {
	client   *http.Client
	provider *oidc.Provider
	oauth    oauth2.Config
}

func Discover(ctx context.Context, issuer, clientID, secret, origin string) (*Client, error) {
	client := telemetry.Client("sign_in", http.DefaultClient)
	provider, err := oidc.NewProvider(oidc.ClientContext(ctx, client), issuer)
	if err != nil {
		return nil, fmt.Errorf("OIDC discovery: %w", err)
	}
	return &Client{client: client, provider: provider, oauth: oauth2.Config{
		ClientID: clientID, ClientSecret: secret, Endpoint: provider.Endpoint(), RedirectURL: origin + "/v1/callback",
		Scopes: []string{oidc.ScopeOpenID, "groups", "profile", "offline_access"},
	}}, nil
}

func (client *Client) LoginURL(state, verifier string) string {
	return client.oauth.AuthCodeURL(
		state,
		oauth2.S256ChallengeOption(verifier),
		oidc.Nonce(state),
		oauth2.SetAuthURLParam("prompt", "consent"),
	)
}

func (client *Client) Exchange(
	ctx context.Context,
	code, verifier, state string,
) (session.Identity, string, error) {
	token, err := client.oauth.Exchange(oidc.ClientContext(ctx, client.client), code, oauth2.VerifierOption(verifier))
	if err != nil {
		return session.Identity{}, "", err
	}
	raw, _ := token.Extra("id_token").(string)
	validator := client.provider.Verifier(&oidc.Config{ClientID: client.oauth.ClientID})
	identity, err := validator.Verify(ctx, raw)
	if err != nil || identity.Nonce != state || identity.Subject == "" {
		return session.Identity{}, "", errors.New("invalid ID token")
	}
	user, err := client.User(ctx, token.AccessToken)
	if err != nil || user.Subject != identity.Subject {
		return session.Identity{}, "", errors.New("unverified subject")
	}
	return user, token.RefreshToken, nil
}

func (client *Client) User(ctx context.Context, accessToken string) (session.Identity, error) {
	token := oauth2.StaticTokenSource(&oauth2.Token{AccessToken: accessToken})
	info, err := client.provider.UserInfo(oidc.ClientContext(ctx, client.client), token)
	if err != nil {
		return session.Identity{}, err
	}
	var user session.Identity
	if err := info.Claims(&user); err != nil {
		return session.Identity{}, err
	}
	return user, nil
}

func (client *Client) Refresh(ctx context.Context, refreshToken string) (session.Credentials, error) {
	token, err := client.oauth.TokenSource(oidc.ClientContext(ctx, client.client), &oauth2.Token{RefreshToken: refreshToken}).Token()
	if err != nil {
		var failed *oauth2.RetrieveError
		if errors.As(err, &failed) && failed.ErrorCode == "invalid_grant" {
			return session.Credentials{}, session.ErrRevoked
		}
		return session.Credentials{}, session.ErrUnavailable
	}
	return session.Credentials{AccessToken: token.AccessToken, RefreshToken: token.RefreshToken}, nil
}
