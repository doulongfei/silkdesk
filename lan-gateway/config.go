package main

import (
	"encoding/json"
	"net"
	"net/netip"
	"os"
	"regexp"

	"github.com/doulongfei/silkdesk/lan-gateway/internal/control"
)

type object = map[string]any
type config struct {
	CIDRs             []string
	Tunnels           map[string]control.Tunnel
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
	g.probes = make(map[netip.Addr]*probeInlet)
	g.tunnels = make(map[netip.Addr]tunnelRule)
	var names, listen []string
	for _, cidr := range c.CIDRs {
		p, err := netip.ParsePrefix(cidr)
		ip := p.Addr()
		if err != nil || !ip.Is4() {
			return g, nil, os.ErrInvalid
		}
		if spec, vpn := c.Tunnels[ip.String()]; vpn {
			rule, ok := validateTunnel(p, spec)
			if !ok {
				return g, nil, os.ErrInvalid
			}
			g.tunnels[ip] = rule
			g.probes[ip] = newInlet(net.TCPAddrFromAddrPort(netip.AddrPortFrom(ip, c.Port)))
		} else if (!ip.IsPrivate() && !ip.IsLinkLocalUnicast() && !ip.IsLoopback()) || !safeRange(p) {
			return g, nil, os.ErrInvalid
		}
		if _, exists := g.networks[ip]; exists {
			return g, nil, os.ErrInvalid
		}
		g.networks[ip] = p.Masked()
		names = append(names, ip.String())
		listen = append(listen, netip.AddrPortFrom(ip, c.Port).String())
	}
	if len(g.tunnels) != len(c.Tunnels) {
		return g, nil, os.ErrInvalid
	}
	if c.Hostname != "" {
		names = append(names, c.Hostname)
	}
	g.proxy = makeProxy(c.Backend, c.Secret)
	raw, err := json.Marshal(object{
		"admin":   object{"disabled": true, "config": object{"persist": false}},
		"storage": object{"module": "tailremote"},
		"apps": object{
			"pki": object{"certificate_authorities": object{"local": object{"install_trust": false, "name": "SilkDesk LAN", "root_common_name": "SilkDesk LAN Root CA", "intermediate_common_name": "SilkDesk LAN Intermediate CA"}}},
			"tls": object{"certificates": object{"automate": names}, "automation": object{"policies": []object{{"issuers": []object{{"module": "internal", "ca": "local"}}}}}},
			"http": object{"grace_period": "30s", "servers": object{"lan": object{
				"listener_wrappers": []object{{"wrapper": "silkdesk_path"}, {"wrapper": "tls"}},
				"listen":            listen, "protocols": []string{"h1", "h2"}, "read_header_timeout": "10s", "idle_timeout": "60s", "max_header_bytes": 65536,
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
