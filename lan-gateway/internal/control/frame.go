// Package control defines the private, newline-delimited pipe protocol. After
// startup, updates can only change listeners and names, never backend or keys.
package control

import (
	"bufio"
	"encoding/json"
	"io"
)

type Tunnel struct {
	Name      string
	Index     uint32
	Sources   []string
	Delegated bool
	Binding   string
}

type Listeners struct {
	CIDRs    []string
	Hostname string
	Port     uint16
	Tunnels  map[string]Tunnel
}

type Status struct {
	Expires string            `json:"expires,omitempty"`
	Backup  string            `json:"backup,omitempty"`
	Root    []byte            `json:"root,omitempty"`
	Ready   []string          `json:"ready,omitempty"`
	Issues  map[string]string `json:"issues,omitempty"`
	Error   string            `json:"error,omitempty"`
}

// A full 128-tunnel update with 16 sources per tunnel and escaped CIDR
// slashes exceeds 64 KiB. Keep a hard cap on the private control pipe.
func NewReader(in io.Reader) *bufio.Reader {
	return bufio.NewReaderSize(in, 128<<10)
}

func Read(r *bufio.Reader, v any) error {
	line, err := r.ReadSlice('\n')
	if err != nil {
		return err
	}
	return json.Unmarshal(line, v)
}
func Send(w io.Writer, v Status) error { return json.NewEncoder(w).Encode(v) }
