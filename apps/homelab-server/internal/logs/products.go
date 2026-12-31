package logs

import "sync/atomic"

// Products holds the log source in use. Its addon adds it when it is mounted.
// Tests mount an addon again to swap its service while requests are running.
type Products struct{ source atomic.Pointer[Source] }

func (p *Products) UseSource(source Source) { p.source.Store(&source) }

// Source is nil when none is enabled.
func (p *Products) Source() Source {
	if source := p.source.Load(); source != nil {
		return *source
	}
	return nil
}
