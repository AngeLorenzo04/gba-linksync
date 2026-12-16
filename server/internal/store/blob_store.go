package store

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

type BlobStore interface {
	Put(key string, data []byte) error
	Get(key string) ([]byte, error)
}

// LocalBlobStore writes blobs atomically (write temp + rename) under a base directory.
type LocalBlobStore struct {
	baseDir string
}

func NewLocalBlobStore(baseDir string) (*LocalBlobStore, error) {
	if err := os.MkdirAll(baseDir, 0o750); err != nil {
		return nil, fmt.Errorf("create blob dir: %w", err)
	}
	return &LocalBlobStore{baseDir: baseDir}, nil
}

func (b *LocalBlobStore) resolve(key string) (string, error) {
	clean := filepath.Clean(key)
	if strings.HasPrefix(clean, "..") || filepath.IsAbs(clean) {
		return "", fmt.Errorf("invalid blob key: %q", key)
	}
	return filepath.Join(b.baseDir, clean), nil
}

func (b *LocalBlobStore) Put(key string, data []byte) error {
	full, err := b.resolve(key)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(full), 0o750); err != nil {
		return err
	}
	tmp := full + ".tmp"
	if err := os.WriteFile(tmp, data, 0o640); err != nil {
		return err
	}
	return os.Rename(tmp, full)
}

func (b *LocalBlobStore) Get(key string) ([]byte, error) {
	full, err := b.resolve(key)
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(full)
	if os.IsNotExist(err) {
		return nil, ErrNotFound
	}
	return data, err
}
