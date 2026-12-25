package main

import (
	"net"
	"net/http"
	"net/netip"
	"regexp"

	"github.com/doulongfei/silkdesk/lan-gateway/internal/control"
	"github.com/doulongfei/silkdesk/lan-gateway/internal/health"
)

var sharedSpace = netip.MustParsePrefix("100.64.0.0/10")
var bindingID = regexp.MustCompile("^[a-f0-9]{64}$")
var tunnelName = regexp.MustCompile("^(utun|tun|tap|wg|zt)[0-9]+$")

type tunnelRule struct {
	name      string
	index     uint32
	sources   []netip.Prefix
	delegated bool
	binding   string
}

func acceptableTunnelIP(ip netip.Addr) bool {
	return ip.Is4() && (ip.IsPrivate() || sharedSpace.Contains(ip))
}

func validateTunnel(local netip.Prefix, spec control.Tunnel) (tunnelRule, bool) {
	rule := tunnelRule{name: spec.Name, index: spec.Index, delegated: spec.Delegated, binding: spec.Binding}
	if !acceptableTunnelIP(local.Addr()) || local.Bits() != 32 ||
		!tunnelName.MatchString(spec.Name) || len(spec.Name) > 15 || spec.Index == 0 ||
		!bindingID.MatchString(spec.Binding) || spec.Delegated != (len(spec.Sources) == 0) || len(spec.Sources) > 16 {
		return rule, false
	}
	for _, raw := range spec.Sources {
		p, err := netip.ParsePrefix(raw)
		if err != nil || !acceptableTunnelIP(p.Addr()) || p.Bits() < 16 || p != p.Masked() ||
			p == local || p.String() != raw {
			return rule, false
		}
		rule.sources = append(rule.sources, p)
	}
	return rule, true
}

func listenerSubset(next control.Listeners) control.Listeners {
	if len(next.Tunnels) == 0 {
		return next
	}
	keep := make(map[string]control.Tunnel)
	for _, raw := range next.CIDRs {
		ip := netip.MustParsePrefix(raw).Addr().String()
		if spec, ok := next.Tunnels[ip]; ok {
			keep[ip] = spec
		}
	}
	next.Tunnels = keep
	if len(keep) == len(next.CIDRs) {
		next.Hostname = ""
	}
	return next
}

// Recheck the live interface even on a reused HTTP/2 connection. Fail closed
// during the interval between a tunnel disappearing and the next plan refresh.
func tunnelActive(rule tunnelRule, local netip.Addr) bool {
	iface, err := net.InterfaceByIndex(int(rule.index))
	if err != nil || iface.Name != rule.name || iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
		return false
	}
	addrs, err := iface.Addrs()
	if err != nil {
		return false
	}
	for _, addr := range addrs {
		if ip, ok := addr.(*net.IPNet); ok && ip.IP.Equal(net.IP(local.AsSlice())) {
			return true
		}
	}
	return false
}

func (g ingress) permits(local, peer netip.Addr, host string, r *http.Request, active func(tunnelRule, netip.Addr) bool) bool {
	prefix, ok := g.networks[local]
	if !ok {
		return false
	}
	rule, vpn := g.tunnels[local]
	if !vpn {
		return prefix.Contains(peer) && (host == local.String() || (host != "" && host == g.hostname))
	}
	if host != local.String() || !active(rule, local) {
		return false
	}
	if local == peer {
		return r.Method == http.MethodGet && r.URL.Path == health.Path && r.URL.RawQuery == ""
	}
	if rule.delegated {
		return acceptableTunnelIP(peer)
	}
	for _, p := range rule.sources {
		if p.Contains(peer) {
			return true
		}
	}
	return false
}
