// TailRemote's private Caddy host. One config per process. stdin EOF is
// the lifetime lease. stdout carries only a public root or a fixed error code.
package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"regexp"
	"strconv"
	"syscall"
	"time"

	"github.com/caddyserver/caddy/v2"
	_ "github.com/caddyserver/caddy/v2/modules/caddypki"
	_ "github.com/caddyserver/caddy/v2/modules/caddytls"
)

func init() { caddy.RegisterModule(storageModule{}); caddy.RegisterModule(ingress{}) }

type object = map[string]any
type config struct {
	CIDRs             []string
	Hostname          string
	Port, Backend     uint16
	Secret, Directory string
	Key, Pin          []byte
}

var localName = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.local$`)

func (c config) prepare() (ingress, []byte, error) {
	g := ingress{port: c.Port, hostname: c.Hostname, networks: make(map[netip.Addr]netip.Prefix)}
	if c.Port < 1024 || c.Backend < 1024 || c.Port == c.Backend || len(c.Secret) != 64 || len(c.CIDRs) == 0 || len(c.CIDRs) > 128 || (c.Hostname != "" && !localName.MatchString(c.Hostname)) {
		return g, nil, os.ErrInvalid
	}
	var names, listen []string
	for _, cidr := range c.CIDRs {
		p, err := netip.ParsePrefix(cidr)
		ip := p.Addr()
		if err != nil || !ip.Is4() || (!ip.IsPrivate() && !ip.IsLinkLocalUnicast() && !ip.IsLoopback()) || !safeRange(p) {
			return g, nil, os.ErrInvalid
		}
		if _, exists := g.networks[ip]; exists {
			return g, nil, os.ErrInvalid
		}
		g.networks[ip] = p.Masked()
		names = append(names, ip.String())
		listen = append(listen, netip.AddrPortFrom(ip, c.Port).String())
	}
	if c.Hostname != "" {
		names = append(names, c.Hostname)
	}
	g.proxy = makeProxy(c.Backend, c.Secret)
	raw, err := json.Marshal(object{
		"admin":   object{"disabled": true, "config": object{"persist": false}},
		"storage": object{"module": "tailremote"},
		"apps": object{
			"pki": object{"certificate_authorities": object{"local": object{"install_trust": false, "name": "TailRemote LAN", "root_common_name": "TailRemote LAN Root CA", "intermediate_common_name": "TailRemote LAN Intermediate CA"}}},
			"tls": object{"certificates": object{"automate": names}, "automation": object{"policies": []object{{"issuers": []object{{"module": "internal", "ca": "local"}}}}}},
			"http": object{"grace_period": "1s", "servers": object{"lan": object{
				"listen": listen, "protocols": []string{"h1", "h2"}, "read_header_timeout": "10s", "idle_timeout": "60s", "max_header_bytes": 65536,
				"automatic_https": object{"disable": true}, "tls_connection_policies": []object{{}},
				"routes": []object{{"handle": []object{{"handler": "tailremote"}}}},
			}}},
		},
	})
	return g, raw, err
}
func safeRange(p netip.Prefix) bool {
	for _, s := range []string{"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8"} {
		if n := netip.MustParsePrefix(s); n.Contains(p.Addr()) && p.Bits() >= n.Bits() {
			return true
		}
	}
	return false
}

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

// A listener alone isn't ready. Validate all IP SANs without SNI and the
// optional Bonjour name against this installation's root before publishing.
func verify(g ingress, root *x509.Certificate) bool {
	pool := x509.NewCertPool()
	pool.AddCert(root)
	for ip := range g.networks {
		for _, name := range []string{ip.String(), g.hostname} {
			if name == "" {
				continue
			}
			conn, err := tls.DialWithDialer(&net.Dialer{Timeout: time.Second}, "tcp4", net.JoinHostPort(ip.String(), strconv.Itoa(int(g.port))), &tls.Config{RootCAs: pool, ServerName: name, MinVersion: tls.VersionTLS12})
			if err != nil {
				return false
			}
			conn.Close()
		}
	}
	return true
}

func serve(in io.Reader, out io.Writer) string {
	r := bufio.NewReaderSize(in, 65536)
	line, err := r.ReadSlice('\n')
	var c config
	if err != nil || json.Unmarshal(line, &c) != nil {
		return "configuration"
	}
	var raw []byte
	gateway, raw, err = c.prepare()
	if err != nil {
		return "addresses"
	}
	vault, err = openStore(c.Directory, c.Key)
	if err != nil {
		return "storage"
	}
	// Never let PKI regenerate a missing root under an existing identity.
	hasCert := vault.Exists(context.Background(), "pki/authorities/local/root.crt")
	hasKey := vault.Exists(context.Background(), "pki/authorities/local/root.key")
	if hasCert != hasKey {
		return "incomplete-root"
	}
	if len(c.Pin) > 0 {
		old, e := publicRoot()
		if e != nil {
			return "missing-root"
		}
		digest := sha256.Sum256(old.Raw)
		if !bytes.Equal(digest[:], c.Pin) {
			return "changed-root"
		}
	}
	if err = caddy.Load(raw, true); err != nil {
		return "listener-or-key"
	}
	defer caddy.Stop()
	root, err := publicRoot()
	if err != nil {
		return "certificate"
	}
	if len(c.Pin) > 0 {
		digest := sha256.Sum256(root.Raw)
		if !bytes.Equal(digest[:], c.Pin) {
			return "changed-root"
		}
	}
	done := make(chan struct{})
	go func() { _, _ = r.ReadByte(); close(done) }()
	deadline := time.Now().Add(20 * time.Second)
	for !verify(gateway, root) {
		if time.Now().After(deadline) {
			return "tls-check"
		}
		select {
		case <-done:
			return ""
		case <-time.After(150 * time.Millisecond):
		}
	}
	if json.NewEncoder(out).Encode(object{"root": root.Raw}) != nil {
		return "pipe"
	}
	tick := time.NewTicker(time.Minute)
	defer tick.Stop()
	for {
		select {
		case <-done:
			return ""
		case <-tick.C:
			if !verify(gateway, root) {
				return "renewal"
			}
		}
	}
}
func main() {
	syscall.Umask(0077)
	if reason := serve(os.Stdin, os.Stdout); reason != "" {
		_ = json.NewEncoder(os.Stdout).Encode(object{"error": reason})
		os.Exit(1)
	}
}
