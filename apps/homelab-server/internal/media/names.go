package media

import (
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

// normalized ignores case and accents, which products write differently.
func normalized(name string) string {
	return strings.Map(func(letter rune) rune {
		if unicode.Is(unicode.Mn, letter) {
			return -1
		}
		return unicode.ToLower(letter)
	}, norm.NFD.String(strings.TrimSpace(name)))
}
