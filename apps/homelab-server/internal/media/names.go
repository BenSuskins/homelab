package media

import (
	"regexp"
	"strconv"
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

var (
	releaseGroup   = regexp.MustCompile(`^\s*\[[^\]]*\]\s*`)
	releaseEpisode = regexp.MustCompile(`(?i)^S(\d{1,2})(?:E(\d{1,3}))?(?:-?E?(\d{1,3}))?$`)
	releaseYear    = regexp.MustCompile(`^\(?(?:19|20)\d\d\)?$`)
	releaseQuality = regexp.MustCompile(
		`(?i)^[\[(]?(?:\d{3,4}[pi]|4k|uhd|web|web-?dl|web-?rip|blu-?ray|bd-?rip|br-?rip|dvd-?rip|dvd|hdtv|remux|proper|repack|complete|multi)(?:[-\])].*)?$`,
	)
)

// ReadableName turns a release name such as "Night.Ferry.S02E05.1080p.WEB-DL-TEAM" into
// "Night Ferry, S2 E5". It returns a name that it can't take apart as it is.
func ReadableName(release string) string {
	words := strings.FieldsFunc(releaseGroup.ReplaceAllString(release, ""), func(letter rune) bool {
		return letter == '.' || letter == '_' || unicode.IsSpace(letter)
	})
	end, part := len(words), ""
	for index, word := range words {
		if index == 0 {
			continue
		}
		if match := releaseEpisode.FindStringSubmatch(word); match != nil {
			end, part = index, episodeLabel(match[1], match[2], match[3])
			break
		}
		if releaseQuality.MatchString(word) {
			end = index
			break
		}
	}
	if end == len(words) {
		return release
	}
	// Titles can hold a year of their own, so only the last word counts as the date.
	if end > 1 && releaseYear.MatchString(words[end-1]) {
		end--
	}
	name := strings.TrimRight(strings.Join(words[:end], " "), " -([")
	if name == "" {
		return release
	}
	return name + part
}

func episodeLabel(season, first, last string) string {
	switch {
	case first == "":
		return ", season " + plain(season)
	case last == "":
		return ", " + EpisodeCode(plain(season), plain(first))
	default:
		return ", " + EpisodeCode(plain(season), plain(first)) + "–" + plain(last)
	}
}

// EpisodeCode reads like "S2 E5".
func EpisodeCode(season, episode string) string { return "S" + season + " E" + episode }

func plain(digits string) string {
	number, err := strconv.Atoi(digits)
	if err != nil {
		return digits
	}
	return strconv.Itoa(number)
}
