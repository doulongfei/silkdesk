package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"time"
)

const rootDir = "pki/authorities/local"
const rootCert = rootDir + "/root.crt"
const rootKey = rootDir + "/root.key"

type rootPair struct{ Cert, Key []byte }

func (p rootPair) validate(pin []byte) string {
	pair, err := tls.X509KeyPair(p.Cert, p.Key)
	if err != nil || len(pair.Certificate) != 1 {
		return "invalid-pair"
	}
	crt, err := x509.ParseCertificate(pair.Certificate[0])
	if err != nil || !crt.IsCA || crt.CheckSignatureFrom(crt) != nil {
		return "invalid-root"
	}
	hash := sha256.Sum256(crt.Raw)
	if len(pin) > 0 && !bytes.Equal(pin, hash[:]) {
		return "changed-root"
	}
	if time.Now().Before(crt.NotBefore) || !time.Now().Before(crt.NotAfter) {
		return "root-time"
	}
	return ""
}

// Only a newly allocated identity may ask Caddy to generate a new pair.
func (s *sealedStore) inspect(pin []byte) (rootPair, string) {
	var p rootPair
	for _, dir := range []string{"pki", "pki/authorities", rootDir} {
		fi, err := os.Lstat(s.Filename(dir))
		if errors.Is(err, os.ErrNotExist) {
			return p, "missing-root"
		}
		if err != nil || !fi.IsDir() {
			return p, "root-io"
		}
	}
	present := 0
	for _, k := range []string{rootCert, rootKey} {
		fi, err := os.Lstat(s.Filename(k))
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil || !fi.Mode().IsRegular() || fi.Size() > 65536 {
			return p, "root-io"
		}
		present++
	}
	if present == 0 {
		return p, "missing-root"
	}
	if present == 1 {
		return p, "incomplete-root"
	}
	var err error
	for k, dst := range map[string]*[]byte{rootCert: &p.Cert, rootKey: &p.Key} {
		*dst, err = s.Load(context.Background(), k)
		if err != nil {
			var ioErr *os.PathError
			if errors.As(err, &ioErr) {
				return p, "root-io"
			}
			return p, "root-decryption"
		}
	}
	return p, p.validate(pin)
}

// A single encrypted snapshot next to the identity directory survives loss
// of its PKI tree. Only a verified pair bound to the same pin may be used.
func (s *sealedStore) backupPath() string { return filepath.Clean(s.Path) + ".recovery" }
func aad(pin []byte) []byte               { return append([]byte("TailRemote CA backup v1\x00"), pin...) }
func (s *sealedStore) readBackup(pin []byte) (rootPair, string) {
	var p rootPair
	if len(pin) != sha256.Size {
		return p, "no-pin"
	}
	f, err := os.Lstat(s.backupPath())
	if errors.Is(err, os.ErrNotExist) {
		return p, "absent"
	}
	if err != nil || !f.Mode().IsRegular() || f.Mode().Perm()&0077 != 0 || f.Size() > 256*1024 {
		return p, "invalid"
	}
	data, err := os.ReadFile(s.backupPath())
	if err != nil {
		return p, "unreadable"
	}
	data, err = s.box.Open(nil, nil, data, aad(pin))
	if err != nil || json.Unmarshal(data, &p) != nil || p.validate(pin) != "" {
		return rootPair{}, "invalid"
	}
	return p, "ready"
}

func writeSealed(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".tailremote-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	_, err = file.Write(data)
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(file.Name(), path)
}

func (s *sealedStore) backup(pin []byte) string {
	if len(pin) != sha256.Size {
		return "no-pin"
	}
	if _, state := s.readBackup(pin); state == "ready" {
		return state
	}
	p, code := s.inspect(pin)
	if code != "" {
		return code
	}
	data, err := json.Marshal(p)
	if err != nil || writeSealed(s.backupPath(), s.box.Seal(nil, nil, data, aad(pin))) != nil {
		return "write-failed"
	}
	_, state := s.readBackup(pin)
	return state
}

func (s *sealedStore) restore(pin []byte) string {
	p, backup := s.readBackup(pin)
	if backup != "ready" {
		return "backup-" + backup
	}
	_, code := s.inspect(pin)
	switch code {
	case "":
		return ""
	case "missing-root", "incomplete-root", "root-decryption", "invalid-pair", "invalid-root":
	default:
		return code
	}
	// The parent is stopped during repair. Keep the snapshot intact even
	// across a crash between the two atomic writes, so retry is idempotent.
	for _, part := range []string{"pki", "pki/authorities", rootDir} {
		path := s.Filename(part)
		if err := os.Mkdir(path, 0700); err != nil && !errors.Is(err, os.ErrExist) {
			return "root-io"
		}
		if fi, err := os.Lstat(path); err != nil || !fi.IsDir() {
			return "root-io"
		}
	}
	for k, v := range map[string][]byte{rootCert: p.Cert, rootKey: p.Key} {
		if writeSealed(s.Filename(k), s.box.Seal(nil, nil, v, []byte(k))) != nil {
			return "root-io"
		}
	}
	_, code = s.inspect(pin)
	return code
}

// Local stdin only. No HTTP listener, paths, passphrases or key data in replies.
func vaultCommand(in io.Reader, out io.Writer) {
	var req struct {
		Directory, Action string
		Key, Pin          []byte
	}
	answer := map[string]string{"error": "configuration", "backup": "unknown"}
	defer func() { _ = json.NewEncoder(out).Encode(answer) }()
	if json.NewDecoder(io.LimitReader(in, 16384)).Decode(&req) != nil ||
		len(req.Pin) != sha256.Size || (req.Action != "verify" && req.Action != "restore") {
		return
	}
	s, err := accessStore(req.Directory, req.Key, false)
	if err != nil {
		answer["error"] = "storage"
		return
	}
	_, answer["backup"] = s.readBackup(req.Pin)
	if req.Action == "restore" {
		if answer["backup"] != "ready" {
			answer["error"] = "backup-" + answer["backup"]
			return
		}
		s, err = openStore(req.Directory, req.Key)
		if err != nil {
			answer["error"] = "storage"
			return
		}
		answer["error"] = s.restore(req.Pin)
		return
	}
	_, answer["error"] = s.inspect(req.Pin)
}
