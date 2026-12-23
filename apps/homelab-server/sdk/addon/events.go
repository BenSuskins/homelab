package addon

import (
	"errors"
	"fmt"
	"net/http"
)

// EventType is a kind of thing that can happen, registered when the server starts.
type EventType struct {
	Name string
	// Symbol is the SF Symbol drawn beside every event of this type.
	Symbol string
}

// Event is one row in the Home feed. Recording an event again with the same key
// changes that row, and moves it to the top when anything in it is different.
type Event struct {
	Key    string
	Type   string
	Title  string
	Detail string
	Status Component
}

// Events lets a service outside the server report what happened to an addon.
type Events struct {
	Types []EventType
	// Read turns one incoming message into events. No events and no error means
	// the message was understood and is not worth a row.
	Read func(*http.Request) ([]Event, error)
}

func (events Events) validate() error {
	if events.Read == nil || len(events.Types) == 0 {
		return errors.New("events need types and a reader")
	}
	seen := map[string]bool{}
	for _, kind := range events.Types {
		if kind.Name == "" || kind.Symbol == "" || seen[kind.Name] {
			return fmt.Errorf("invalid or duplicate event type %q", kind.Name)
		}
		seen[kind.Name] = true
	}
	return nil
}
