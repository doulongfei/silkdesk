package main

import (
	"net"
	"testing"
	"time"
)

func TestDarwinAcceptedSocketScope(t *testing.T) {
	iface, err := net.InterfaceByName("lo0")
	if err != nil {
		t.Fatal(err)
	}
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	c, err := net.DialTimeout("tcp4", l.Addr().String(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	s, err := l.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	index := uint32(iface.Index)
	if scopeSocket(s, 0, true) || !scopeSocket(s, index, true) || !scopeSocket(s, index, false) || scopeSocket(s, index+1, false) {
		t.Fatal("TCP interface scope check failed")
	}
}
