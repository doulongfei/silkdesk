package main

import (
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/caddyserver/caddy/v2"
	"github.com/caddyserver/caddy/v2/modules/caddyhttp"
)

// Each Caddy generation captures an immutable, validated routing table.
var gateway atomic.Pointer[ingress]

type ingress struct {
	networks map[netip.Addr]netip.Prefix
	probes   map[netip.Addr]*probeInlet
	tunnels  map[netip.Addr]tunnelRule
	hostname string
	port     uint16
	proxy    *httputil.ReverseProxy
}

func (ingress) CaddyModule() caddy.ModuleInfo {
	return caddy.ModuleInfo{ID: "http.handlers.tailremote", New: func() caddy.Module {
		if g := gateway.Load(); g != nil {
			copy := *g
			return &copy
		}
		return new(ingress)
	}}
}

func makeProxy(port uint16, secret string) *httputil.ReverseProxy {
	backend := &url.URL{Scheme: "http", Host: "127.0.0.1:" + strconv.Itoa(int(port))}
	return &httputil.ReverseProxy{
		Transport: &http.Transport{DialContext: (&net.Dialer{Timeout: 3 * time.Second}).DialContext, IdleConnTimeout: 30 * time.Second, DisableCompression: true},
		Rewrite: func(p *httputil.ProxyRequest) {
			p.SetURL(backend)
			p.Out.Host = p.In.Host
			h := p.Out.Header
			for k := range h {
				key := strings.ToLower(k)
				if strings.HasPrefix(key, "x-forwarded-") || strings.HasPrefix(key, "x-tailremote-") || strings.HasPrefix(key, "tailscale-") || key == "forwarded" || key == "x-real-ip" {
					delete(h, k)
				}
			}
			peer, _, _ := net.SplitHostPort(p.In.RemoteAddr)
			local, _, _ := net.SplitHostPort(p.In.Context().Value(http.LocalAddrContextKey).(net.Addr).String())
			h.Set("X-TailRemote-Gateway", secret)
			h.Set("X-TailRemote-Peer", peer)
			h.Set("X-TailRemote-Address", local)
			if a, ok := p.In.Context().Value(http.LocalAddrContextKey).(*pathAddress); ok {
				h.Set("X-TailRemote-Binding", a.binding)
			}
		},
	}
}

func (g ingress) ServeHTTP(w http.ResponseWriter, r *http.Request, _ caddyhttp.Handler) error {
	endpoint := r.Context().Value(http.LocalAddrContextKey)
	local, ok := endpoint.(*net.TCPAddr)
	verified, pinned := endpoint.(*pathAddress)
	if pinned {
		local, ok = verified.TCPAddr, true
	}
	peer, err := netip.ParseAddrPort(r.RemoteAddr)
	if !ok || err != nil || r.TLS == nil || r.Method == "CONNECT" || r.Header.Get("Upgrade") != "" || r.Header.Get("Tailscale-Funnel-Request") != "" {
		w.WriteHeader(http.StatusForbidden)
		return nil
	}
	addr := local.AddrPort().Addr().Unmap()
	if rule, vpn := g.tunnels[addr]; vpn && peer.Addr().Unmap() != addr {
		if !pinned || verified.binding != rule.binding || !verified.current() {
			w.WriteHeader(http.StatusForbidden)
			return nil
		}
	}
	host, port, err := net.SplitHostPort(strings.ToLower(r.Host))
	if err != nil || port != strconv.Itoa(int(g.port)) ||
		!g.permits(addr, peer.Addr().Unmap(), host, r, tunnelActive) ||
		(r.TLS.ServerName != "" && !strings.EqualFold(r.TLS.ServerName, host)) {
		w.WriteHeader(http.StatusMisdirectedRequest)
		return nil
	}
	if origins := r.Header.Values("Origin"); len(origins) > 0 && (len(origins) != 1 || !strings.EqualFold(origins[0], "https://"+r.Host)) {
		w.WriteHeader(http.StatusForbidden)
		return nil
	}
	g.proxy.ServeHTTP(w, r)
	return nil
}
