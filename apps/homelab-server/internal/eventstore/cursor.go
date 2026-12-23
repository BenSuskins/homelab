package eventstore

import (
	"errors"
	"fmt"
	"math"
)

// Cursor marks a place in the feed. Counting rows instead would repeat some of
// them whenever something new arrived between two pages.
type Cursor struct{ changed, id int64 }

// Newest is the top of the feed.
var Newest = Cursor{math.MaxInt64, math.MaxInt64}

func (row Row) Cursor() Cursor { return Cursor{row.Changed.UnixMilli(), row.ID} }

func (cursor Cursor) String() string { return fmt.Sprintf("%d-%d", cursor.changed, cursor.id) }

func ParseCursor(text string) (Cursor, error) {
	var cursor Cursor
	if _, err := fmt.Sscanf(text, "%d-%d", &cursor.changed, &cursor.id); err != nil || cursor.String() != text {
		return Cursor{}, errors.New("invalid cursor")
	}
	return cursor, nil
}
