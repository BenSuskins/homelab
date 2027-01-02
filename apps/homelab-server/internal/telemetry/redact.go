package telemetry

import (
	"fmt"
	"log/slog"
	"net/netip"
	"net/url"
	"regexp"
	"strings"
	"unicode"
)

const hidden = "[redacted]"

// sensitiveWords hide a log value when any word of its key is listed, so that user_email and
// userEmail are both hidden. Numbers and booleans under these keys are counts and flags.
var sensitiveWords = wordSet(
	"authorization bearer cookie credential credentials jwt password passwd secret token apikey " +
		"address birthday city email forename fullname lat latitude location lon longitude mail name person " +
		"member phone player postcode surname user username " +
		"body description query text title",
)

// scrubbers hide personal data and keys inside text, mostly in error messages. Order matters:
// a URL goes first, because it can hold any of the others.
var scrubbers = []struct {
	pattern *regexp.Regexp
	replace func(string) string
}{
	{regexp.MustCompile(`(?i)\b[a-z][a-z0-9+.-]*://[^\s"'<>]+`), scrubURL},
	{regexp.MustCompile(`(?i)\b(bearer|basic)\s+[\w.~+/=-]+`), hide},
	{regexp.MustCompile(`\beyJ[\w-]+\.[\w-]+\.[\w-]*`), hide},
	{
		regexp.MustCompile(
			`(?i)\b[\w-]*(token|secret|password|passwd|api_?key|signature)["']?\s*[=:]\s*["']?[^\s"',;&]+`,
		),
		hide,
	},
	{regexp.MustCompile(`[\w.%+-]+@[\w-]+(\.[\w-]+)+`), hide},
	{regexp.MustCompile(`-?\b\d{1,3}\.\d{3,}\s*,\s*-?\d{1,3}\.\d{3,}\b`), hide},
	{regexp.MustCompile(`\+\d[\d ()-]{8,16}\d\b|\b0\d{9,10}\b`), hide},
	{regexp.MustCompile(`\b\d{1,3}(\.\d{1,3}){3}\b|[0-9a-fA-F]{0,4}(:[0-9a-fA-F]{0,4}){2,7}`), scrubAddress},
}

// Scrub hides URLs, credentials, email addresses, phone numbers, coordinates and public
// network addresses in text. It cannot recognise a name, so never put one in an error.
func Scrub(text string) string {
	for _, scrubber := range scrubbers {
		text = scrubber.pattern.ReplaceAllStringFunc(text, scrubber.replace)
	}
	return text
}

func hide(string) string { return hidden }

// scrubURL keeps the host, which says what failed. Paths and queries hold keys and identifiers.
func scrubURL(text string) string {
	parsed, err := url.Parse(text)
	if err != nil || parsed.Host == "" {
		return hidden
	}
	return parsed.Scheme + "://" + parsed.Host + "/" + hidden
}

// scrubAddress keeps addresses on the home network, which identify a server and not a person.
func scrubAddress(text string) string {
	address, err := netip.ParseAddr(text)
	if err != nil || address.IsPrivate() || address.IsLoopback() || address.IsUnspecified() {
		return text
	}
	return hidden
}

// redact is a slog.HandlerOptions.ReplaceAttr. It logs scalars, errors and lists of text. Any
// other value becomes the name of its type, because a struct can hold anything.
func redact(_ []string, attribute slog.Attr) slog.Attr {
	kind := attribute.Value.Kind()
	if kind != slog.KindString && kind != slog.KindAny && kind != slog.KindFloat64 {
		return attribute
	}
	if sensitive(attribute.Key) {
		return slog.String(attribute.Key, hidden)
	}
	if kind == slog.KindFloat64 {
		return attribute
	}
	return slog.Any(attribute.Key, redactAny(attribute.Value.Any()))
}

func redactAny(value any) any {
	switch value := value.(type) {
	case nil:
		return nil
	case string:
		return Scrub(value)
	case error:
		return Scrub(value.Error())
	case fmt.Stringer:
		return Scrub(value.String())
	case []string:
		scrubbed := make([]string, len(value))
		for index, text := range value {
			scrubbed[index] = Scrub(text)
		}
		return scrubbed
	default:
		return fmt.Sprintf("%T", value)
	}
}

func sensitive(key string) bool {
	word := strings.Builder{}
	for _, letter := range key {
		if !unicode.IsLetter(letter) || unicode.IsUpper(letter) {
			if sensitiveWords[word.String()] {
				return true
			}
			word.Reset()
		}
		if unicode.IsLetter(letter) {
			word.WriteRune(unicode.ToLower(letter))
		}
	}
	return sensitiveWords[word.String()]
}

func wordSet(words string) map[string]bool {
	set := map[string]bool{}
	for word := range strings.FieldsSeq(words) {
		set[word] = true
	}
	return set
}
