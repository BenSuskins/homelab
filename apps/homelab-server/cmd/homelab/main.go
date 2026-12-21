package main

import (
	"context"
	"flag"
	"log"
	"log/slog"
	"net"
	"net/http"
	"os"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/gateway"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/observability"
)

func main() {
	file := flag.String("config", "config.yml", "configuration path")
	check := flag.Bool("check", false, "validate configuration and secret references")
	flag.Parse()
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	slog.SetDefault(logger)
	observability.Default = observability.New(logger)
	configuration, err := loadConfig(*file)
	if err != nil {
		log.Fatal(err)
	}
	if *check {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	handler, err := gateway.New(ctx, configuration)
	if err != nil {
		log.Fatal(err)
	}
	metricsListener, err := net.Listen("tcp", ":9090")
	if err != nil {
		slog.Error("metrics listener failed", "category", observability.Category(err))
		os.Exit(1)
	}
	metricsMux := http.NewServeMux()
	metricsMux.Handle("GET /metrics", observability.Default.Metrics())
	metricsServer := http.Server{Handler: metricsMux, ReadHeaderTimeout: 5 * time.Second}
	go func() {
		if err := metricsServer.Serve(metricsListener); err != nil && err != http.ErrServerClosed {
			slog.Error("metrics server stopped", "category", observability.Category(err))
			os.Exit(1)
		}
	}()
	slog.Info("server started", "port", 8080, "metrics_port", 9090)
	httpServer := http.Server{Addr: ":8080", Handler: handler,
		ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 20 * time.Second, WriteTimeout: 45 * time.Second, IdleTimeout: 90 * time.Second}
	log.Fatal(httpServer.ListenAndServe())
}

func loadConfig(path string) (gateway.Config, error) {
	if inline := os.Getenv("HOMELAB_CONFIG_YAML"); inline != "" {
		return gateway.Load([]byte(inline), addons.Builtins)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return gateway.Config{}, err
	}
	return gateway.Load(data, addons.Builtins)
}
