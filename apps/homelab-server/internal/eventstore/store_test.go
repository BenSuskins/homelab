package eventstore

import (
	"database/sql"
	"path/filepath"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// before is the table that the server created by itself, before it used Goose.
const before = `
CREATE TABLE IF NOT EXISTS events (
	id            INTEGER PRIMARY KEY,
	source        TEXT NOT NULL,
	key           TEXT NOT NULL,
	type          TEXT NOT NULL,
	symbol        TEXT NOT NULL,
	title         TEXT NOT NULL,
	detail        TEXT NOT NULL,
	status_label  TEXT NOT NULL,
	status_symbol TEXT NOT NULL,
	status_tone   TEXT NOT NULL,
	changed_at    INTEGER NOT NULL,
	UNIQUE (source, key)
);
CREATE INDEX IF NOT EXISTS events_newest ON events (changed_at DESC, id DESC);`

func TestDatabaseFromBeforeGooseKeepsItsEvents(test *testing.T) {
	dir := test.TempDir()
	database, err := sql.Open("sqlite", filepath.Join(dir, "events.db"))
	if err != nil {
		test.Fatal(err)
	}
	old := &Store{database}
	if _, err := database.Exec(before); err != nil {
		test.Fatal(err)
	}
	status := addon.Component{Label: "Done", Symbol: "checkmark", Tone: "good"}
	event := addon.Event{Key: "1", Type: "deploy", Title: "Old", Detail: "Kept", Status: status}
	changed := time.UnixMilli(1_700_000_000_123)
	if err := old.Record(test.Context(), "github", changed, []Entry{{event, "star"}}); err != nil {
		test.Fatal(err)
	}
	if err := old.Close(); err != nil {
		test.Fatal(err)
	}
	// The second start must leave an up to date database alone.
	for range 2 {
		store, err := Open(test.Context(), dir)
		if err != nil {
			test.Fatal(err)
		}
		rows, err := store.Before(test.Context(), Newest, 10)
		if err != nil || len(rows) != 1 {
			test.Fatal(rows, err)
		}
		row := rows[0]
		if row.Title != "Old" || row.Detail != "Kept" || row.Symbol != "star" || !row.Changed.Equal(changed) ||
			row.Status.Label != "Done" || row.Status.Symbol != "checkmark" || row.Status.Tone != "good" {
			test.Errorf("event changed: %+v", row)
		}
		if err := store.Close(); err != nil {
			test.Fatal(err)
		}
	}
}
