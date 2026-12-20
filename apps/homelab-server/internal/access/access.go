package access

import (
	"slices"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type Role int

const (
	Denied Role = iota
	User
	Admin
)

type Groups struct {
	AllowAuthenticated bool   `yaml:"allow_authenticated"`
	User               string `yaml:"user"`
	Admin              string `yaml:"admin"`
}

func (policy Groups) Role(groups []string) Role {
	if policy.Admin != "" && slices.Contains(groups, policy.Admin) {
		return Admin
	}
	if policy.AllowAuthenticated || (policy.User != "" && slices.Contains(groups, policy.User)) {
		return User
	}
	return Denied
}

func (groups Groups) Valid() bool {
	if groups.Admin == "" || groups.Admin == "*" || groups.User == "*" || groups.Admin == groups.User {
		return false
	}
	return groups.AllowAuthenticated != (groups.User != "")
}

func (role Role) Permits(audience addon.Audience, widget bool) bool {
	switch audience {
	case addon.Administrators:
		return !widget && role == Admin
	case addon.Members:
		return !widget && (role == User || role == Admin)
	case addon.MembersAndWidgets:
		return (role == User || role == Admin)
	default:
		return false
	}
}
