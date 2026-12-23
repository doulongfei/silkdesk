package main

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"errors"
	"os"
	"path/filepath"

	"github.com/caddyserver/caddy/v2"
	"github.com/caddyserver/certmagic"
)

// A single immutable storage namespace per helper process. Keys never enter
// Caddy JSON, the environment, process arguments or a Caddy autosave.
type sealedStore struct {
	*certmagic.FileStorage
	box cipher.AEAD
}
type storageModule struct{}

func (storageModule) CaddyModule() caddy.ModuleInfo {
	return caddy.ModuleInfo{ID: "caddy.storage.tailremote", New: func() caddy.Module { return new(storageModule) }}
}

var vault *sealedStore

func (storageModule) CertMagicStorage() (certmagic.Storage, error) { return vault, nil }

func openStore(dir string, key []byte) (*sealedStore, error) {
	return accessStore(dir, key, true)
}
func accessStore(dir string, key []byte, create bool) (*sealedStore, error) {
	dir = filepath.Clean(dir)
	if !filepath.IsAbs(dir) || filepath.Clean(dir) == "/" || len(key) != 32 {
		return nil, os.ErrInvalid
	}
	if create {
		if err := os.MkdirAll(dir, 0700); err != nil {
			return nil, err
		}
	}
	fi, err := os.Lstat(dir)
	if !(errors.Is(err, os.ErrNotExist) && !create) && (err != nil || !fi.IsDir() || fi.Mode().Perm()&0077 != 0) {
		return nil, os.ErrPermission
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	box, err := cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return nil, err
	}
	return &sealedStore{&certmagic.FileStorage{Path: dir}, box}, nil
}

func (s *sealedStore) Store(ctx context.Context, k string, v []byte) error {
	return s.FileStorage.Store(ctx, k, s.box.Seal(nil, nil, v, []byte(k)))
}
func (s *sealedStore) Load(ctx context.Context, k string) ([]byte, error) {
	v, err := s.FileStorage.Load(ctx, k)
	if err != nil {
		return nil, err
	}
	return s.box.Open(nil, nil, v, []byte(k))
}
