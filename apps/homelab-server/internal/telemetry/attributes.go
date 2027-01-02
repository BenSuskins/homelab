package telemetry

import "go.opentelemetry.io/otel/attribute"

// These follow the OpenTelemetry semantic conventions where there is one.
const (
	keyMethod     = attribute.Key("http.request.method")
	keyRoute      = attribute.Key("http.route")
	keyStatus     = attribute.Key("http.response.status_code")
	keyErrorType  = attribute.Key("error.type")
	keyOperation  = attribute.Key("db.operation.name")
	keyDependency = attribute.Key("dependency")
	keyWorker     = attribute.Key("worker")
	keyDatabase   = attribute.Key("db.system.name")
	keyOutcome    = attribute.Key("outcome")
	keyLevel      = attribute.Key("level")
)

// metricLabels each have a small, known set of values.
var metricLabels = map[attribute.Key]bool{
	keyMethod:     true,
	keyRoute:      true,
	keyStatus:     true,
	keyErrorType:  true,
	keyOperation:  true,
	keyDependency: true,
	keyWorker:     true,
	keyOutcome:    true,
	keyLevel:      true,
	"status":      true, // Whether a database connection is idle or in use.
}

// spanAttributes are the only ones that leave the process. Instrumentation libraries also
// record addresses, URLs and user agents, which can hold personal data or keys.
var spanAttributes = map[attribute.Key]bool{
	keyMethod:                 true,
	keyRoute:                  true,
	keyStatus:                 true,
	keyErrorType:              true,
	keyOperation:              true,
	keyDependency:             true,
	keyWorker:                 true,
	keyOutcome:                true,
	keyDatabase:               true,
	"db.query.text":           true, // The SQL in the code. Its arguments are never recorded.
	"http.request.body.size":  true,
	"http.response.body.size": true,
	"exception.type":          true,
	"exception.message":       true, // Scrubbed like any other text.
}
