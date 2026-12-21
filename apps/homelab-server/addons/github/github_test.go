package github

import "testing"

func TestPathComponents(test *testing.T) {
	for _, value := range []string{"BenSuskins", "my-repo", "release_2.0.yml", ".github"} {
		if !validPathComponent(value) {
			test.Errorf("rejected %q", value)
		}
	}
	for _, value := range []string{"", ".", "..", "../file", "owner/repo", "x%2Fy", "name?ref=main", "name#fragment", "file\n"} {
		if validPathComponent(value) {
			test.Errorf("accepted %q", value)
		}
	}
}
