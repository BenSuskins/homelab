package plex

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type fakePlex struct{ test *testing.T }

func (service fakePlex) RoundTrip(request *http.Request) (*http.Response, error) {
	token := request.Header.Get("X-Plex-Token")
	result := httptest.NewRecorder()
	result.Header().Set("Content-Type", "application/json")
	switch request.URL.String() {
	case "http://library/identity":
		if token != "" {
			service.test.Error("unexpected token on identity")
		}
		result.Header().Set("Content-Type", "application/xml")
		io.WriteString(result, `<MediaContainer machineIdentifier="home"/>`)
	case "https://clients.plex.tv/api/v2/resources":
		if token != "person" {
			service.test.Error("expected personal grant")
		}
		io.WriteString(
			result,
			`[{"clientIdentifier":"other","accessToken":"other-secret"},{"clientIdentifier":"home","accessToken":"home-secret"}]`,
		)
	case "http://library/library/sections":
		if token != "home-secret" {
			service.test.Error("wrong server credential")
		}
		io.WriteString(result, `{"MediaContainer":{"Directory":[{"type":"show","key":"2"}]}}`)
	case "http://library/library/sections/2/all?sort=addedAt%3Adesc&type=4":
		io.WriteString(
			result,
			`{"MediaContainer":{"Metadata":[{"ratingKey":"5","guid":"plex://episode/5","title":"Pilot","addedAt":100}]}}`,
		)
	case "http://library/library/sections/2/all?includeGuids=1&sort=lastViewedAt%3Adesc&type=2":
		io.WriteString(
			result,
			`{"MediaContainer":{"Metadata":[{"guid":"plex://show/1","viewCount":1,"Guid":[{"id":"tmdb://42"}]},{"guid":"plex://show/2","viewCount":0,"Guid":[{"id":"tmdb://43"}]}]}}`,
		)
	default:
		service.test.Fatalf("unexpected request %s", request.URL)
	}
	return result.Result(), nil
}

func TestLibraryUsesOnlyConfiguredServer(test *testing.T) {
	connection := addon.Connection{Origin: "http://library", Transport: fakePlex{test}}
	const expected = `"title":"Pilot"`
	response := httptest.NewRecorder()
	request := httptest.NewRequest("GET", "/", nil)
	request.Header.Set("X-Homelab-Library", "person")
	arrivals(connection)(response, request)
	if response.Code != 200 || !strings.Contains(response.Body.String(), expected) ||
		strings.Contains(response.Body.String(), "secret") {
		test.Fatalf("unexpected library response %d %s", response.Code, response.Body.String())
	}
	var history History
	if history.Watched(request) != nil {
		test.Fatal("disabled library returned history")
	}
	history.connection.Store(&connection)
	seeds := history.Watched(request)
	if len(seeds) != 1 || seeds[0].Type != "tv" || seeds[0].ID != 42 {
		test.Fatal(seeds)
	}
}
