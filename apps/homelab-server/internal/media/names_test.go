package media

import (
	"os"
	"path/filepath"
	"regexp"
	"testing"
)

// Products belong in their own addon. The rules and screens only know the ports.
func TestNamesNoProducts(test *testing.T) {
	products := regexp.MustCompile(`(?i)\b(seerr|plex|qbittorrent|sonarr|radarr)`)
	var files []string
	for _, pattern := range []string{"*.go", "httpapi/*.go"} {
		found, err := filepath.Glob(pattern)
		if err != nil {
			test.Fatal(err)
		}
		files = append(files, found...)
	}
	for _, name := range files {
		if name == "names_test.go" {
			continue
		}
		source, err := os.ReadFile(filepath.Clean(name))
		if err != nil {
			test.Fatal(err)
		}
		if match := products.Find(source); match != nil {
			test.Errorf("%s names %s", name, match)
		}
	}
}
