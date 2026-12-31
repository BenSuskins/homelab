package httpapi

import (
	"net/http"
	"strconv"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

const (
	widgetRows    = 4
	widgetRefresh = 15 * time.Minute
	// widgetAlarm is the refresh while a service is down.
	widgetAlarm = 5 * time.Minute
	// widgetLife outlasts the refresh, because iOS is often late.
	widgetLife = 30 * time.Minute
	lastKnown  = "Last known"
)

// widget leaves out the hosts, whose history is too much work for something this small.
func widget(products *health.Products) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		monitor := products.Monitor()
		if monitor == nil {
			write(response, http.StatusNotFound, screen.Failure{Message: "This server does not offer health readings."})
			return
		}
		now := time.Now()
		services, err := health.ReadServices(request.Context(), monitor)
		if err != nil {
			write(response, http.StatusBadGateway, screen.Failure{Message: monitor.Name() + " is unavailable."})
			return
		}
		write(response, http.StatusOK, presentWidget(services, now))
	}
}

func presentWidget(services health.Services, now time.Time) screen.Widget {
	refresh := widgetRefresh
	if health.Down(services.List) > 0 {
		refresh = widgetAlarm
	}
	return screen.Widget{
		Updated: now.Unix(), Expires: now.Add(widgetLife).Unix(), Refresh: int(refresh.Seconds()),
		Now: servicesFace(services, false), Expired: servicesFace(services, true),
	}
}

func servicesFace(services health.Services, expired bool) screen.Face {
	total, down := len(services.List), health.Down(services.List)
	face := screen.Face{
		Tone: positive, Small: screen.SmallFace{Heading: "Services"}, Wide: screen.WideFace{Heading: "Service health"},
		Lock: screen.LockFace{Symbol: "checkmark.circle", Short: "UP", Heading: "Services"},
	}
	if total == 0 {
		return withoutReading(face, services.Problem)
	}
	count, detail := fraction(total-down, total), "all up"
	face.Lock.Inline = strconv.Itoa(total) + " services up"
	if down > 0 {
		detail = strconv.Itoa(down) + " down"
		face.Tone, face.Lock.Symbol, face.Lock.Short = negative, "exclamationmark.triangle.fill", "DOWN"
		face.Lock.Inline = strconv.Itoa(down) + " of " + strconv.Itoa(total) + " down"
	}
	if expired {
		detail = lastKnown
		face.Tone, face.Lock.Symbol, face.Lock.Short = unknown, "questionmark.circle", "OLD"
		face.Lock.Inline = lastKnown + " · " + count
	}
	face.Lock.Title = face.Lock.Inline
	face.Small.Value, face.Small.Detail = count, detail
	face.Wide.Value, face.Wide.Detail = count, detail
	face.Wide.Rows = serviceRows(services.List, face.Tone)
	if first := firstDown(services.List); first != nil {
		face.Small.Footnote, face.Small.FootnoteTone = first.Name, face.Tone
		face.Lock.Detail = first.Name + " · " + first.Host
	}
	return face
}

func withoutReading(face screen.Face, problem string) screen.Face {
	const missing = "No reading"
	face.Tone, face.Lock.Symbol, face.Lock.Short = unknown, "questionmark.circle", "NONE"
	face.Small.Title, face.Small.Detail = missing, problem
	face.Wide.Rows, face.Wide.Empty = []screen.WidgetRow{}, missing+". "+problem
	face.Lock.Title, face.Lock.Detail, face.Lock.Inline = missing, problem, "Services · no reading"
	return face
}

func firstDown(services []health.Service) *health.Service {
	for index := range services {
		if !services[index].Up {
			return &services[index]
		}
	}
	return nil
}

// serviceRows lists what is down. When nothing is, it counts the services on each host.
func serviceRows(services []health.Service, tone string) []screen.WidgetRow {
	var down, hosts []screen.WidgetRow
	counts := map[string]int{}
	for _, service := range services {
		if !service.Up {
			down = append(down, screen.WidgetRow{Title: service.Name, Detail: service.Host, Tone: tone})
		}
		if counts[service.Host] == 0 {
			hosts = append(hosts, screen.WidgetRow{Title: service.Host, Tone: tone})
		}
		counts[service.Host]++
	}
	for index := range hosts {
		hosts[index].Detail = strconv.Itoa(counts[hosts[index].Title])
	}
	if len(down) > 0 {
		hosts = down
	}
	return hosts[:min(widgetRows, len(hosts))]
}
