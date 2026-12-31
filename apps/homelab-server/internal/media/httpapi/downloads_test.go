package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

type fakeClient struct {
	media.DownloadClient
	items []media.Download
}

func (f fakeClient) Name() string { return "Client" }

func (f fakeClient) List(context.Context) ([]media.Download, error) { return f.items, nil }

func (f fakeClient) Speeds(context.Context) (media.Speeds, error) {
	return media.Speeds{}, errors.New("no speeds")
}

func TestPageWithoutSpeedsStillShowsTheQueue(test *testing.T) {
	client := fakeClient{items: []media.Download{
		{ID: "b", Name: "Done", State: media.Downloaded, Progress: 1},
		{ID: "a", Name: "Broken", State: media.MissingFiles, Progress: 0.5, Position: 2},
	}}
	response := httptest.NewRecorder()
	downloads{media: media.NewDownloads(client)}.page(response, httptest.NewRequest(http.MethodGet, "/", nil))
	var page downloadsPage
	if err := json.Unmarshal(response.Body.Bytes(), &page); err != nil {
		test.Fatal(err)
	}
	if page.Speeds != nil || page.Notice == "" {
		test.Errorf("speeds %v, notice %q", page.Speeds, page.Notice)
	}
	if len(page.Items) != 2 || page.Items[0].ID != "a" || page.Items[0].Tone != "warning" {
		test.Fatalf("unfinished downloads should come first: %+v", page.Items)
	}
	if page.Actions[0].Disabled || !page.Actions[1].Disabled {
		test.Error("nothing is stopped, so only pausing should be possible")
	}
}

func TestDetail(test *testing.T) {
	speed := int64(3_200_000)
	item := media.Download{
		State: media.Downloading, Progress: 0.999, Size: 1_500_000_000, Position: 2,
		Speed: &speed, Remaining: 725 * time.Second,
	}
	const want = "99% · Downloading · 1.5 GB · Queue #2 · 3.2 MB/s · ETA 0:12:05"
	if got := detail(item); got != want {
		test.Errorf("got %q, want %q", got, want)
	}
	for bytes, want := range map[int64]string{0: "0 bytes", 999: "999 bytes", 12_345: "12 KB", 2_000_000: "2 MB"} {
		if got := fileSize(bytes); got != want {
			test.Errorf("fileSize(%d) = %q, want %q", bytes, got, want)
		}
	}
}
