package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestPasscode(t *testing.T) {
	run := func(value, record string) string {
		b, _ := json.Marshal(map[string]string{"value": value, "record": record})
		var out strings.Builder
		credential(strings.NewReader(string(b)), &out)
		return out.String()
	}
	for _, v := range []string{"abc", " abc ", "", strings.Repeat("x", 129)} {
		if run(v, "") != "" {
			t.Fatal("invalid length or padding")
		}
	}
	a := run("0123", "")
	if a == "" || run("0123", a) != "ok" || a == run("0123", "") || run("0124", a) != "" || run("0123", "invalid") != "" {
		t.Fatal("PIN round trip")
	}
	b := run("AbCd56", "")
	if run("abcd56", b) != "" || run("AbCd56", b) != "ok" {
		t.Fatal("must not normalize custom credentials")
	}
}
