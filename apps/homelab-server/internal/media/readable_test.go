package media

import "testing"

func TestReadableName(test *testing.T) {
	for release, want := range map[string]string{
		"Night.Ferry.S02E05.1080p.WEB-DL-TEAM":          "Night Ferry, S2 E5",
		"Night.Ferry.S02E05E06.1080p.WEB-DL-TEAM":       "Night Ferry, S2 E5–6",
		"Night Ferry S02 COMPLETE 1080p WEB":            "Night Ferry, season 2",
		"Night.Ferry.2024.S01E01.720p.HDTV":             "Night Ferry, S1 E1",
		"Harbour.Lights.2026.2160p.WEB-DL.DV.HDR-GROUP": "Harbour Lights",
		"Harbour Lights (2026) [1080p] [BluRay]":        "Harbour Lights",
		"Harbour.Lights.2026.BluRay-GROUP":              "Harbour Lights",
		"2001.A.Space.Odyssey.1968.1080p.BluRay":        "2001 A Space Odyssey",
		"1917.2019.1080p.WEBRip":                        "1917",
		"Blade.Runner.2049.2017.1080p":                  "Blade Runner 2049",
		"[Group] Quiet_Orbit_S01E03_1080p":              "Quiet Orbit, S1 E3",
		"ubuntu-26.04-desktop-amd64.iso":                "ubuntu-26.04-desktop-amd64.iso",
		"A plain name":                                  "A plain name",
		"1080p":                                         "1080p",
		"":                                              "",
	} {
		if got := ReadableName(release); got != want {
			test.Errorf("ReadableName(%q) = %q, want %q", release, got, want)
		}
	}
}
