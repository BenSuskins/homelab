package health

import "testing"

func TestSeverityStartsAtTheThreshold(test *testing.T) {
	for _, example := range []struct {
		kind  Kind
		value float64
		want  Severity
	}{
		{CPU, 0.74, Nominal},
		{CPU, 0.75, Warning},
		{CPU, 0.9, Critical},
		{Memory, 0.79, Nominal},
		{Memory, 0.8, Warning},
		{Disk, 0.9, Critical},
		{Load, 3.9, Nominal},
		{Load, 4, Warning},
		{Load, 8, Critical},
	} {
		if got := example.kind.Severity(example.value); got != example.want {
			test.Errorf("%s at %v is %d", example.kind, example.value, got)
		}
	}
}
