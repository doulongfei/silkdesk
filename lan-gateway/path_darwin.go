package main

import (
	"net"
	"syscall"
)

func scopeSocket(c net.Conn, index uint32, apply bool) bool {
	s, ok := c.(syscall.Conn)
	if !ok || index == 0 {
		return false
	}
	raw, err := s.SyscallConn()
	if err != nil {
		return false
	}
	matched := false
	err = raw.Control(func(fd uintptr) {
		if apply && syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IP, syscall.IP_BOUND_IF, int(index)) != nil {
			return
		}
		n, e := syscall.GetsockoptInt(int(fd), syscall.IPPROTO_IP, syscall.IP_BOUND_IF)
		matched = e == nil && n == int(index)
	})
	return err == nil && matched
}
