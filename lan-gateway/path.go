package main

import (
	"net"
	"net/netip"

	"github.com/caddyserver/caddy/v2"
)

// Scope the accepted socket before TLS sends any handshake bytes. The client
// must complete TLS over the approved return path. TCP does not expose the
// receiving interface of individual packets here.
type pathWrapper struct {
	probes map[netip.Addr]*probeInlet
	rules  map[netip.Addr]tunnelRule
}

func init() { caddy.RegisterModule(pathWrapper{}) }
func (pathWrapper) CaddyModule() caddy.ModuleInfo {
	return caddy.ModuleInfo{ID: "caddy.listeners.silkdesk_path", New: func() caddy.Module {
		w := new(pathWrapper)
		if g := gateway.Load(); g != nil {
			w.rules = g.tunnels
			w.probes = g.probes
		}
		return w
	}}
}

func (w pathWrapper) WrapListener(l net.Listener) net.Listener {
	checked := pathListener{l, w.rules}
	if a, ok := l.Addr().(*net.TCPAddr); ok {
		if p := w.probes[a.AddrPort().Addr().Unmap()]; p != nil && p.target.Port == a.Port {
			return &probeListener{Listener: checked, inlet: p, real: make(chan acceptResult)}
		}
	}
	return checked
}

type pathListener struct {
	net.Listener
	rules map[netip.Addr]tunnelRule
}
type pathAddress struct {
	*net.TCPAddr
	binding string
	current func() bool
}
type pathConn struct {
	net.Conn
	endpoint *pathAddress
}

func (c pathConn) LocalAddr() net.Addr { return c.endpoint }

// Query the system-selected source without sending an application datagram.
// A route via Wi-Fi or a different tunnel must not authorize a VPN peer.
func peerRoute(local, peer netip.Addr) bool {
	if !acceptableTunnelIP(peer) || local == peer {
		return false
	}
	s, err := net.DialUDP("udp4", nil, net.UDPAddrFromAddrPort(netip.AddrPortFrom(peer, 443)))
	if err != nil {
		return false
	}
	defer s.Close()
	return s.LocalAddr().(*net.UDPAddr).AddrPort().Addr().Unmap() == local
}

func (l pathListener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		a, ok := c.LocalAddr().(*net.TCPAddr)
		remote, valid := c.RemoteAddr().(*net.TCPAddr)
		if !ok || !valid {
			c.Close()
			continue
		}
		local, peer := a.AddrPort().Addr().Unmap(), remote.AddrPort().Addr().Unmap()
		rule, vpn := l.rules[local]
		// Self-connections can only reach the existing GET health endpoint.
		if !vpn || peer == local {
			return c, nil
		}
		if !tunnelActive(rule, local) || !peerRoute(local, peer) || !scopeSocket(c, rule.index, true) {
			c.Close()
			continue
		}
		current := func() bool {
			return scopeSocket(c, rule.index, false) && peerRoute(local, peer)
		}
		return pathConn{c, &pathAddress{a, rule.binding, current}}, nil
	}
}
