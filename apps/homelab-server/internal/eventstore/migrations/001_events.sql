-- +goose Up
-- Databases from before Goose already have this table, so it must stay IF NOT EXISTS.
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
CREATE INDEX IF NOT EXISTS events_newest ON events (changed_at DESC, id DESC);
