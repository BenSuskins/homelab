package main

import (
	"context"
	"errors"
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
	"github.com/go-chi/chi/v5"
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
	background := context.Background()
	ctx, cancel := context.WithTimeout(background, 15*time.Second)
	handler, err := gateway.New(ctx, configuration)
	cancel()
	if err != nil {
		log.Fatal(err)
	}
	metricsListener, err := new(net.ListenConfig).Listen(background, "tcp", ":9090")
	if err != nil {
		slog.Error("metrics listener failed", "category", observability.Category(err))
		os.Exit(1)
	}
	metricsRouter := chi.NewRouter()
	metricsRouter.Handle("GET /metrics", observability.Default.Metrics())
	metricsServer := http.Server{Handler: metricsRouter, ReadHeaderTimeout: 5 * time.Second}
	go func() {
		if err := metricsServer.Serve(metricsListener); err != nil && !errors.Is(err, http.ErrServerClosed) {
			slog.Error("metrics server stopped", "category", observability.Category(err))
			os.Exit(1)
		}
	}()
	slog.Info("server started", "port", 8080, "metrics_port", 9090)
	httpServer := http.Server{
		Addr:              ":8080",
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       20 * time.Second,
		WriteTimeout:      45 * time.Second,
		IdleTimeout:       90 * time.Second,
	}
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
