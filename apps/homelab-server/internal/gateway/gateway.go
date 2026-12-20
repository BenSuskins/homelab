package gateway

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httputil"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"
)

var avatar = regexp.MustCompile(`^/u/[0-9]+$`)
var poster = regexp.MustCompile(`^/t/p/(w[0-9]+|original)/[a-zA-Z0-9_-]+\.(jpg|png|webp)$`)

func (s *server) authorized(w http.ResponseWriter, r *http.Request) {
	key, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	logout := r.Method == "DELETE" && r.URL.Path == "/v1/session"
	g, valid := s.sessions.lookup(key, logout)
	if !ok || !valid {
		w.WriteHeader(401)
		return
	}
	if logout {
		if g.child != "" {
			s.sessions.lookup(g.child, true)
		}
		w.WriteHeader(204)
		return
	}
	if r.URL.Path == "/v1/manifest" && r.Method == "GET" {
		respond(w, map[string]any{"addons": s.config.Addons, "login": g.login, "isAdmin": g.role.Allows(true), "layout": s.config.Layout, "name": s.config.Name})
		return
	}
	if id, ok := strings.CutPrefix(r.URL.Path, "/v1/views/"); ok && r.Method == "GET" && !g.widget {
		for _, a := range s.config.Addons {
			for _, v := range a.definition.Views {
				if v.List == nil || id != a.ID+"."+v.Name {
					continue
				}
				for _, placement := range s.config.Layout.Tabs[v.Tab] {
					if placement.View != id {
						continue
					}
					rows, err := v.List(r.Context(), a.URL, a.Token)
					if err != nil {
						w.WriteHeader(502)
						return
					}
					if limit, ok := placement.Options["limit"].(int); ok && len(rows) > limit {
						rows = rows[:limit]
					}
					if rows == nil {
						respond(w, []any{})
						return
					}
					respond(w, rows)
					return
				}
			}
		}
		w.WriteHeader(404)
		return
	}
	if path, ok := strings.CutPrefix(r.URL.Path, "/v1/images"); ok && !g.widget && r.Method == "GET" {
		dest := &url.URL{Scheme: "https", Path: path}
		switch {
		case avatar.MatchString(path):
			dest.Host = "avatars.githubusercontent.com"
		case poster.MatchString(path):
			dest.Host = "image.tmdb.org"
		default:
			w.WriteHeader(404)
			return
		}
		forward(w, r, dest, make(http.Header), "images")
		return
	}
	route, ok := strings.CutPrefix(r.URL.Path, "/v1/addons/")
	id, path, found := strings.Cut(route, "/")
	if !ok || !found || r.URL.RawPath != "" {
		w.WriteHeader(404)
		return
	}
	for _, a := range s.config.Addons {
		if a.ID != id {
			continue
		}
		path = "/" + path
		if id == "github" {
			path = strings.TrimPrefix(path, "/repos/"+a.Repository)
		}
		write, allowed := a.definition.Operation(r.Method, path)
		if !allowed || (g.widget && (write || (id != "github" && id != "prometheus"))) || !g.role.Allows(write && id == "github") {
			w.WriteHeader(403)
			return
		}
		dest, err := url.Parse(a.URL)
		if err != nil {
			w.WriteHeader(500)
			return
		}
		dest.Path = path
		dest.RawQuery = r.URL.Query().Encode()
		header := make(http.Header)
		header.Set("Accept", "application/json")
		if a.Token != "" {
			header.Set("Authorization", "Bearer "+a.Token)
		}
		switch id {
		case "github":
			if !a.github(r, dest) {
				w.WriteHeader(400)
				return
			}
			header.Set("Content-Type", "application/json")
		case "qbittorrent":
			header.Del("Authorization")
			header.Set("X-API-Key", a.Token)
			header.Set("Origin", a.URL)
			header.Set("Content-Type", "application/x-www-form-urlencoded")
		case "seerr":
			header.Set("Content-Type", "application/json")
			header.Set("Cookie", r.Header.Get("X-Homelab-Seerr"))
		case "plex":
			if strings.HasPrefix(path, "/api/v2/pins") {
				dest.Host = "plex.tv"
				dest.Scheme = "https"
			}
			if path == "/api/v2/resources" {
				dest.Host = "clients.plex.tv"
				dest.Scheme = "https"
			}
			for k, vs := range r.Header {
				if strings.HasPrefix(strings.ToLower(k), "x-plex-") {
					header[k] = vs
				}
			}
		}
		forward(w, r, dest, header, id)
		return
	}
	w.WriteHeader(404)
}

