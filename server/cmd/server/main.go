package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/gba-linksync/server/internal/api"
	"github.com/gba-linksync/server/internal/store"
)

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func main() {
	ctx := context.Background()
	port := envOr("PORT", "8080")
	dbURL := os.Getenv("DATABASE_URL")
	jwtSecret := envOr("JWT_SECRET", "dev-change-me-in-production-32bytes!")
	blobDir := envOr("BLOB_DIR", "./data/blobs")
	publicURL := envOr("PUBLIC_SERVER_URL", "http://localhost:"+port)

	blobs, err := store.NewLocalBlobStore(blobDir)
	if err != nil {
		log.Fatalf("init blob store: %v", err)
	}

	var st store.Store
	if dbURL != "" {
		pg, err := store.NewPostgresStore(ctx, dbURL)
		if err != nil {
			log.Fatalf("init postgres store: %v", err)
		}
		defer pg.Close()
		st = pg
		log.Println("connected to PostgreSQL and applied migrations")
	} else {
		log.Println("WARNING: DATABASE_URL not set, running with in-memory store")
		st = store.NewMemoryStore()
	}

	srv := api.NewServer(st, blobs, jwtSecret, publicURL)
	httpServer := &http.Server{
		Addr:              ":" + port,
		Handler:           srv.Routes(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	go func() {
		log.Printf("GBA LinkSync server listening on :%s", port)
		if err := httpServer.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("http server error: %v", err)
		}
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = httpServer.Shutdown(shutdownCtx)
	log.Println("server stopped cleanly")
}
