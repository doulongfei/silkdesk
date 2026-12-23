package main

import (
	"bytes"
	"encoding/json"
	"os"
	"testing"
)

func exerciseRecovery(t *testing.T, c config) {
	t.Helper()
	s, err := accessStore(c.Directory, c.Key, false)
	if err != nil {
		t.Fatal(err)
	}
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	call := func(action, want, backup string) {
		t.Helper()
		in, err := json.Marshal(map[string]any{"directory": c.Directory, "key": c.Key, "pin": c.Pin, "action": action})
		must(err)
		var out bytes.Buffer
		vaultCommand(bytes.NewReader(in), &out)
		var r map[string]string
		must(json.Unmarshal(out.Bytes(), &r))
		if len(r) != 2 || r["error"] != want || r["backup"] != backup {
			t.Fatalf("%s: %v, want %s/%s", action, r, want, backup)
		}
	}
	call("verify", "", "ready")
	snapshot, err := os.ReadFile(s.backupPath())
	must(err)
	if bytes.Contains(snapshot, []byte("PRIVATE KEY")) || bytes.Contains(snapshot, []byte("BEGIN CERTIFICATE")) {
		t.Fatal("unsealed recovery data")
	}
	c.Key[0]++
	call("verify", "root-decryption", "invalid")
	c.Key[0]--
	c.Pin[0]++
	call("verify", "changed-root", "invalid")
	call("restore", "backup-invalid", "invalid")
	c.Pin[0]--
	must(os.Remove(s.Filename(rootCert)))
	call("verify", "incomplete-root", "ready")
	call("restore", "", "ready")
	must(os.WriteFile(s.Filename(rootKey), []byte("broken"), 0600))
	call("verify", "root-decryption", "ready")
	call("restore", "", "ready")
	must(os.RemoveAll(c.Directory))
	call("verify", "missing-root", "ready")
	if _, err = os.Stat(c.Directory); !os.IsNotExist(err) {
		t.Fatal("verify created vault")
	}
	must(os.WriteFile(s.backupPath(), []byte("broken"), 0600))
	call("restore", "backup-invalid", "invalid")
	if _, err = os.Stat(c.Directory); !os.IsNotExist(err) {
		t.Fatal("failed recovery created a vault")
	}
	if _, err = os.Stat(s.Filename(rootKey)); !os.IsNotExist(err) {
		t.Fatal("wrote key on failed recovery")
	}
	must(os.WriteFile(s.backupPath(), snapshot, 0600))
	call("restore", "", "ready")
	call("restore", "", "ready")
	call("verify", "", "ready")
}
