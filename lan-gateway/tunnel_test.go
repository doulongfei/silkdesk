package main

import (
	"context"
	"crypto/tls"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"

	"github.com/doulongfei/silkdesk/lan-gateway/internal/control"
	"github.com/doulongfei/silkdesk/lan-gateway/internal/health"
)

func vpnFixture() config {
	return config{
		CIDRs: []string{"192.168.1.9/24", "100.85.1.9/32"}, Hostname: "mini.local",
		Port: 7445, Backend: 31008, Secret: strings.Repeat("c", 64),
		Tunnels: map[string]control.Tunnel{
			"100.85.1.9": {Name: "utun100", Index: 18, Binding: strings.Repeat("a", 64), Sources: []string{"100.85.2.7/32", "10.1.2.0/24"}},
		},
	}
}

func TestVPNSocketsAndPeerRules(t *testing.T) {
	c := vpnFixture()
	g, raw, err := c.prepare()
	if err != nil {
		t.Fatal(err)
	}
	for _, expected := range []string{"100.85.1.9:7445", "192.168.1.9:7445", "100.85.1.9\""} {
		if !strings.Contains(string(raw), expected) {
			t.Fatalf("missing listener or certificate %s", expected)
		}
	}
	if strings.Contains(string(raw), "0.0.0.0:") || strings.Contains(string(raw), "100.85.2.7") {
		t.Fatal("unexpected wildcard or peer exposure")
	}
	vpn := netip.MustParseAddr("100.85.1.9")
	req := httptest.NewRequest("GET", "https://100.85.1.9:7445/api/status", nil)
	active := func(r tunnelRule, ip netip.Addr) bool { return r.name == "utun100" && r.index == 18 && ip == vpn }
	for _, tc := range []struct {
		local, peer, host string
		want              bool
	}{
		{"100.85.1.9", "100.85.2.7", "100.85.1.9", true},
		{"100.85.1.9", "100.85.2.8", "100.85.1.9", false},
		{"100.85.1.9", "100.85.1.9", "100.85.1.9", false},
		{"100.85.1.9", "100.85.2.7", "mini.local", false},
		{"100.85.1.9", "10.1.2.22", "100.85.1.9", true},
		{"100.85.1.9", "10.1.3.22", "100.85.1.9", false},
		{"100.85.1.9", "192.168.1.8", "100.85.1.9", false},
		{"192.168.1.9", "192.168.1.8", "mini.local", true},
		{"192.168.1.9", "100.85.2.7", "192.168.1.9", false},
	} {
		if got := g.permits(netip.MustParseAddr(tc.local), netip.MustParseAddr(tc.peer), tc.host, req, active); got != tc.want {
			t.Errorf("route %#v got %v", tc, got)
		}
	}
	req.URL.Path = health.Path
	if !g.permits(vpn, vpn, vpn.String(), req, active) {
		t.Fatal("self health check denied")
	}
	req.Method = "POST"
	if g.permits(vpn, vpn, vpn.String(), req, active) ||
		g.permits(vpn, netip.MustParseAddr("100.85.2.7"), vpn.String(), req, func(tunnelRule, netip.Addr) bool { return false }) {
		t.Fatal("invalid probe or stale tunnel allowed")
	}
}

func TestVPNConfigFailClosed(t *testing.T) {
	local := netip.MustParsePrefix("100.85.1.9/32")
	for _, raw := range []string{"100.64.0.0/10", "100.85.0.0/15", "100.85.2.7/24", "10.0.0.0/8",
		"0.0.0.0/0", "::1/128", "127.0.0.1/32", "169.254.1.1/32", "8.8.8.8/32", "100.85.1.9/32", "100.128.0.0/16"} {
		if _, ok := validateTunnel(local, control.Tunnel{Name: "utun100", Index: 18, Binding: strings.Repeat("a", 64), Sources: []string{raw}}); ok {
			t.Errorf("accepted %s", raw)
		}
	}
	for _, name := range []string{"en0", "lo0", "utun", "utun5x", "bridge100", ""} {
		if _, ok := validateTunnel(local, control.Tunnel{Name: name, Index: 18, Binding: strings.Repeat("a", 64), Sources: []string{"100.85.2.7/32"}}); ok {
			t.Errorf("accepted %s", name)
		}
	}
	c := vpnFixture()
	c.CIDRs[1] = "100.85.1.9/16"
	if _, _, err := c.prepare(); err == nil {
		t.Fatal("VPN requires host-only listener")
	}
	c = vpnFixture()
	onlyLAN := control.Listeners{CIDRs: c.CIDRs[:1], Port: c.Port, Tunnels: c.Tunnels}
	if len(listenerSubset(onlyLAN).Tunnels) != 0 || len(c.Tunnels) != 1 {
		t.Fatal("partial reload mutated the submitted policy")
	}
	onlyVPN := control.Listeners{CIDRs: c.CIDRs[1:], Hostname: c.Hostname, Port: c.Port, Tunnels: c.Tunnels}
	if subset := listenerSubset(onlyVPN); subset.Hostname != "" || len(subset.Tunnels) != 1 {
		t.Fatal("VPN-only reload advertised the LAN hostname or lost its source policy")
	}
	c.Tunnels = nil
	if _, _, err := c.prepare(); err == nil {
		t.Fatal("unmarked CGNAT address accepted")
	}
}

