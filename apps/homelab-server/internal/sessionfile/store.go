package sessionfile

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"log/slog"
	"os"
	"path/filepath"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
)

type Store struct {
	dir     string
	seal    cipher.AEAD
	Records []session.Record
}

func (store *Store) Delete(key string) error {
	if store.dir == "" {
		return nil
	}
	err := os.Remove(filepath.Join(store.dir, key+".session"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

func (store *Store) Open(dir, secret, issuer, clientID, origin string) error {
	if dir == "" {
		return nil
	}
	store.dir = dir
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	key, err := hkdf.Key(
		sha256.New,
		[]byte(secret),
		nil,
		"homelab sessions v1 "+issuer+" "+clientID+" "+origin,
		32,
	)
	if err != nil {
		return err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return err
	}
	store.seal, err = cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return err
	}
	files, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	return store.loadRecords(dir, files)
}

func (store *Store) loadRecords(dir string, files []os.DirEntry) error {
	for _, entry := range files {
		if filepath.Ext(entry.Name()) != ".session" {
			continue
		}
		ciphertext, err := os.ReadFile(filepath.Join(dir, entry.Name()))
		if err != nil {
			return err
		}
		if len(ciphertext) < store.seal.Overhead() {
			continue
		}
		payload, err := store.seal.Open(nil, nil, ciphertext, []byte(entry.Name()))
		var record session.Record
		if err != nil || json.Unmarshal(payload, &record) != nil || record.App+".session" != entry.Name() ||
			record.Widget == "" ||
			record.Subject == "" {
			continue
		}
		store.Records = append(store.Records, record)
	}
	return nil
}

func (store *Store) Save(record session.Record) error {
	if store.dir == "" {
		return nil
	}
	payload, err := json.Marshal(record)
	if err != nil {
		return err
	}
	name := record.App + ".session"
	data := store.seal.Seal(nil, nil, payload, []byte(name))
	file, err := os.CreateTemp(store.dir, ".pending-")
	if err != nil {
		return err
	}
	defer func() {
		if err := os.Remove(file.Name()); err != nil && !errors.Is(err, os.ErrNotExist) {
			slog.Warn("temporary session file cleanup failed")
		}
	}()
	if _, err = file.Write(data); err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(file.Name(), filepath.Join(store.dir, name))
}
