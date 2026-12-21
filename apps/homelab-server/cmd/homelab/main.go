package main

import (
	"context"
	"flag"
	"log"
	"net/http"
	"os"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/gateway"
)

func main() {
	file := flag.String("config", "config.yml", "configuration path")
	check := flag.Bool("check", false, "validate configuration and secret references")
	flag.Parse()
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
	httpServer := http.Server{Addr: ":8080", Handler: handler,
		ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 20 * time.Second, WriteTimeout: 45 * time.Second, IdleTimeout: 90 * time.Second}
	log.Fatal(httpServer.ListenAndServe())
}

func loadConfig(path string) (gateway.Config, error) {
	registry, err := addons.Builtins()
	if err != nil {
		return gateway.Config{}, err
	}
	if inline := os.Getenv("HOMELAB_CONFIG_YAML"); inline != "" {
		return gateway.Load([]byte(inline), registry)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return gateway.Config{}, err
	}
	return gateway.Load(data, registry)
}
