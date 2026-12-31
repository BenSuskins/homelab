package health

import "sync/atomic"

// Products holds the monitor in use. Its addon adds it when it is mounted.
// Tests mount an addon again to swap its service while requests are running.
type Products struct{ monitor atomic.Pointer[Monitor] }

func (p *Products) UseMonitor(monitor Monitor) { p.monitor.Store(&monitor) }

// Monitor is nil when none is enabled.
func (p *Products) Monitor() Monitor {
	if monitor := p.monitor.Load(); monitor != nil {
		return *monitor
	}
	return nil
}
