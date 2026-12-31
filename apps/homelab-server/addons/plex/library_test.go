package plex

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type fakePlex struct{ test *testing.T }

func (service fakePlex) RoundTrip(request *http.Request) (*http.Response, error) {
	token := request.Header.Get("X-Plex-Token")
	result := httptest.NewRecorder()
	result.Header().Set("Content-Type", "application/json")
	var body string
	switch request.URL.String() {
	case "http://library/identity":
		if token != "" {
			service.test.Error("unexpected token on identity")
		}
		result.Header().Set("Content-Type", "application/xml")
		body = `<MediaContainer machineIdentifier="home"/>`
	case "https://clients.plex.tv/api/v2/resources":
		if token != "person" {
			service.test.Error("expected personal grant")
		}
		body = `[{"clientIdentifier":"other","accessToken":"other-secret"},{"clientIdentifier":"home","accessToken":"home-secret"}]`
	case "http://library/library/sections":
		if token != "home-secret" {
			service.test.Error("wrong server credential")
		}
		body = `{"MediaContainer":{"Directory":[{"type":"show","key":"2"}]}}`
	case "http://library/library/sections/2/all?sort=addedAt%3Adesc&type=4":
		body = `{"MediaContainer":{"Metadata":[{"ratingKey":"5","guid":"plex://episode/5","title":"Pilot","addedAt":100}]}}`
	case "http://library/library/sections/2/all?includeGuids=1&sort=lastViewedAt%3Adesc&type=2":
		body = `{"MediaContainer":{"Metadata":[{"guid":"plex://show/1","viewCount":1,"Guid":[{"id":"tmdb://42"}]},{"guid":"plex://show/2","viewCount":0,"Guid":[{"id":"tmdb://43"}]}]}}`
	default:
		service.test.Fatalf("unexpected request %s", request.URL)
	}
	if _, err := io.WriteString(result, body); err != nil {
		return nil, err
	}
	return result.Result(), nil
}

func TestLibraryUsesOnlyConfiguredServer(test *testing.T) {
	connection := addon.Connection{Origin: "http://library", Transport: fakePlex{test}}
	const expected = `"title":"Pilot"`
	response := httptest.NewRecorder()
	request := httptest.NewRequest("GET", "/", nil)
	request.Header.Set("X-Homelab-Library", "person")
	legacyArrivals(connection)(response, request)
	if response.Code != 200 || !strings.Contains(response.Body.String(), expected) ||
		strings.Contains(response.Body.String(), "secret") {
		test.Fatalf("unexpected library response %d %s", response.Code, response.Body.String())
	}
	products := new(media.Products)
	access := media.LibraryAccess{Token: "person"}
	if products.Watched(request.Context(), access) != nil {
		test.Fatal("disabled library returned history")
	}
	products.UseLibrary(Library{connection})
	titles := products.Watched(request.Context(), access)
	if len(titles) != 1 || titles[0] != (media.TitleID{Kind: media.Series, ID: 42}) {
		test.Fatal(titles)
	}
	if products.Watched(request.Context(), media.LibraryAccess{}) != nil {
		test.Fatal("history without a grant")
	}
}
