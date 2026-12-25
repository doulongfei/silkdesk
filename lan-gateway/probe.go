package main

import (
	"context"
	"net"
	"sync"
)

// One inlet per bound VPN endpoint per configuration. A point-to-point
// address need not support TCP connections to itself. Feed the private
// self-test into that listener before Caddy TLS, never into an HTTP handler.
// No secondary port, alternate certificate or remote bypass is involved.
type probeInlet struct {
	target   *net.TCPAddr
	incoming chan net.Conn
	done     chan struct{}
	once     sync.Once
}

func newInlet(a *net.TCPAddr) *probeInlet {
	return &probeInlet{target: a, incoming: make(chan net.Conn), done: make(chan struct{})}
}

type selfConn struct {
	net.Conn
	address *net.TCPAddr
}

func (c selfConn) LocalAddr() net.Addr  { return c.address }
func (c selfConn) RemoteAddr() net.Addr { return c.address }

func (p *probeInlet) dial(ctx context.Context) (net.Conn, error) {
	client, server := net.Pipe()
	var err error
	select {
	case <-p.done:
		err = net.ErrClosed
	case <-ctx.Done():
		err = ctx.Err()
	case p.incoming <- selfConn{server, p.target}:
		return client, nil
	}
	client.Close()
	server.Close()
	return nil, err
}

type probeListener struct {
	net.Listener
	inlet *probeInlet
	real  chan acceptResult
	start sync.Once
}
type acceptResult struct {
	c   net.Conn
	err error
}

func (l *probeListener) forward() {
	for {
		c, err := l.Listener.Accept()
		select {
		case <-l.inlet.done:
			if c != nil {
				c.Close()
			}
			return
		case l.real <- acceptResult{c, err}:
		}
		if err != nil {
			if e, ok := err.(net.Error); !ok || !e.Temporary() {
				close(l.real)
				return
			}
		}
	}
}
func (l *probeListener) Accept() (net.Conn, error) {
	l.start.Do(func() { go l.forward() })
	select {
	case <-l.inlet.done:
		return nil, net.ErrClosed
	case r, ok := <-l.real:
		if !ok {
			return nil, net.ErrClosed
		}
		return r.c, r.err
	case c := <-l.inlet.incoming:
		return c, nil
	}
}
func (l *probeListener) Close() error {
	l.inlet.once.Do(func() { close(l.inlet.done) })
	return l.Listener.Close()
}
