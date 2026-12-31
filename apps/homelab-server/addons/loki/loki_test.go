package loki

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/logs"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/coder/websocket"
)

func TestLiveLogFrames(test *testing.T) {
	ctx, cancel := context.WithTimeout(test.Context(), 5*time.Second)
	defer cancel()
	provider := httptest.NewServer(liveTail(test, ctx))
	defer provider.Close()
	source := client{addon.Connection{Origin: provider.URL, Transport: provider.Client().Transport}}
	listening := false
	stop := errors.New("enough")
	var rows []logs.Entry
	err := source.Follow(ctx, logs.Query{Host: "lab+one"}, func() error {
		listening = true
		return nil
	}, func(entries []logs.Entry) error {
		rows = entries
		return stop
	})
	if !errors.Is(err, stop) || !listening {
		test.Fatal(err)
	}
	if len(rows) != 1 || !rows[0].Time.Equal(time.Unix(1, 25e7)) || rows[0].Raw != "hello" || rows[0].Host() != "lab+one" {
		test.Fatalf("unexpected lines %v", rows)
	}
}

func liveTail(test *testing.T, ctx context.Context) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		if request.URL.Path != "/loki/api/v1/tail" || request.URL.Query().Get("query") != `{host="lab+one"}` {
			test.Errorf("unexpected query %s", request.URL)
		}
		socket, err := websocket.Accept(response, request, nil)
		if err != nil {
			test.Error(err)
			return
		}
		defer func() {
			if err := socket.CloseNow(); err != nil {
				test.Logf("socket close: %v", err)
			}
		}()
		frame := []byte(
			`{"streams":[{"stream":{"host":"lab+one"},"values":[["1250000000","hello"],["invalid","ignored"]]}]}`,
		)
		if err := socket.Write(ctx, websocket.MessageText, frame); err != nil {
			test.Error(err)
		}
	}
}
