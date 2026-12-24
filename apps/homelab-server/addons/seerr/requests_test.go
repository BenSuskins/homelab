package seerr

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"reflect"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addontest"
)

func TestRequestPageSkipsPagesWithoutIssues(test *testing.T) {
	var offsets []string
	upstream := http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		switch request.URL.Path {
		case "/api/v1/auth/me":
			writeTestResponse(test, response, `{"id":7}`)
		case "/api/v1/request":
			if request.URL.Query().Get("requestedBy") != "7" {
				test.Error("missing requestedBy filter")
			}
			offset := request.URL.Query().Get("skip")
			offsets = append(offsets, offset)
			if offset == "0" {
				writeTestResponse(test, response, `{"results":[{"id":1,"status":1}],"pageInfo":{"results":3}}`)
				return
			}
			writeTestResponse(test, response, `{"results":[{"id":2,"status":3}],"pageInfo":{"results":3}}`)
		default:
			test.Errorf("unexpected upstream path %s", request.URL.Path)
			response.WriteHeader(http.StatusNotFound)
		}
	})
	provider := client{addon.Connection{Origin: "https://media.test", Transport: addontest.InMemory{Service: upstream}}}
	response := httptest.NewRecorder()
	request := httptest.NewRequest(http.MethodGet, "/?scope=mine&status=issues&kind=all&offset=0", nil)
	provider.page(response, request)
	if response.Code != http.StatusOK {
		test.Fatalf("status = %d, body = %s", response.Code, response.Body)
	}
	var page struct {
		Results    []mediaRequest `json:"results"`
		NextOffset int            `json:"nextOffset"`
		HasMore    bool           `json:"hasMore"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &page); err != nil {
		test.Fatal(err)
	}
	if !reflect.DeepEqual(offsets, []string{"0", "1"}) || len(page.Results) != 1 || page.Results[0].ID != 2 || page.NextOffset != 2 || !page.HasMore {
		test.Fatalf("offsets = %v, page = %+v", offsets, page)
	}
}

func TestRequestPageTotalCoversEveryPage(test *testing.T) {
	upstream := http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/api/v1/auth/me" {
			writeTestResponse(test, response, `{"id":7}`)
			return
		}
		writeTestResponse(test, response, `{"results":[{"id":1,"status":3}],"pageInfo":{"results":137}}`)
	})
	provider := client{addon.Connection{Origin: "https://media.test", Transport: addontest.InMemory{Service: upstream}}}
	total := func(query string) any {
		test.Helper()
		response := httptest.NewRecorder()
		provider.page(response, httptest.NewRequest(http.MethodGet, "/?scope=mine&kind=all&"+query, nil))
		var page map[string]any
		if err := json.Unmarshal(response.Body.Bytes(), &page); err != nil {
			test.Fatal(err)
		}
		return page["total"]
	}
	for _, offset := range []string{"0", "100"} {
		if got := total("status=all&offset=" + offset); got != 137.0 {
			test.Errorf("offset %s has total %v", offset, got)
		}
	}
	if got := total("status=issues&offset=136"); got != nil {
		test.Error("issues reported Seerr's unfiltered total", got)
	}
}

func TestRequestPageRejectsAllScopeForNonManager(test *testing.T) {
	upstream := http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.URL.Path != "/api/v1/auth/me" {
			test.Errorf("unexpected upstream request: %s", request.URL.Path)
			response.WriteHeader(http.StatusInternalServerError)
			return
		}
		writeTestResponse(test, response, `{"id":7,"permissions":0}`)
	})
	provider := client{addon.Connection{Origin: "https://media.test", Transport: addontest.InMemory{Service: upstream}}}
	response := httptest.NewRecorder()
	provider.page(response, httptest.NewRequest(http.MethodGet, "/?scope=all&status=all&kind=all&offset=0", nil))
	if response.Code != http.StatusForbidden {
		test.Fatalf("status = %d, want %d", response.Code, http.StatusForbidden)
	}
}

func writeTestResponse(test *testing.T, response http.ResponseWriter, body string) {
	test.Helper()
	if _, err := fmt.Fprint(response, body); err != nil {
		test.Error(err)
	}
}
