package logs

import (
	"encoding/json"
	"maps"
	"slices"
	"strings"
	"time"
	"unicode"
)

// Shape is how a line was written. Containers print what they like, so it is read off the line.
type Shape string

const (
	JSON   Shape = "JSON"
	Logfmt Shape = "logfmt"
	Plain  Shape = "Plain"
)

type Field struct{ Key, Value string }

// Record is a line taken apart. A wrong guess costs presentation and never information,
// because the raw line is kept beside it.
type Record struct {
	Shape Shape
	Level Level
	// Declared means that the line named its level. Otherwise the words in it suggested one.
	Declared bool
	// Timestamp is the time that the container wrote. It is zero without one.
	Timestamp time.Time
	Message   string
	Fields    []Field
}

// The keys that become part of the record, so that they aren't shown twice.
var (
	levelKeys     = []string{"level", "lvl", "loglevel", "severity", "severitytext"}
	messageKeys   = []string{"msg", "message", "event", "error", "err", "detail"}
	timestampKeys = []string{"ts", "t", "time", "timestamp", "@timestamp", "date"}
)

// Parse takes a line apart. The collection time settles the time zone of a timestamp without one.
func Parse(line string, collected time.Time) Record {
	line = strings.TrimSpace(line)
	if fields := jsonFields(line); len(fields) > 0 {
		return structured(JSON, fields, line, collected)
	}
	if fields := logfmtFields(line); len(fields) > 0 {
		return structured(Logfmt, fields, line, collected)
	}
	return plain(line, collected)
}

func structured(shape Shape, fields []Field, line string, collected time.Time) Record {
	take := func(keys []string) string {
		for _, key := range keys {
			index := slices.IndexFunc(fields, func(field Field) bool { return strings.EqualFold(field.Key, key) })
			if index >= 0 {
				value := fields[index].Value
				fields = slices.Delete(fields, index, index+1)
				return value
			}
		}
		return ""
	}
	record := Record{Shape: shape, Level: declaredLevel(take(levelKeys)), Message: take(messageKeys)}
	record.Timestamp = parseTime(take(timestampKeys), collected)
	record.Fields = fields
	if record.Message == "" {
		record.Message = line
	}
	record.Declared = record.Level != ""
	if !record.Declared {
		record.Level = guessLevel(record.Message)
	}
	return record
}

// jsonFields sorts the keys, because JSON gives them no order worth keeping.
func jsonFields(line string) []Field {
	if !strings.HasPrefix(line, "{") {
		return nil
	}
	decoder := json.NewDecoder(strings.NewReader(line))
	decoder.UseNumber()
	var object map[string]any
	if decoder.Decode(&object) != nil || decoder.More() {
		return nil
	}
	fields := make([]Field, 0, len(object))
	for _, key := range slices.Sorted(maps.Keys(object)) {
		fields = append(fields, Field{key, text(object[key])})
	}
	return fields
}

func text(value any) string {
	switch value := value.(type) {
	case string:
		return value
	case json.Number:
		return value.String()
	case bool:
		if value {
			return "true"
		}
		return "false"
	case []any:
		parts := make([]string, 0, len(value))
		for _, item := range value {
			parts = append(parts, text(item))
		}
		return "[" + strings.Join(parts, ", ") + "]"
	case map[string]any:
		parts := make([]string, 0, len(value))
		for _, key := range slices.Sorted(maps.Keys(value)) {
			parts = append(parts, key+": "+text(value[key]))
		}
		return "{" + strings.Join(parts, ", ") + "}"
	default:
		return "null"
	}
}

// logfmtFields needs two pairs and a line that opens with one. A sentence that mentions
// mode=fast twice is still a sentence.
func logfmtFields(line string) []Field {
	first, _, _ := strings.Cut(line, " ")
	key, _, paired := strings.Cut(first, "=")
	if !paired || !plausibleKey(key) {
		return nil
	}
	var fields []Field
	for rest := line; rest != ""; {
		rest = strings.TrimLeft(rest, " ")
		end := strings.IndexAny(rest, "= ")
		if end < 0 {
			break
		}
		if rest[end] == ' ' || !plausibleKey(rest[:end]) {
			// A bare word between pairs. The raw line still has it.
			_, rest, _ = strings.Cut(rest, " ")
			continue
		}
		field := Field{Key: rest[:end]}
		field.Value, rest = logfmtValue(rest[end+1:])
		fields = append(fields, field)
	}
	if len(fields) < 2 {
		return nil
	}
	return fields
}

const longestKey = 48

// plausibleKey keeps a progress bar such as |===> 87% <===| from reading as pairs.
func plausibleKey(key string) bool {
	for index, letter := range key {
		if unicode.IsLetter(letter) || letter == '_' || letter == '@' {
			continue
		}
		if index == 0 || !unicode.IsNumber(letter) && letter != '.' && letter != '-' {
			return false
		}
	}
	return key != "" && len(key) <= longestKey
}

func logfmtValue(rest string) (value, remainder string) {
	if !strings.HasPrefix(rest, `"`) {
		value, remainder, _ = strings.Cut(rest, " ")
		return value, remainder
	}
	var found strings.Builder
	escaped := false
	for index, letter := range rest[1:] {
		switch {
		case escaped:
			escaped = false
			if special, known := map[rune]rune{'n': '\n', 't': '\t', 'r': '\r'}[letter]; known {
				letter = special
			}
			found.WriteRune(letter)
		case letter == '\\':
			escaped = true
		case letter == '"':
			return found.String(), rest[index+2:]
		default:
			found.WriteRune(letter)
		}
	}
	return found.String(), ""
}

// plain lifts a leading timestamp and level off a line with no other structure.
func plain(line string, collected time.Time) Record {
	record := Record{Shape: Plain}
	rest := line
	record.Timestamp, rest = leadingTime(rest, collected)
	record.Level, rest = leadingLevel(rest)
	record.Declared = record.Level != ""
	if !record.Declared {
		record.Level = guessLevel(line)
	}
	record.Message = strings.TrimSpace(rest)
	if record.Message == "" {
		record.Message = line
	}
	return record
}

func leadingTime(line string, collected time.Time) (time.Time, string) {
	words := strings.SplitN(line, " ", 3)
	// Two words first, so that a date with a time wins over the date alone.
	for count := min(len(words), 2); count > 0; count-- {
		stamp := strings.Join(words[:count], " ")
		if found := parseTime(stamp, collected); !found.IsZero() {
			return found, line[len(stamp):]
		}
	}
	return time.Time{}, line
}

// leadingLevel takes [info], [ERROR] or INFO: off the front.
func leadingLevel(line string) (Level, string) {
	head := strings.TrimLeft(line, " ")
	if inside, rest, closed := strings.Cut(strings.TrimPrefix(head, "["), "]"); closed && strings.HasPrefix(head, "[") {
		if level := declaredLevel(inside); level != "" {
			return level, rest
		}
	}
	word, rest, _ := strings.Cut(head, " ")
	if name, ends := strings.CutSuffix(word, ":"); ends {
		if level := declaredLevel(name); level != "" {
			return level, rest
		}
	}
	return "", line
}
