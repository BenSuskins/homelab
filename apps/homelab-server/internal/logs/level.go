package logs

import "strings"

// Level is how loud a line is. There are only four, because the point is to find the loud ones.
type Level string

const (
	Error   Level = "error"
	Warning Level = "warning"
	Info    Level = "info"
	Debug   Level = "debug"
)

// Levels are loudest first.
var Levels = []Level{Error, Warning, Info, Debug}

var levelWords = map[string]Level{
	"error": Error, "err": Error, "eror": Error, "fatal": Error, "critical": Error, "crit": Error, "panic": Error,
	"alert": Error, "emerg": Error, "emergency": Error, "severe": Error,
	"warn": Warning, "warning": Warning, "wrn": Warning,
	"info": Info, "information": Info, "inf": Info, "notice": Info, "log": Info,
	"debug": Debug, "dbg": Debug, "trace": Debug, "verbose": Debug, "fine": Debug,
}

// declaredLevel is empty when the word isn't a level.
func declaredLevel(word string) Level {
	return levelWords[strings.ToLower(strings.Trim(word, "\"[] \t"))]
}

// guessLength covers only the start, because a line that mentions "error" in a URL isn't an error.
const guessLength = 90

func guessLevel(line string) Level {
	letters := []rune(line)
	head := strings.ToLower(string(letters[:min(len(letters), guessLength)]))
	for _, guess := range []struct {
		level Level
		words []string
	}{
		{Error, []string{"error", "fatal", "panic", " err "}},
		{Warning, []string{"warn"}},
		{Debug, []string{"debug", "trace"}},
	} {
		for _, word := range guess.words {
			if strings.Contains(head, word) {
				return guess.level
			}
		}
	}
	return Info
}
