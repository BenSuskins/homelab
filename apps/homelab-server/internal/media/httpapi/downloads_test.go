package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"slices"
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
	if len(page.Active.Items) != 1 || page.Active.Items[0].ID != "a" || page.Active.Items[0].Tone != "warning" {
		test.Fatalf("only unfinished downloads should be active: %+v", page.Active)
	}
	if page.Finished == nil || page.Finished.Count != "1" || page.Finished.Items[0].Tone != "positive" {
		test.Fatalf("%+v", page.Finished)
	}
	if page.Actions[0].Disabled || !page.Actions[1].Disabled {
		test.Error("nothing is stopped, so only pausing should be possible")
	}
}

func TestDetail(test *testing.T) {
	speed := int64(3_200_000)
	item := media.Download{
		Name: "Night.Ferry.S02E05.1080p.WEB-DL-TEAM", State: media.Downloading, Progress: 0.999, Size: 1_500_000_000,
		Position: 2, Speed: &speed, Remaining: 725 * time.Second,
	}
	row := present(item, "Downloading")
	if row.Title != "Night Ferry, S2 E5" || row.Detail != "99% · 13 min left" {
		test.Errorf("%+v", row)
	}
	want := []string{"Library: Downloading", "1.5 GB · 3.2 MB/s · Queue #2", item.Name}
	if !slices.Equal(row.More, want) {
		test.Errorf("got %q, want %q", row.More, want)
	}
	item.State, item.Remaining = media.Stalled, 0
	if row := present(item, ""); row.Detail != "Stalled · 99%" || row.Tone != "warning" {
		test.Errorf("%+v", row)
	}
	for remaining, want := range map[time.Duration]string{
		time.Second: "1 min left", 60 * time.Minute: "1 hr left", 65 * time.Minute: "1 hr 5 min left", 72 * time.Hour: "3 days left",
	} {
		if got := timeLeft(remaining); got != want {
			test.Errorf("timeLeft(%v) = %q, want %q", remaining, got, want)
		}
	}
	for bytes, want := range map[int64]string{0: "0 bytes", 999: "999 bytes", 12_345: "12 KB", 2_000_000: "2 MB"} {
		if got := fileSize(bytes); got != want {
			test.Errorf("fileSize(%d) = %q, want %q", bytes, got, want)
		}
	}
}