const pulls = `query($owner:String!,$name:String!){repository(owner:$owner,name:$name){pullRequests(states:OPEN, first:50, orderBy:{field:CREATED_AT,direction:DESC}){nodes{number title author{login} isDraft mergeable createdAt url}}}}`

func (a Instance) github(r *http.Request, dest *url.URL) bool {
	path := dest.Path
	if path == "/graphql" {
		owner, name, _ := strings.Cut(a.Repository, "/")
		replaceBody(r, map[string]any{"query": pulls, "variables": map[string]string{"owner": owner, "name": name}})
		dest.RawQuery = ""
		return true
	}
	dest.Path = "/repos/" + a.Repository + path
	if rest, ok := strings.CutPrefix(path, "/actions/workflows/"); ok {
		name, _, _ := strings.Cut(rest, "/")
		if !slices.Contains(a.Workflows, name) {
			return false
		}
	}
	if r.Method == "GET" {
		return true
	}
	dest.RawQuery = ""
	switch {
	case strings.HasSuffix(path, "/dispatches"):
		var in struct {
			Ref    string            `json:"ref"`
			Inputs map[string]string `json:"inputs,omitempty"`
		}
		if json.NewDecoder(r.Body).Decode(&in) != nil || in.Ref != a.Branch {
			return false
		}
		replaceBody(r, in)
	case strings.HasSuffix(path, "/merge"):
		replaceBody(r, map[string]string{"merge_method": "squash"})
	default:
		replaceBody(r, struct{}{})
	}
	return true
}
func replaceBody(r *http.Request, v any) {
	b, _ := json.Marshal(v)
	r.Body = io.NopCloser(bytes.NewReader(b))
	r.ContentLength = int64(len(b))
	r.TransferEncoding = nil
}

var transport = &http.Transport{ResponseHeaderTimeout: 15 * time.Second, IdleConnTimeout: 60 * time.Second}

func forward(w http.ResponseWriter, r *http.Request, dest *url.URL, headers http.Header, id string) {
	ws := id == "loki" && dest.Path == "/loki/api/v1/tail"
	if ws {
		for _, key := range []string{"Upgrade", "Connection", "Sec-Websocket-Key", "Sec-Websocket-Version"} {
			headers[key] = r.Header.Values(key)
		}
	}
	proxy := httputil.ReverseProxy{
		Transport: transport,
		Rewrite: func(p *httputil.ProxyRequest) {
			p.Out.URL = dest
			p.Out.Host = dest.Host
			p.Out.Header = headers
			p.Out.Trailer = nil
		},
		ModifyResponse: func(res *http.Response) error {
			if ws && res.StatusCode == 101 {
				return nil
			}
			clean := make(http.Header)
			clean.Set("Content-Type", res.Header.Get("Content-Type"))
			if id == "seerr" {
				for _, c := range res.Cookies() {
					if c.Name == "connect.sid" {
						clean.Set("X-Homelab-Seerr", c.String())
					}
				}
			}
			res.Header = clean
			res.Trailer = nil
			if res.StatusCode >= 300 && res.StatusCode < 400 {
				res.StatusCode = 502
			}
			if res.StatusCode == 401 && id == "github" {
				// Upstream credentials are independent of the app session and outage recovery.
				res.StatusCode = 403
			}
			return nil
		},
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) { w.WriteHeader(502) },
	}
	proxy.ServeHTTP(w, r)
}
