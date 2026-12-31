package servarr

import (
	"reflect"
	"strings"
	"testing"
)

func TestReasonsFitOnAPhone(test *testing.T) {
	const better = "The copy you have is as good or better."
	const missing = "One or more movies expected in this release were not imported or missing"
	for name, example := range map[string]struct{ explanations, want []string }{
		// Radarr's own words for a real download.
		"custom formats": {[]string{missing, "Not a Custom Format upgrade for existing movie file(s). " +
			"New: [1080p WEB-DL, Not Original] (-139399) do not improve on Existing: [Atmos, HEVC, x265 (WEB)] (888000)"}, []string{better}},
		"repeats": {[]string{
			"Not an upgrade for existing episode file(s). Existing quality: WEBDL-1080p. New Quality HDTV-720p.",
			"Not a Custom Format upgrade for existing episode file(s). New: [] (0) do not improve on Existing: [] (5)",
		}, []string{better}},
		"equal score":  {[]string{"Existing file on disk has a equal or higher Custom Format score: 880610"}, []string{better}},
		"nothing else": {[]string{missing}, []string{"Some of its files couldn't be added."}},
		"already short": {
			[]string{"Sample", " ", "Not enough seeders: 0. Minimum seeders: 1"},
			[]string{"Sample", "Not enough seeders: 0. Minimum seeders: 1"},
		},
		"long sentence":  {[]string{strings.Repeat("é", 200)}, []string{strings.Repeat("é", 120) + "…"}},
		"long paragraph": {[]string{"It failed. " + strings.Repeat("More", 50)}, []string{"It failed."}},
		"none":           {nil, nil},
	} {
		if got := reasons(example.explanations); !reflect.DeepEqual(got, example.want) {
			test.Errorf("%s: %q", name, got)
		}
	}
}

func TestOnlyReleasesOfSomethingElseAreLeftOut(test *testing.T) {
	for rejection, want := range map[string]bool{
		"Wrong episode":                  true,
		"Wrong season":                   true,
		"Episode wasn't requested: 1x4":  true,
		"Full season pack":               false,
		"Not enough seeders: 1":          false,
		"Unknown Series. Wrong episode?": false,
	} {
		if got := unrelated.MatchString(rejection); got != want {
			test.Errorf("%s: %v", rejection, got)
		}
	}
}
