package upstream

import (
	"context"
	"errors"
	"net"
)

// Category names why a request failed without repeating the error, which can hold a URL with a key.
func Category(err error) string {
	if errors.Is(err, context.Canceled) {
		return "cancelled"
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "timeout"
	}
	var failure net.Error
	if errors.As(err, &failure) && failure.Timeout() {
		return "timeout"
	}
	return "network"
}
