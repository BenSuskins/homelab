package gateway

import (
	"fmt"
	"io"
	"net/url"
	"os"
	"regexp"
	"slices"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"go.yaml.in/yaml/v3"
)

type Config struct {
	Name, Origin, Issuer, ClientID, Secret string
	Groups                                 access.Groups
	Addons                                 []Instance
	Layout                                 Layout
}
type fileConfig struct {
	Version int
	Server  struct{ Name, URL string }
	Auth    struct {
		Issuer   string
		ClientID string `yaml:"client_id"`
		Groups   access.Groups
	}
	Addons map[string]Instance
	Layout struct {
		Tabs    map[string][]Placement
		Widgets []Placement
	}
}
type Instance struct {
	ID         string   `json:"id" yaml:"-"`
	Enabled    bool     `json:"-"`
	URL        string   `json:"-" yaml:"url"`
	Token      string   `json:"-" yaml:"-"`
	Repository string   `json:"repository,omitempty" yaml:"repository"`
	Branch     string   `json:"branch,omitempty" yaml:"branch"`
	Workflows  []string `json:"workflows,omitempty" yaml:"workflows"`
	definition addon.Definition
}

func definitions() addon.Registry {
	var reg addon.Registry
	secrets := map[string]string{"github": "GITHUB_TOKEN", "qbittorrent": "QBITTORRENT_API_KEY"}
	views := map[string][]addon.View{
		"github":      {{Name: "activity", Tab: "home", Options: "limit show_duration"}, {Name: "workflows", Tab: "deployments", Options: "limit"}, {Name: "run_history", Tab: "deployments", Options: "limit"}, {Name: "status", Widget: true}, {Name: "pull_requests", Tab: "deployments", Widget: true, Options: "limit"}},
		"prometheus":  {{Name: "summary", Tab: "home", Options: "refresh_interval"}, {Name: "services", Tab: "health"}, {Name: "hosts", Tab: "health", Options: "limit"}, {Name: "health", Widget: true}},
		"loki":        {{Name: "logs", Tab: "health"}},
		"seerr":       {{Name: "my_requests", Tab: "home", Options: "limit hide_when_empty"}, {Name: "discovery", Tab: "media", Options: "limit"}, {Name: "requests", Tab: "media"}},
		"plex":        {{Name: "recently_added", Tab: "media", Options: "limit"}},
		"qbittorrent": {{Name: "downloads", Tab: "media"}},
	}
	register := func(id, read, write string) {
		d := addon.Definition{ID: id, Views: views[id], SecretEnv: secrets[id], Read: regexp.MustCompile("^(" + read + ")$")}
		if write != "" {
			d.Write = regexp.MustCompile("^(" + write + ")$")
		}
		if err := reg.Register(d); err != nil {
			panic(err)
		}
	}
	register("github", `GET /(actions/workflows|actions/workflows/[\w.-]+/runs|pulls/\d+)|POST /graphql`, `POST /actions/(workflows/[\w.-]+/dispatches|runs/\d+/cancel)|PUT /pulls/\d+/merge`)
	register("prometheus", `GET /api/v1/query(_range)?`, "")
	register("loki", `GET /loki/api/v1/(query_range|label/\w+/values|tail)`, "")
	register("seerr", `GET /api/v1/(auth/me|search|discover/(trending|genreslider/(movie|tv)|(tv|movies)(/upcoming|/genre/\d+)?)|(movie|tv)/\d+(/recommendations|/season/\d+)?|request(/\d+)?|service/(sonarr|radarr)(/\d+)?)|POST /api/v1/auth/(plex|logout)`, `POST /api/v1/request|(PUT|DELETE) /api/v1/request/\d+|DELETE /api/v1/media/\d+(/file)?`)
	register("plex", `POST /api/v2/pins|GET /(api/v2/(pins/\d+|resources)|library/(sections(/\d+/all)?|metadata/\d+(/thumb/\d+)?))`, "")
	register("qbittorrent", `GET /api/v2/(app/version|torrents/info|transfer/(speedLimitsMode|downloadLimit|uploadLimit))`, `POST /api/v2/(torrents/(pause|resume|start|stop|recheck|reannounce|delete)|transfer/(setSpeedLimitsMode|setDownloadLimit|setUploadLimit))`)
	return reg
}
func validOrigin(raw string, local bool) bool {
	u, e := url.Parse(raw)
	return e == nil && u.Hostname() != "" && u.User == nil && u.Path == "" && u.RawQuery == "" && u.Fragment == "" && !u.ForceQuery && (u.Scheme == "https" || local && u.Scheme == "http")
}
func Load(data []byte) (Config, error) {
	var f fileConfig
	var c Config
	decoder := yaml.NewDecoder(strings.NewReader(string(data)))
	decoder.KnownFields(true)
	if decoder.Decode(&f) != nil || decoder.Decode(new(any)) != io.EOF || f.Version != 1 {
		return c, fmt.Errorf("expected a single version 1 config.yml with known keys")
	}
	c.Name = f.Server.Name
	c.Origin = f.Server.URL
	c.ClientID = f.Auth.ClientID
	c.Issuer = f.Auth.Issuer
	c.Groups = f.Auth.Groups
	c.Secret = strings.TrimSpace(os.Getenv("AUTHELIA_CLIENT_SECRET"))
	if c.Secret == "" {
		return c, fmt.Errorf("missing AUTHELIA_CLIENT_SECRET")
	}
	if !validOrigin(c.Origin, false) || !validOrigin(c.Issuer, false) || c.ClientID == "" || c.Groups.User == "" || c.Groups.Admin == "" || c.Groups.User == c.Groups.Admin {
		return c, fmt.Errorf("configure HTTPS server.url and auth.issuer, client_id and distinct user/admin groups")
	}
	reg := definitions()
	for id, instance := range f.Addons {
		d, ok := reg.Lookup(id)
		if !ok {
			return c, fmt.Errorf("unknown addon %q", id)
		}
		if instance.Enabled {
			instance.ID = id
			instance.definition = d
			c.Addons = append(c.Addons, instance)
		}
	}
	slices.SortFunc(c.Addons, func(a, b Instance) int { return strings.Compare(a.ID, b.ID) })
	if len(c.Addons) == 0 {
		return c, fmt.Errorf("enable at least one addon")
	}
	for i := range c.Addons {
		a := &c.Addons[i]
		if a.ID == "github" {
			a.URL = "https://api.github.com"
			if a.Branch == "" {
				a.Branch = "main"
			}
			if !regexp.MustCompile(`^[\w-]+/[\w.-]+$`).MatchString(a.Repository) || !regexp.MustCompile(`^[\w./-]+$`).MatchString(a.Branch) || len(a.Workflows) == 0 {
				return c, fmt.Errorf("invalid GitHub repository, branch or workflows")
			}
			seen := map[string]bool{}
			for _, name := range a.Workflows {
				if seen[name] {
					return c, fmt.Errorf("duplicate workflow")
				}
				seen[name] = true
				if !regexp.MustCompile(`^[\w.-]+\.ya?ml$`).MatchString(name) {
					return c, fmt.Errorf("invalid workflow")
				}
			}
		}
		if !validOrigin(a.URL, true) {
			return c, fmt.Errorf("invalid %s origin", a.ID)
		}
		if env := a.definition.SecretEnv; env != "" {
			a.Token = strings.TrimSpace(os.Getenv(env))
			if a.Token == "" {
				return c, fmt.Errorf("missing %s", env)
			}
		}
	}
	layout, err := resolveLayout(c.Addons, f.Layout.Tabs, f.Layout.Widgets)
	c.Layout = layout
	return c, err
}
