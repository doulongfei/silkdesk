//go:build !darwin

package main

import "net"

// SilkDeskGateway ships on macOS only. No unscoped VPN fallback.
func scopeSocket(net.Conn, uint32, bool) bool { return false }
