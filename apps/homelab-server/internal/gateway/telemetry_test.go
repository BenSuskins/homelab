package gateway

import (
	"bytes"
	"context"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/telemetry"
	"github.com/coder/websocket"
	"github.com/go-chi/chi/v5"
)

func TestLogsDoNotIdentifyPeopleOrHoldCredentials(test *testing.T) {
	var logs bytes.Buffer
	previous := slog.Default()
	slog.SetDefault(slog.New(telemetry.NewLogHandler(&logs, slog.LevelDebug)))
	test.Cleanup(func() { slog.SetDefault(previous) })
	gateway, _ := fixture(test)
	handler := gateway.routes()

	request(handler, "GET", "/v1/callback?code=leak-code&state=leak-state", "", "")
	request(handler, "GET", "/v1/manifest?token=leak-query", "leak-token", "")
	request(handler, "GET", "/v1/addons/leak-path", "", "")
	request(handler, "POST", "/v1/session", "", `{"code":"leak-code","verifier":"leak-verifier"}`)
	if strings.Contains(logs.String(), "leak") {
		test.Errorf("personal data or a credential is in the log:\n%s", &logs)
	}
	for _, expected := range []string{"access refused", "sign-in cookie does not match", `/v1/callback"`, `"status":401`} {
		if !strings.Contains(logs.String(), expected) {
			test.Errorf("missing %s in:\n%s", expected, &logs)
		}
	}
}

// The live logs page is a WebSocket, which cannot open if the middleware hides the connection.
func TestWebSocketOpensThroughTheMiddleware(test *testing.T) {
	router := chi.NewRouter()
	router.Use(telemetry.Middleware())
	router.Get("/live", func(response http.ResponseWriter, request *http.Request) {
		socket, err := websocket.Accept(response, request, nil)
		if err != nil {
			test.Error(err)
			return
		}
		if err := socket.Close(websocket.StatusNormalClosure, ""); err != nil {
			test.Error(err)
		}
	})
	server := httptest.NewServer(router)
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	socket, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(server.URL, "http")+"/live", nil)
	if err != nil {
		test.Fatal(err)
	}
	if _, _, err := socket.Read(ctx); websocket.CloseStatus(err) != websocket.StatusNormalClosure {
		test.Errorf("read = %v", err)
	}
}
