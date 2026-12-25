package main

import (
	"bytes"
	"context"
	"crypto/x509"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/caddyserver/caddy/v2"
	"github.com/doulongfei/silkdesk/lan-gateway/internal/health"
)

// Exercise the actual listener wrapper, TLS selection with no SNI, root pin,
// IP SAN and authenticated reverse proxy without requiring a VPN in CI.
func TestPrivateProbe(t *testing.T) {
	if os.Getenv("SD_PROBE_CHILD") != "1" {
		cmd := exec.Command(os.Args[0], "-test.run=^TestPrivateProbe$")
		cmd.Env = append(os.Environ(), "SD_PROBE_CHILD=1")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%v %s", err, out)
		}
		return
	}
	secret := strings.Repeat("d", 64)
	var reject atomic.Bool
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if reject.Load() || r.Header.Get("X-Tailremote-Gateway") != secret || r.Header.Get("X-Tailremote-Peer") != "127.0.0.1" || r.Header.Get("X-Tailremote-Address") != "127.0.0.1" || r.URL.Path != health.Path {
			w.WriteHeader(403)
			return
		}
		w.Header().Set("X-TailRemote-Ready", "1")
	}))
	defer backend.Close()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	a := l.Addr().(*net.TCPAddr)
	l.Close()
	ip := a.AddrPort().Addr().Unmap()
	cfg := config{CIDRs: []string{"127.0.0.1/8"}, Port: uint16(a.Port), Backend: uint16(backend.Listener.Addr().(*net.TCPAddr).Port), Secret: secret}
	g, raw, err := cfg.prepare()
	if err != nil {
		t.Fatal(err)
	}
	p := newInlet(a)
	g.probes[ip] = p
	vault, err = openStore(filepath.Join(t.TempDir(), "ca"), bytes.Repeat([]byte{9}, 32))
	if err != nil {
		t.Fatal(err)
	}
	gateway.Store(&g)
	if err = caddy.Load(raw, true); err != nil {
		t.Fatal(err)
	}
	defer caddy.Stop()
	root, err := publicRoot()
	if err != nil {
		t.Fatal(err)
	}
	check := func(cert *x509.Certificate, addr netip.Addr) string {
		return health.Probe(cert, addr, cfg.Port, "", p.dial)
	}
	deadline := time.Now().Add(6 * time.Second)
	for {
		reason := check(root, ip)
		if reason == "" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal(reason)
		}
		time.Sleep(100 * time.Millisecond)
	}
	if reason := health.Check(root, ip, cfg.Port, ""); reason != "" {
		t.Fatal(reason)
	}
	if reason := check(root, netip.MustParseAddr("100.85.1.9")); reason != "tls-identity" {
		t.Fatal("SAN", reason)
	}
	if reason := check(&x509.Certificate{}, ip); reason != "tls-identity" {
		t.Fatal("root", reason)
	}
	old := p
	g2, raw2, err := cfg.prepare()
	if err != nil {
		t.Fatal(err)
	}
	p = newInlet(a)
	g2.probes[ip] = p
	gateway.Store(&g2)
	if err := caddy.Load(raw2, true); err != nil {
		t.Fatal(err)
	}
	if reason := check(root, ip); reason != "" {
		t.Fatal("reloaded", reason)
	}
	select {
	case <-old.done:
	case <-time.After(2 * time.Second):
		t.Fatal("old probe still active")
	}
	unused := newInlet(a)
	if reason := health.Probe(root, ip, cfg.Port, "", unused.dial); reason != "self-connect" {
		t.Fatal("unattached probe", reason)
	}
	reject.Store(true)
	if reason := check(root, ip); reason != "backend" {
		t.Fatal("backend", reason)
	}
	if err := caddy.Stop(); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if _, err := p.dial(ctx); err != net.ErrClosed {
		t.Fatal("retired inlet", err)
	}
}
