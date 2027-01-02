// Package eventstore keeps the Home feed in a SQLite file.
package eventstore

import (
	"context"
	"database/sql"
	"embed"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/telemetry"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/georgysavva/scany/v2/sqlscan"
	"github.com/pressly/goose/v3"
)

//go:embed migrations/*.sql
var migrations embed.FS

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

type record struct {
	ID           int64
	ChangedAt    int64
	Symbol       string
	Title        string
	Detail       string
	StatusLabel  string
	StatusSymbol string
	StatusTone   string
}

func Open(ctx context.Context, dir string) (*Store, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create data directory: %w", err)
	}
	database, err := telemetry.OpenDatabase(filepath.Join(dir, "events.db"))
	if err != nil {
		return nil, fmt.Errorf("open events: %w", err)
	}
	// One connection, so a write and a read never find the file locked.
	database.SetMaxOpenConns(1)
	if err := prepare(ctx, database); err != nil {
		return nil, errors.Join(fmt.Errorf("prepare events: %w", err), database.Close())
	}
	if err := telemetry.WatchDatabase(database); err != nil {
		return nil, errors.Join(fmt.Errorf("watch events: %w", err), database.Close())
	}
	return &Store{database}, nil
}

func prepare(ctx context.Context, database *sql.DB) error {
	if _, err := database.ExecContext(ctx, "PRAGMA journal_mode = WAL"); err != nil {
		return err
	}
	files, err := fs.Sub(migrations, "migrations")
	if err != nil {
		return err
	}
	provider, err := goose.NewProvider(goose.DialectSQLite3, database, files)
	if err != nil {
		return err
	}
	_, err = provider.Up(ctx)
	return err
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
			slog.ErrorContext(ctx, "event rollback failed")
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
func (store *Store) Before(ctx context.Context, cursor Cursor, limit int) ([]Row, error) {
	var records []record
	if err := sqlscan.Select(ctx, store.database, &records, newest, cursor.changed, cursor.id, limit); err != nil {
		return nil, err
	}
	var page []Row
	for _, record := range records {
		page = append(page, Row{
			ID:      record.ID,
			Changed: time.UnixMilli(record.ChangedAt),
			Symbol:  record.Symbol,
			Title:   record.Title,
			Detail:  record.Detail,
			Status: addon.Component{
				Label:  record.StatusLabel,
				Symbol: record.StatusSymbol,
				Tone:   record.StatusTone,
			},
		})
	}
	return page, nil
}
