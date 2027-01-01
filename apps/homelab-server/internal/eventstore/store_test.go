package eventstore

import (
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func TestEventsSurviveARestart(test *testing.T) {
	dir := test.TempDir()
	first, err := Open(test.Context(), dir)
	if err != nil {
		test.Fatal(err)
	}
	status := addon.Component{Label: "Done", Symbol: "checkmark", Tone: "good"}
	event := addon.Event{Key: "1", Type: "deploy", Title: "Update", Detail: "Kept", Status: status}
	changed := time.UnixMilli(1_700_000_000_123)
	if err := first.Record(test.Context(), "github", changed, []Entry{{event, "star"}}); err != nil {
		test.Fatal(err)
	}
	if err := first.Close(); err != nil {
		test.Fatal(err)
	}
	store, err := Open(test.Context(), dir)
	if err != nil {
		test.Fatal(err)
	}
	rows, err := store.Before(test.Context(), Newest, 10)
	if err != nil || len(rows) != 1 {
		test.Fatal(rows, err)
	}
	row := rows[0]
	if row.Title != "Update" || row.Detail != "Kept" || row.Symbol != "star" || !row.Changed.Equal(changed) ||
		row.Status.Label != "Done" || row.Status.Symbol != "checkmark" || row.Status.Tone != "good" {
		test.Errorf("event changed: %+v", row)
	}
	if err := store.Close(); err != nil {
		test.Fatal(err)
	}
}
