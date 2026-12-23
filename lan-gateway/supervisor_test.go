package main

import (
	"bytes"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/doulongfei/tailremote/lan-gateway/internal/control"
)

func TestHotReloadAndHealth(t *testing.T) {
	t.Run("backend", func(t *testing.T) { exerciseReload(t, false) })
	t.Run("missing-root-before-reload", func(t *testing.T) { exerciseReload(t, true) })
}
func exerciseReload(t *testing.T, removeRoot bool) {
	if !testAlias() {
		t.Skip("test requires second loopback address")
	}
	block, err := net.Listen("tcp4", "127.0.0.2:0")
	if err != nil {
		t.Fatal(err)
	}
	defer block.Close()
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/.well-known/tailremote/ready" && r.Header.Get("X-Tailremote-Gateway") == strings.Repeat("c", 64) {
			w.Header().Set("X-TailRemote-Ready", "1")
			w.WriteHeader(200)
			return
		}
		w.WriteHeader(403)
	}))
	defer backend.Close()
	c := config{CIDRs: []string{"127.0.0.1/8", "127.0.0.2/8"}, Hostname: "mini.local", Secret: strings.Repeat("c", 64), Key: bytes.Repeat([]byte{9}, 32), Directory: filepath.Join(t.TempDir(), "ca"), Port: uint16(block.Addr().(*net.TCPAddr).Port), Backend: uint16(backend.Listener.Addr().(*net.TCPAddr).Port)}
	cmd := exec.Command(os.Args[0], "-test.run=^TestChild$")
	cmd.Env = append(os.Environ(), "TR_CHILD=1")
	in, _ := cmd.StdinPipe()
	out, _ := cmd.StdoutPipe()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	dec := json.NewDecoder(out)
	exchange := func(body any) control.Status {
		t.Helper()
		var status control.Status
		if e := json.NewEncoder(in).Encode(body); e != nil {
			t.Fatal(e)
		}
		if e := dec.Decode(&status); e != nil {
			t.Fatal(e)
		}
		return status
	}
	first := exchange(c)
	if len(first.Ready) != 1 || first.Ready[0] != "127.0.0.1" || first.Issues["127.0.0.2"] != "bind" {
		t.Fatalf("partial: %v %s", first.Issues, first.Error)
	}
	block.Close()
	next := control.Listeners{CIDRs: c.CIDRs, Port: c.Port, Hostname: c.Hostname}
	both := exchange(next)
	if len(both.Ready) != 2 || !bytes.Equal(first.Root, both.Root) {
		t.Fatalf("reload: %v %s", both.Issues, both.Error)
	}
	next.CIDRs = next.CIDRs[1:]
	single := exchange(next)
	if len(single.Ready) != 1 || single.Ready[0] != "127.0.0.2" || !bytes.Equal(first.Root, single.Root) {
		t.Fatalf("remove: %v %s", single.Issues, single.Error)
	}
	if removeRoot {
		path := filepath.Join(c.Directory, "pki", "authorities", "local", "root")
		before, err := os.ReadFile(path + ".key")
		if err != nil {
			t.Fatal(err)
		}
		if err := os.Remove(path + ".crt"); err != nil {
			t.Fatal(err)
		}
		next.Hostname = "changed.local"
		result := exchange(next)
		if result.Error != "incomplete-root" || cmd.Wait() == nil {
			t.Fatalf("lost root: %s", result.Error)
		}
		after, err := os.ReadFile(path + ".key")
		if err != nil || !bytes.Equal(before, after) {
			t.Fatal("overwrote original key")
		}
		if _, err := os.Stat(path + ".crt"); !os.IsNotExist(err) {
			t.Fatal("unexpected replacement root")
		}
		return
	}
	backend.Close()
	if s := exchange(next); s.Error != "backend" {
		t.Fatalf("unhealthy backend signalled ready: %s %v", s.Error, s.Ready)
	}
	if cmd.Wait() == nil {
		t.Fatal("unhealthy process did not fail closed")
	}
}
