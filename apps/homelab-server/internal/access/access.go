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
	User  string `yaml:"user"`
	Admin string `yaml:"admin"`
}

func (policy Groups) Role(groups []string) Role {
	if policy.Admin != "" && slices.Contains(groups, policy.Admin) {
		return Admin
	}
	if policy.User != "" && slices.Contains(groups, policy.User) {
		return User
	}
	return Denied
}

func (groups Groups) Valid() bool {
	return groups.User != "" && groups.User != "*" &&
		groups.Admin != "" && groups.Admin != "*" && groups.User != groups.Admin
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
