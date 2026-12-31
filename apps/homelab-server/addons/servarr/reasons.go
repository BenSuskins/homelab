package servarr

import (
	"regexp"
	"slices"
	"strings"
)

// Sonarr and Radarr explain themselves by listing every format and score they compared.
// These are the explanations that people meet most, in words that fit on a phone.
var plainReasons = []struct {
	pattern *regexp.Regexp
	reason  string
}{
	{regexp.MustCompile(`(?i)^not an? .*upgrade for existing`), "The copy you have is as good or better."},
	{regexp.MustCompile(`(?i)^existing file.* custom format score`), "The copy you have is as good or better."},
	{regexp.MustCompile(`(?i)^existing file.* meets cutoff`), "The copy you have already meets your quality target."},
	{regexp.MustCompile(`(?i)^custom formats .*have score .* below`), "It scores below your profile's minimum."},
}

// incomplete only says that something else went wrong.
var incomplete = regexp.MustCompile(`(?i)^one or more .* expected in this release were not imported or missing`)

// unrelated marks a release of something other than what the search was for.
var unrelated = regexp.MustCompile(`(?i)^(wrong (episode|season|series|movie)\b|episode wasn't requested)`)

var (
	comparedFormats = regexp.MustCompile(`\s*\[[^\]]*\](\s*\(-?\d+\))?`)
	sentenceEnd     = regexp.MustCompile(`[.!?]\s+[A-Z]`)
)

const longestReason = 120

// reasons shortens a product's explanations and drops the repeats.
func reasons(explanations []string) []string {
	var found []string
	vague := ""
	for _, explanation := range explanations {
		explanation = strings.TrimSpace(explanation)
		if incomplete.MatchString(explanation) {
			vague = "Some of its files couldn't be added."
			continue
		}
		if reason := plainReason(explanation); reason != "" && !slices.Contains(found, reason) {
			found = append(found, reason)
		}
	}
	if len(found) == 0 && vague != "" {
		return []string{vague}
	}
	return found
}

func plainReason(explanation string) string {
	for _, known := range plainReasons {
		if known.pattern.MatchString(explanation) {
			return known.reason
		}
	}
	short := comparedFormats.ReplaceAllString(explanation, "")
	letters := []rune(short)
	if len(letters) <= longestReason {
		return short
	}
	if end := sentenceEnd.FindStringIndex(short); end != nil && len([]rune(short[:end[0]])) < longestReason {
		return short[:end[0]+1]
	}
	return strings.TrimSpace(string(letters[:longestReason])) + "…"
}
