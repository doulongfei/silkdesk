// Package health probes each real socket through Caddy, including the private
// authenticated backend, without DNS, a system proxy, or the system trust store.
package health

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"time"
)

const Path = "/.well-known/tailremote/ready"

func Check(root *x509.Certificate, ip netip.Addr, port uint16, hostname string) string {
	pool := x509.NewCertPool()
	pool.AddCert(root)
	target := netip.AddrPortFrom(ip, port).String()
	dialer := net.Dialer{Timeout: time.Second, LocalAddr: &net.TCPAddr{IP: net.IP(ip.AsSlice())}}
	for _, name := range []string{ip.String(), hostname} {
		if name == "" {
			continue
		}
		tr := &http.Transport{DisableKeepAlives: true, TLSClientConfig: &tls.Config{RootCAs: pool, ServerName: name, MinVersion: tls.VersionTLS12},
			DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
				return dialer.DialContext(ctx, "tcp4", target)
			}}
		u := "https://" + net.JoinHostPort(name, strconv.Itoa(int(port))) + Path
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
		if err != nil {
			cancel()
			return "probe"
		}
		res, err := tr.RoundTrip(req)
		if err != nil {
			cancel()
			return "tls-check"
		}
		res.Body.Close()
		cancel()
		if res.StatusCode != 200 || res.Header.Get("X-TailRemote-Ready") != "1" {
			return "backend"
		}
	}
	return ""
}
