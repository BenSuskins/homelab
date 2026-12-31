// Package upstream sends requests built by trusted addons. Neither the destination
// nor the outbound headers are inherited from the incoming request.
package upstream

import (
	"context"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// Transport gives a provider 15 seconds to answer.
var Transport http.RoundTripper = transport{
	usual:   &http.Transport{ResponseHeaderTimeout: 15 * time.Second, IdleConnTimeout: time.Minute},
	patient: &http.Transport{IdleConnTimeout: time.Minute},
}

type transport struct{ usual, patient http.RoundTripper }

type patienceKey struct{}

// Patiently lets a provider take as long as the context allows. Give the context a deadline.
func Patiently(ctx context.Context) context.Context {
	return context.WithValue(ctx, patienceKey{}, true)
}

func (t transport) RoundTrip(request *http.Request) (*http.Response, error) {
	if request.Context().Value(patienceKey{}) != nil {
		return t.patient.RoundTrip(request)
	}
	return t.usual.RoundTrip(request)
}

type Request struct {
	Origin, Path string
	Query        url.Values
	Headers      http.Header
	Body         string
	Response     func(*http.Response, http.Header)
}

// NumericPath expands only unsigned decimal path components in an addon-owned template.
func NumericPath(request *http.Request, template string) string {
	parts := strings.Split(template, "/")
	for index, part := range parts {
		if !strings.HasPrefix(part, "{") {
			continue
		}
		number, err := strconv.ParseUint(request.PathValue(strings.Trim(part, "{}")), 10, 64)
		if err != nil {
			return ""
		}
		parts[index] = strconv.FormatUint(number, 10)
	}
	return strings.Join(parts, "/")
}

func Params(request *http.Request, names ...string) url.Values {
	input := request.URL.Query()
	result := url.Values{}
	for _, name := range names {
		if input.Has(name) {
			result.Set(name, input.Get(name))
		}
	}
	return result
}

// Send is for operations that stream the provider's response body as-is.
// Build a fresh request so app credentials and caller headers stay local.
func (outbound Request) Send(response http.ResponseWriter, request *http.Request, transport http.RoundTripper) {
	destination, err := url.Parse(outbound.Origin)
	if err != nil || outbound.Path == "" {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	destination.Path = outbound.Path
	destination.RawQuery = outbound.Query.Encode()
	target, err := http.NewRequestWithContext(
		request.Context(),
		request.Method,
		destination.String(),
		strings.NewReader(outbound.Body),
	)
	if err != nil {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	target.Header.Set("Accept", "application/json")
	for name, values := range outbound.Headers {
		target.Header[name] = values
	}
	result, err := transport.RoundTrip(target)
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	defer func() {
		if err := result.Body.Close(); err != nil {
			slog.Warn("upstream response close failed")
		}
	}()
	if result.StatusCode < 200 || result.StatusCode >= 300 && result.StatusCode < 400 {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	response.Header().Set("Content-Type", result.Header.Get("Content-Type"))
	if outbound.Response != nil {
		outbound.Response(result, response.Header())
	}
	response.WriteHeader(result.StatusCode)
	if _, err := io.Copy(response, result.Body); err != nil {
		slog.Warn("upstream response forwarding failed")
	}
}
