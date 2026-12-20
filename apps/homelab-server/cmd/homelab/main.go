package main

import (
	"context"
	"flag"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/gateway"
	"log"
	"net/http"
	"os"
	"time"
)

func main() {
	file := flag.String("config", "config.yml", "configuration path")
	check := flag.Bool("check", false, "validate configuration and secret references")
	flag.Parse()
	data := []byte(os.Getenv("HOMELAB_CONFIG_YAML"))
	if len(data) == 0 {
		var err error
		data, err = os.ReadFile(*file)
		if err != nil {
			log.Fatal(err)
		}
	}
	c, err := gateway.Load(data)
	if err != nil {
		log.Fatal(err)
	}
	if *check {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	h, err := gateway.New(ctx, c)
	if err != nil {
		log.Fatal(err)
	}
	srv := http.Server{Addr: ":8080", Handler: h, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 20 * time.Second, WriteTimeout: 45 * time.Second, IdleTimeout: 90 * time.Second}
	log.Fatal(srv.ListenAndServe())
}
