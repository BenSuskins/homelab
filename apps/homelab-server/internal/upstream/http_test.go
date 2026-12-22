package upstream_test

import (
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addontest"
)

func TestForwardingBoundary(test *testing.T) {
	incoming := httptest.NewRequest("POST", "/v1/addons/example/run?extra=1", nil)
	incoming.Header.Set("Authorization", "Bearer session")
	incoming.Header.Set("Cookie", "app=cookie")
	outbound := upstream.Request{
		Origin:  "https://service.test",
		Path:    "/run",
		Body:    "input",
		Headers: http.Header{"Authorization": {"Bearer provider"}},
	}
	for _, status := range []int{200, 302, 403} {
		service := forwardingService(test, status)
		response := httptest.NewRecorder()
		outbound.Send(response, incoming, addontest.InMemory{Service: service})
		if response.Header().Get("Set-Cookie") != "" || response.Header().Get("Location") != "" {
			test.Error("forwarded provider credentials or redirect")
		}
		if status == 302 {
			if response.Code != 502 || response.Body.Len() != 0 {
				test.Error("returned a redirect")
			}
		} else if response.Code != status || response.Body.String() != "response" || response.Header().Get("Content-Type") != "text/plain" {
			test.Error("lost upstream response")
		}
	}
}

func forwardingService(test *testing.T, status int) http.HandlerFunc {
	return func(writer http.ResponseWriter, request *http.Request) {
		body, err := io.ReadAll(request.Body)
		if err != nil || string(body) != "input" || request.URL.String() != "https://service.test/run" ||
			request.Header.Get("Authorization") != "Bearer provider" || request.Header.Get("Cookie") != "" {
			test.Fatal("forwarded untrusted request data")
		}
		writer.Header().Set("Set-Cookie", "key=private")
		writer.Header().Set("Location", "https://other.test")
		writer.Header().Set("Content-Type", "text/plain")
		writer.WriteHeader(status)
		if _, err := io.WriteString(writer, "response"); err != nil {
			test.Error(err)
		}
	}
}
