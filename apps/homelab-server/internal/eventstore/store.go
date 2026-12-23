// Package eventstore keeps the Home feed in a SQLite file.
package eventstore

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	_ "modernc.org/sqlite"
)

const schema = `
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

// A repeated message leaves its row alone, so a retry can't move it to the top.
const upsert = `
INSERT INTO events (source, key, type, symbol, title, detail, status_label, status_symbol, status_tone, changed_at)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT (source, key) DO UPDATE SET
	type = excluded.type,
	symbol = excluded.symbol,
	title = excluded.title,
	detail = excluded.detail,
	status_label = excluded.status_label,
	status_symbol = excluded.status_symbol,
	status_tone = excluded.status_tone,
	changed_at = excluded.changed_at
WHERE (type, title, detail, status_label, status_tone)
	<> (excluded.type, excluded.title, excluded.detail, excluded.status_label, excluded.status_tone)`

const newest = `
SELECT id, changed_at, symbol, title, detail, status_label, status_symbol, status_tone
FROM events
WHERE (changed_at, id) < (?, ?)
ORDER BY changed_at DESC, id DESC
LIMIT ?`

type Store struct {
	database *sql.DB
}

// Entry is a recorded event together with the symbol its type had at the time.
type Entry struct {
	addon.Event
	Symbol string
}

// Row is one line of the feed.
type Row struct {
	ID      int64
	Changed time.Time
	Symbol  string
	Title   string
	Detail  string
	Status  addon.Component
}

func Open(ctx context.Context, dir string) (*Store, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create data directory: %w", err)
	}
	database, err := sql.Open("sqlite", filepath.Join(dir, "events.db"))
	if err != nil {
		return nil, fmt.Errorf("open events: %w", err)
	}
	// One connection, so a write and a read never find the file locked.
	database.SetMaxOpenConns(1)
	if _, err := database.ExecContext(ctx, "PRAGMA journal_mode = WAL;"+schema); err != nil {
		return nil, errors.Join(fmt.Errorf("prepare events: %w", err), database.Close())
	}
	return &Store{database}, nil
}

func (store *Store) Close() error { return store.database.Close() }

// Record saves every entry of one message or none of them.
func (store *Store) Record(ctx context.Context, source string, changed time.Time, entries []Entry) error {
	transaction, err := store.database.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() {
		if err := transaction.Rollback(); err != nil && !errors.Is(err, sql.ErrTxDone) {
			slog.Error("event rollback failed")
		}
	}()
	for _, entry := range entries {
		_, err := transaction.ExecContext(ctx, upsert,
			source, entry.Key, entry.Type, entry.Symbol, entry.Title, entry.Detail,
			entry.Status.Label, entry.Status.Symbol, entry.Status.Tone, changed.UnixMilli())
		if err != nil {
			return err
		}
	}
	return transaction.Commit()
}

// Before returns the rows that come after the given cursor, newest first.
func (store *Store) Before(ctx context.Context, cursor Cursor, limit int) (page []Row, err error) {
	rows, err := store.database.QueryContext(ctx, newest, cursor.changed, cursor.id, limit)
	if err != nil {
		return nil, err
	}
	defer func() { err = errors.Join(err, rows.Close()) }()
	for rows.Next() {
		var row Row
		var changed int64
		if err := rows.Scan(&row.ID, &changed, &row.Symbol, &row.Title, &row.Detail,
			&row.Status.Label, &row.Status.Symbol, &row.Status.Tone); err != nil {
			return nil, err
		}
		row.Changed = time.UnixMilli(changed)
		page = append(page, row)
	}
	return page, rows.Err()
}
