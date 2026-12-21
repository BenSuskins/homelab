package loki

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/coder/websocket"
)

func TestLiveLogFrames(test *testing.T) {
	ctx, cancel := context.WithTimeout(test.Context(), 5*time.Second)
	defer cancel()
	provider := httptest.NewServer(http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.URL.Path != "/loki/api/v1/tail" || request.URL.Query().Get("query") != `{host="lab+one"}` {
			test.Errorf("unexpected query %s", request.URL)
		}
		socket, err := websocket.Accept(response, request, nil)
		if err != nil {
			test.Error(err)
			return
		}
		defer socket.CloseNow()
		frame := []byte(
			`{"streams":[{"stream":{"host":"lab+one"},"values":[["1250000000","hello"],["invalid","ignored"]]}]}`,
		)
		if err := socket.Write(ctx, websocket.MessageText, frame); err != nil {
			test.Error(err)
		}
	}))
	defer provider.Close()
	routes := http.NewServeMux()
	for _, operation := range operations(addon.Connection{Origin: provider.URL, Transport: provider.Client().Transport}) {
		routes.HandleFunc(operation.Pattern, operation.Handle)
	}
	server := httptest.NewServer(routes)
	defer server.Close()
	socket, _, err := websocket.Dial(ctx, server.URL+"/v1/addons/loki/live?host=lab%2Bone", nil)
	if err != nil {
		test.Fatal(err)
	}
	defer socket.CloseNow()
	_, data, err := socket.Read(ctx)
	if err != nil {
		test.Fatal(err)
	}
	var rows []entry
	if json.Unmarshal(data, &rows) != nil || len(rows) != 1 || rows[0].Timestamp != 1.25 ||
		rows[0].Line != "hello" || rows[0].Labels["host"] != "lab+one" || strings.Contains(string(data), "streams") {
		test.Fatalf("unexpected response %s", data)
	}
}
