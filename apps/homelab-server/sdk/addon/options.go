package addon

import (
	"fmt"
	"time"
)

// Option validates a YAML value and returns its public representation.
type (
	Option  func(any) (any, bool)
	Options map[string]Option
)

func (options Options) Parse(values map[string]any) (map[string]any, error) {
	if len(values) == 0 {
		return nil, nil
	}
	parsed := make(map[string]any, len(values))
	for name, raw := range values {
		parse := options[name]
		if parse == nil {
			return nil, fmt.Errorf("unsupported option %q", name)
		}
		value, valid := parse(raw)
		if !valid {
			return nil, fmt.Errorf("invalid value for option %q", name)
		}
		parsed[name] = value
	}
	return parsed, nil
}

func Limit(raw any) (any, bool) {
	value, ok := raw.(int)
	return value, ok && value > 0 && value <= 100
}

func Boolean(raw any) (any, bool) {
	value, ok := raw.(bool)
	return value, ok
}

func RefreshInterval(raw any) (any, bool) {
	text, _ := raw.(string)
	duration, err := time.ParseDuration(text)
	return int(duration.Seconds()), err == nil && duration >= 10*time.Second && duration <= time.Hour
}
