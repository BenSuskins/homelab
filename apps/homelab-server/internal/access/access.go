package access

import "slices"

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

func (g Groups) Role(groups []string) Role {
	if g.Admin != "" && slices.Contains(groups, g.Admin) {
		return Admin
	}
	if g.User == "*" || (g.User != "" && slices.Contains(groups, g.User)) {
		return User
	}
	return Denied
}
func (r Role) Allows(adminOnly bool) bool { return r == Admin || (r == User && !adminOnly) }
