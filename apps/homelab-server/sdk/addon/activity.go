package addon

import (
	"net/http"
	"time"
)

// Activity is one thing that happened, ready to show in the Home feed.
type Activity struct {
	// ID stays the same between reads. The addon only needs it to be unique among its own entries.
	ID     string    `json:"id"`
	Time   time.Time `json:"time"`
	Title  string    `json:"title"`
	Detail string    `json:"detail,omitempty"`
	Status Component `json:"status"`
}

// ActivitySource supplies recent activity while its view is placed on a tab.
type ActivitySource struct {
	View string
	Read func(ActivityRequest) ([]Activity, error)
}

// ActivityRequest carries what one source needs to answer one person's request.
type ActivityRequest struct {
	// Incoming holds the caller's headers, including linked provider sessions.
	Incoming *http.Request
	// Headers are returned to the app even when the read fails, so a provider
	// session that was renewed along the way is not lost.
	Headers    http.Header
	Connection Connection
	Options    map[string]any
	Limit      int
}
