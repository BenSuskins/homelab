// Package upstream sends requests built by trusted addons. Neither the destination
// nor the outbound headers are inherited from the incoming request.
package upstream

import (
	"io"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strconv"
	"strings"
	"time"
)

var Transport = &http.Transport{ResponseHeaderTimeout: 15 * time.Second, IdleConnTimeout: time.Minute}

type Request struct {
	Origin, Path string
	Query        url.Values
	Headers      http.Header
	Body         string
	WebSocket    bool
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

func (outbound Request) Send(response http.ResponseWriter, request *http.Request, transport http.RoundTripper) {
	destination, err := url.Parse(outbound.Origin)
	if err != nil || outbound.Path == "" {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	destination.Path = outbound.Path
	destination.RawQuery = outbound.Query.Encode()
	proxy := httputil.ReverseProxy{
		Transport: transport,
		Rewrite: func(proxy *httputil.ProxyRequest) {
			target := proxy.Out
			target.URL = destination
			target.Host = destination.Host
			target.Header = make(http.Header)
			target.Header.Set("Accept", "application/json")
			for name, values := range outbound.Headers {
				target.Header[name] = values
			}
			target.Trailer = nil
			target.TransferEncoding = nil
			target.Body = http.NoBody
			target.ContentLength = int64(len(outbound.Body))
			if outbound.Body != "" {
				target.Body = io.NopCloser(strings.NewReader(outbound.Body))
			}
			if outbound.WebSocket {
				for _, name := range []string{"Upgrade", "Connection", "Sec-Websocket-Key", "Sec-Websocket-Version"} {
					target.Header[name] = request.Header.Values(name)
				}
			}
		},
		ModifyResponse: outbound.sanitize,
		ErrorHandler:   func(writer http.ResponseWriter, _ *http.Request, _ error) { writer.WriteHeader(http.StatusBadGateway) },
	}
	proxy.ServeHTTP(response, request)
}

func (outbound Request) sanitize(result *http.Response) error {
	if outbound.WebSocket && result.StatusCode == http.StatusSwitchingProtocols {
		return nil
	}
	clean := make(http.Header)
	clean.Set("Content-Type", result.Header.Get("Content-Type"))
	if outbound.Response != nil {
		outbound.Response(result, clean)
	}
	result.Header = clean
	result.Trailer = nil
	if result.StatusCode >= 300 && result.StatusCode < 400 {
		result.StatusCode = http.StatusBadGateway
	}
	return nil
}
