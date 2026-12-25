package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"net"
	"net/netip"
	"reflect"
	"slices"
	"time"

	"github.com/caddyserver/caddy/v2"
	"github.com/doulongfei/silkdesk/lan-gateway/internal/control"
	"github.com/doulongfei/silkdesk/lan-gateway/internal/health"
)

type supervisor struct {
	initial config
	applied control.Listeners
	active  ingress
}

// The pipe serializes updates. Reuse existing sockets, preflight additions,
// and retain a usable subset if another process wins the bind race.
func (s *supervisor) load(next control.Listeners) bool {
	// A partially bound listener set must carry only its own tunnel rules.
	// Always reload on source/identity changes even with identical sockets.
	next = listenerSubset(next)
	if reflect.DeepEqual(next, s.applied) {
		return true
	}
	c := s.initial
	c.Port, c.Hostname, c.CIDRs, c.Tunnels = next.Port, next.Hostname, next.CIDRs, next.Tunnels
	g, raw, err := c.prepare()
	if err != nil {
		return false
	}
	prev := gateway.Swap(&g)
	if err := caddy.Load(raw, true); err != nil {
		gateway.Store(prev)
		return false
	}
	s.applied = next
	s.active = g
	return true
}

func (s *supervisor) apply(next control.Listeners) control.Status {
	fail := func(code string) control.Status { return control.Status{Error: code} }
	c := s.initial
	c.Port, c.Hostname, c.CIDRs, c.Tunnels = next.Port, next.Hostname, next.CIDRs, next.Tunnels
	if _, _, err := c.prepare(); err != nil {
		return fail("addresses")
	}
	if code := verifyStore(c.Pin); code != "" {
		return fail(code)
	}
	result := control.Status{Issues: map[string]string{}}
	var existing, added []string
	for _, cidr := range next.CIDRs {
		ip := netip.MustParsePrefix(cidr).Addr()
		if _, ok := s.active.networks[ip]; ok && next.Port == s.applied.Port {
			existing = append(existing, cidr)
			continue
		}
		l, e := net.Listen("tcp4", netip.AddrPortFrom(ip, next.Port).String())
		if e != nil {
			result.Issues[ip.String()] = "bind"
			continue
		}
		l.Close()
		added = append(added, cidr)
	}
	next.CIDRs = append(slices.Clone(existing), added...)
	slices.Sort(next.CIDRs)
	if len(next.CIDRs) == 0 {
		return fail("bind")
	}
	if !s.load(next) {
		// On an aggregate load error try the retained set, then each addition.
		next.CIDRs = slices.Clone(existing)
		if len(existing) > 0 && !s.load(next) {
			return fail("reload")
		}
		for _, cidr := range added {
			trial := next
			trial.CIDRs = append(slices.Clone(next.CIDRs), cidr)
			slices.Sort(trial.CIDRs)
			if s.load(trial) {
				next = trial
			} else {
				result.Issues[netip.MustParsePrefix(cidr).Addr().String()] = "reload"
			}
		}
		if len(next.CIDRs) == 0 {
			return fail("listener-or-key")
		}
	}
	root, e := publicRoot()
	if e != nil {
		return fail("certificate")
	}
	digest := sha256.Sum256(root.Raw)
	if len(c.Pin) > 0 && !bytes.Equal(c.Pin, digest[:]) {
		return fail("changed-root")
	}
	s.initial.Pin = digest[:]
	result.Root = root.Raw

	type check struct{ ip, reason string }
	pending := make(chan check, len(next.CIDRs))
	deadline := time.Now().Add(8 * time.Second)
	for addr := range s.active.networks {
		go func() {
			for {
				host := next.Hostname
				var dial func(context.Context) (net.Conn, error)
				if rule, vpn := s.active.tunnels[addr]; vpn {
					if !tunnelActive(rule, addr) {
						pending <- check{addr.String(), "interface"}
						return
					}
					host = ""
					dial = s.active.probes[addr].dial
				}
				reason := health.Probe(root, addr, next.Port, host, dial)
				if (reason != "tls-handshake" && reason != "tls-identity") || time.Now().After(deadline) {
					pending <- check{addr.String(), reason}
					return
				}
				time.Sleep(200 * time.Millisecond)
			}
		}()
	}
	for range next.CIDRs {
		checked := <-pending
		if checked.reason == "" {
			result.Ready = append(result.Ready, checked.ip)
		} else {
			result.Issues[checked.ip] = checked.reason
		}
	}
	slices.Sort(result.Ready)
	if len(result.Ready) == 0 {
		for _, code := range result.Issues {
			if code == "backend" {
				return fail(code)
			}
		}
		for _, code := range result.Issues {
			return fail(code)
		}
		return fail("tls-check")
	}
	result.Expires = root.NotAfter.UTC().Format(time.RFC3339)
	result.Backup = vault.backup(digest[:])
	return result
}