func TestTunnelLiveInterfaceCheck(t *testing.T) {
	for _, name := range []string{"lo0", "lo"} {
		iface, err := net.InterfaceByName(name)
		if err == nil && tunnelActive(tunnelRule{name: name, index: uint32(iface.Index)}, netip.MustParseAddr("127.0.0.1")) {
			t.Fatal("loopback masqueraded as a tunnel")
		}
	}
	g, _, err := vpnFixture().prepare()
	if err != nil {
		t.Fatal(err)
	}
	// No real utun is required for the stale-listener denial test.
	r := httptest.NewRequest("GET", "https://100.85.1.9:7445/", nil)
	r.RemoteAddr = "100.85.2.7:2123"
	r.TLS = &tls.ConnectionState{}
	r = r.WithContext(context.WithValue(r.Context(), http.LocalAddrContextKey, &net.TCPAddr{IP: net.ParseIP("100.85.1.9"), Port: 7445}))
	rule := g.tunnels[netip.MustParseAddr("100.85.1.9")]
	rule.index = 0
	g.tunnels[netip.MustParseAddr("100.85.1.9")] = rule
	w := httptest.NewRecorder()
	if err := g.ServeHTTP(w, r, nil); err != nil || w.Code != http.StatusForbidden {
		t.Fatalf("stale route: %d, %v", w.Code, err)
	}
}

func TestDelegationRequiresExplicitPolicyAndPath(t *testing.T) {
	c := vpnFixture()
	key := "100.85.1.9"
	spec := c.Tunnels[key]
	spec.Delegated = true
	c.Tunnels[key] = spec
	if _, _, err := c.prepare(); err == nil {
		t.Fatal("conflicting policies")
	}
	spec.Sources = nil
	spec.Delegated = false
	c.Tunnels[key] = spec
	if _, _, err := c.prepare(); err == nil {
		t.Fatal("empty list widened to VPN")
	}
	spec.Delegated = true
	c.Tunnels[key] = spec
	g, raw, err := c.prepare()
	if err != nil || !strings.Contains(string(raw), "[{\"wrapper\":\"silkdesk_path\"},{\"wrapper\":\"tls\"}]") {
		t.Fatalf("pre-TLS wrapper: %v", err)
	}
	local := netip.MustParseAddr(key)
	r := httptest.NewRequest("GET", "https://"+key+":7445/", nil)
	r.RemoteAddr = "100.90.5.8:43333"
	active := func(tunnelRule, netip.Addr) bool { return true }
	for _, ip := range []string{"100.90.5.8", "10.2.4.8", "192.168.22.1"} {
		if !g.permits(local, netip.MustParseAddr(ip), key, r, active) {
			t.Fatalf("valid peer %s", ip)
		}
	}
	for _, ip := range []string{key, "127.0.0.1", "8.8.8.8", "::1", "169.254.1.1"} {
		if g.permits(local, netip.MustParseAddr(ip), key, r, active) {
			t.Fatalf("invalid peer %s", ip)
		}
	}
	// Neither a matching source IP nor a spoofed header is a path proof.
	a := &net.TCPAddr{IP: net.ParseIP(key), Port: 7445}
	r.Header.Set("X-TailRemote-Binding", spec.Binding)
	for _, endpoint := range []net.Addr{a, &pathAddress{a, spec.Binding, func() bool { return false }}, &pathAddress{a, "stale", func() bool { return true }}} {
		w := httptest.NewRecorder()
		req := r.WithContext(context.WithValue(r.Context(), http.LocalAddrContextKey, endpoint))
		if err := g.ServeHTTP(w, req, nil); err != nil || w.Code != http.StatusForbidden {
			t.Fatalf("unverified path %d", w.Code)
		}
	}
	if peerRoute(local, local) || peerRoute(local, netip.MustParseAddr("127.0.0.1")) {
		t.Fatal("invalid return route")
	}
}
