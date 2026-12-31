package upstream

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

type named string

func (n named) RoundTrip(*http.Request) (*http.Response, error) {
	return &http.Response{Status: string(n), Body: http.NoBody}, nil
}

func TestOnlyPatientRequestsMayTakeLonger(test *testing.T) {
	paths := transport{usual: named("usual"), patient: named("patient")}
	request := httptest.NewRequest(http.MethodGet, "http://provider.test", nil)
	for want, request := range map[string]*http.Request{
		"usual": request, "patient": request.WithContext(Patiently(request.Context())),
	} {
		response, err := paths.RoundTrip(request)
		if err != nil {
			test.Fatal(err)
		}
		if err := response.Body.Close(); err != nil || response.Status != want {
			test.Errorf("%s request went the %s way: %v", want, response.Status, err)
		}
	}
}
