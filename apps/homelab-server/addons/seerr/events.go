package seerr

import (
	"encoding/json"
	"errors"
	"net/http"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

const (
	mediaRequested = "media_requested"
	mediaAvailable = "media_available"
)

func mediaEvents() *addon.Events {
	return &addon.Events{
		Types: []addon.EventType{
			{Name: mediaRequested, Symbol: "plus.rectangle.on.rectangle"},
			{Name: mediaAvailable, Symbol: "play.rectangle"},
		},
		Read: readNotification,
	}
}

// notification holds the fields used from Seerr's default webhook payload.
type notification struct {
	Type    string `json:"notification_type"`
	Event   string
	Subject string
	Media   struct {
		Type string `json:"media_type"`
	}
	Request struct {
		ID          string `json:"request_id"`
		RequestedBy string `json:"requestedBy_username"`
	}
}

func readNotification(request *http.Request) ([]addon.Event, error) {
	var message notification
	if err := json.NewDecoder(request.Body).Decode(&message); err != nil {
		return nil, errors.New("notification is not JSON")
	}
	var event addon.Event
	switch message.Type {
	case "MEDIA_PENDING", "MEDIA_AUTO_APPROVED":
		event.Type = mediaRequested
		event.Status = addon.Component{Symbol: "clock", Label: "Requested", Tone: "accent"}
	case "MEDIA_AVAILABLE":
		event.Type = mediaAvailable
		event.Status = addon.Component{Symbol: "checkmark", Label: "Available", Tone: "positive"}
	default:
		// Includes the message behind the Test button in Seerr's settings.
		return nil, nil
	}
	if message.Request.ID == "" || message.Subject == "" {
		return nil, errors.New("notification has no request or title")
	}
	// Requested and available are separate rows for the same request.
	event.Key = event.Type + ":" + message.Request.ID
	event.Title = message.Subject
	event.Detail = message.detail()
	return []addon.Event{event}, nil
}

func (message notification) detail() string {
	parts := []string{"Movie"}
	if message.Media.Type == "tv" {
		parts[0] = "TV series"
	}
	// Seerr has no field for the quality, only its own sentence about the request.
	if strings.HasPrefix(message.Event, "4K ") || strings.HasPrefix(message.Event, "New 4K ") {
		parts = append(parts, "4K")
	}
	if person := message.Request.RequestedBy; person != "" {
		parts = append(parts, "requested by "+person)
	}
	return strings.Join(parts, " · ")
}
