package seerr

import (
	"errors"
	"fmt"
	"net/http"
	"reflect"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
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
	page, err := provider.visit(&media.Session{}).requests(test.Context(), "issues", "all", "mine", 0)
	if err != nil {
		test.Fatal(err)
	}
	if !reflect.DeepEqual(offsets, []string{"0", "1"}) || len(page.rows) != 1 || page.rows[0].ID != 2 || page.next != 2 || !page.more {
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
	total := func(status string, offset uint64) *uint64 {
		test.Helper()
		page, err := provider.visit(&media.Session{}).requests(test.Context(), status, "all", "mine", offset)
		if err != nil {
			test.Fatal(err)
		}
		return page.total
	}
	for _, offset := range []uint64{0, 100} {
		if got := total("all", offset); got == nil || *got != 137 {
			test.Errorf("offset %d has total %v", offset, got)
		}
	}
	if got := total("issues", 136); got != nil {
		test.Error("issues reported Seerr's unfiltered total", *got)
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
	_, err := provider.visit(&media.Session{}).requests(test.Context(), "all", "all", "all", 0)
	if !errors.Is(explain(err), media.ErrNoAccess) {
		test.Fatal(err)
	}
}

func writeTestResponse(test *testing.T, response http.ResponseWriter, body string) {
	test.Helper()
	if _, err := fmt.Fprint(response, body); err != nil {
		test.Error(err)
	}
}
