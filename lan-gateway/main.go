// One private gateway per application. Stdin EOF releases the listeners.
package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"io"
	"os"
	"syscall"

	"github.com/caddyserver/caddy/v2"
	_ "github.com/caddyserver/caddy/v2/modules/caddypki"
	_ "github.com/caddyserver/caddy/v2/modules/caddytls"
	"github.com/doulongfei/tailremote/lan-gateway/internal/control"
)

func init() { caddy.RegisterModule(storageModule{}); caddy.RegisterModule(ingress{}) }
func publicRoot() (*x509.Certificate, error) {
	data, err := vault.Load(context.Background(), "pki/authorities/local/root.crt")
	if err != nil {
		return nil, err
	}
	b, _ := pem.Decode(data)
	if b == nil {
		return nil, errors.New("root")
	}
	return x509.ParseCertificate(b.Bytes)
}

// Check again before each reload. Never ask Caddy to provision a
// replacement when part of a previously verified identity goes missing.
func verifyStore(pin []byte) string {
	// Never let PKI regenerate a missing root under an existing identity.
	hasCert := vault.Exists(context.Background(), "pki/authorities/local/root.crt")
	hasKey := vault.Exists(context.Background(), "pki/authorities/local/root.key")
	if hasCert != hasKey {
		return "incomplete-root"
	}
	if len(pin) > 0 {
		old, e := publicRoot()
		if e != nil {
			return "missing-root"
		}
		digest := sha256.Sum256(old.Raw)
		if !bytes.Equal(digest[:], pin) {
			return "changed-root"
		}
	}

	return ""
}

func serve(in io.Reader, out io.Writer) string {
	r := bufio.NewReaderSize(in, 65536)
	var c config
	if control.Read(r, &c) != nil {
		return "configuration"
	}
	if _, _, err := c.prepare(); err != nil {
		return "addresses"
	}
	var err error
	vault, err = openStore(c.Directory, c.Key)
	if err != nil {
		return "storage"
	}
	defer caddy.Stop()
	service := supervisor{initial: c}
	next := control.Listeners{CIDRs: c.CIDRs, Hostname: c.Hostname, Port: c.Port}
	for {
		status := service.apply(next)
		if status.Error != "" {
			return status.Error
		}
		if control.Send(out, status) != nil {
			return "pipe"
		}
		next = control.Listeners{}
		if err := control.Read(r, &next); err != nil {
			if errors.Is(err, io.EOF) {
				return ""
			}
			return "configuration"
		}
	}
}
func main() {
	if len(os.Args) == 2 && os.Args[1] == "--credential" {
		if !credential(os.Stdin, os.Stdout) {
			os.Exit(2)
		}
		return
	}
	syscall.Umask(0077)
	if reason := serve(os.Stdin, os.Stdout); reason != "" {
		_ = control.Send(os.Stdout, control.Status{Error: reason})
		os.Exit(1)
	}
}
