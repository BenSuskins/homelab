package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/gateway"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/telemetry"
)

// Docker kills a container 10 seconds after asking it to stop.
const shutdownTimeout = 7 * time.Second

func main() {
	file := flag.String("config", "config.yml", "configuration path")
	check := flag.Bool("check", false, "validate configuration and secret references")
	flag.Parse()
	if err := run(*file, *check); err != nil {
		slog.Error("server stopped", "error", err)
		os.Exit(1)
	}
}

func run(file string, check bool) (failure error) {
	configuration, err := loadConfig(file)
	if err != nil || check {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	// The name matches the container's, so that Grafana can go from a trace to its logs.
	observed, err := telemetry.Start(ctx, "homelab-server")
	if err != nil {
		return err
	}
	defer func() {
		timeout, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
		defer cancel()
		failure = errors.Join(failure, observed.Shutdown(timeout))
	}()
	starting, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	handler, err := gateway.New(starting, configuration)
	if err != nil {
		return err
	}
	return serve(ctx, handler)
}

func serve(ctx context.Context, handler http.Handler) error {
	server := http.Server{
		Addr:              ":8080",
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       20 * time.Second,
		WriteTimeout:      45 * time.Second,
		IdleTimeout:       90 * time.Second,
	}
	stopped := make(chan error, 1)
	go func() { stopped <- server.ListenAndServe() }()
	slog.InfoContext(ctx, "server started", "port", 8080)

	select {
	case err := <-stopped:
		return fmt.Errorf("serving: %w", err)
	case <-ctx.Done():
		slog.InfoContext(ctx, "server stopping")
	}
	timeout, cancel := context.WithTimeout(context.WithoutCancel(ctx), shutdownTimeout)
	defer cancel()
	return server.Shutdown(timeout)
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
