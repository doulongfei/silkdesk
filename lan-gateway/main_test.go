package main

import (
	"bytes"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestChild(t *testing.T) {
	if os.Getenv("TR_CHILD") == "1" {
		main()
		os.Exit(0)
	}
}
func TestGateway(t *testing.T) {
	secret := strings.Repeat("d", 64)
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/.well-known/tailremote/ready" && r.Header.Get("X-Tailremote-Gateway") == secret {
			w.Header().Set("X-TailRemote-Ready", "1")
			w.WriteHeader(200)
			return
		}
		if r.Header.Get("X-Tailremote-Gateway") != secret || r.Header.Get("X-Tailremote-Peer") != "127.0.0.1" || r.Header.Get("X-Tailremote-Address") != "127.0.0.1" || r.Header.Get("X-Forwarded-For") != "" || r.Header.Get("X-Tailremote-Local") != "" || r.Header.Get("X-Tailremote-Binding") != "" || r.Header.Get("Forwarded") != "" || r.URL.RequestURI() != "/api/upload?x=1" {
			w.WriteHeader(403)
			return
		}
		io.Copy(w, r.Body)
	}))
	defer backend.Close()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := uint16(l.Addr().(*net.TCPAddr).Port)
	l.Close()
	c := config{CIDRs: []string{"127.0.0.1/8"}, Hostname: "mini.local", Secret: secret, Key: bytes.Repeat([]byte{2}, 32), Directory: filepath.Join(t.TempDir(), "ca"), Port: port, Backend: uint16(backend.Listener.Addr().(*net.TCPAddr).Port)}
	if os.Getenv("GOOS") != "darwin" && testAlias() {
		c.CIDRs = append(c.CIDRs, "127.0.0.2/8")
	}
	run := func(expectFailure bool) []byte {
		t.Helper()
		cmd := exec.Command(os.Args[0], "-test.run=^TestChild$")
		cmd.Env = append(os.Environ(), "TR_CHILD=1")
		in, _ := cmd.StdinPipe()
		out, _ := cmd.StdoutPipe()
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		defer in.Close()
		if err := json.NewEncoder(in).Encode(c); err != nil {
			t.Fatal(err)
		}
		var result struct {
			Root  []byte
			Error string
		}
		if err := json.NewDecoder(out).Decode(&result); err != nil {
			t.Fatal(err)
		}
		if expectFailure {
			if result.Error == "" || cmd.Wait() == nil {
				t.Fatal("expected startup failure")
			}
			return nil
		}
		if result.Error != "" {
			t.Fatal(result.Error)
		}
		pool := x509.NewCertPool()
		root, err := x509.ParseCertificate(result.Root)
		if err != nil || !root.IsCA {
			t.Fatal(err)
		}
		pool.AddCert(root)
		tr := &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool}, ForceAttemptHTTP2: true}
		client := http.Client{Transport: tr, Timeout: 5 * time.Second}
		authority := "127.0.0.1:" + strconv.Itoa(int(c.Port))
		for _, tc := range []struct {
			host, origin string
			status       int
		}{{authority, "https://" + authority, 200}, {"other.local:7445", "", 421}, {authority, "http://" + authority, 403}} {
			body := strings.Repeat("z", 1024*512)
			req, _ := http.NewRequest("POST", "https://"+authority+"/api/upload?x=1", strings.NewReader(body))
			req.Host = tc.host
			if tc.origin != "" {
				req.Header.Set("Origin", tc.origin)
			}
			for _, k := range []string{"Forwarded", "X-Forwarded-For", "X-Tailremote-Local", "X-Tailremote-Address", "X-Tailremote-Peer", "X-Tailremote-Gateway", "X-Tailremote-Binding"} {
				req.Header.Set(k, "forged")
			}
			res, err := client.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			b, err := io.ReadAll(res.Body)
			res.Body.Close()
			if err != nil || res.StatusCode != tc.status || res.ProtoMajor != 2 || (tc.status == 200 && string(b) != body) {
				t.Fatalf("%s %d %v (%d)", res.Proto, res.StatusCode, err, len(b))
			}
		}
		tr.CloseIdleConnections()
		in.Close()
		if err := cmd.Wait(); err != nil {
			t.Fatal(err)
		}
		return result.Root
	}
	original := run(false)
	pin := sha256.Sum256(original)
	c.Pin = pin[:]
	c.CIDRs = c.CIDRs[:1]
	if !bytes.Equal(original, run(false)) {
		t.Fatal("trust changed on restart")
	}
	filepath.Walk(c.Directory, func(path string, info os.FileInfo, e error) error {
		if e != nil {
			t.Fatal(e)
		}
		if !info.IsDir() {
			data, _ := os.ReadFile(path)
			if bytes.Contains(data, []byte("PRIVATE KEY")) {
				t.Fatal("plaintext key")
			}
		}
		return nil
	})
	exerciseRecovery(t, c)
	run(false)
	c.Key[0]++
	run(true)
	c.Key[0]--
	c.Pin[0]++
	run(true)
	c.Pin[0]--
	crt := filepath.Join(c.Directory, "pki", "authorities", "local", "root.crt")
	if e := os.Remove(crt); e != nil {
		t.Fatal(e)
	}
	run(true)
	if _, e := os.Stat(crt); !os.IsNotExist(e) {
		t.Fatal("regenerated missing root")
	}
	if e := os.RemoveAll(c.Directory); e != nil {
		t.Fatal(e)
	}
	run(true)
}
func testAlias() bool {
	l, e := net.Listen("tcp4", "127.0.0.2:0")
	if e != nil {
		return false
	}
	l.Close()
	return true
}
func TestConfig(t *testing.T) {
	c := config{CIDRs: []string{"10.1.2.3/24", "192.168.5.2/21"}, Secret: strings.Repeat("b", 64), Port: 7445, Backend: 35000}
	_, raw, e := c.prepare()
	if e != nil || bytes.Contains(raw, []byte(c.Secret)) || !bytes.Contains(raw, []byte(`"install_trust":false`)) || !bytes.Contains(raw, []byte(`"disabled":true`)) {
		t.Fatal("unsafe settings")
	}
	for _, x := range []string{"0.0.0.0/0", "8.8.8.8/32", "10.1.2.3/1", "100.64.0.2/10", "::1/128", "192.168.0.5/15"} {
		c.CIDRs = []string{x}
		if _, _, err := c.prepare(); err == nil {
			t.Error(fmt.Sprint("accepted ", x))
		}
	}
}
