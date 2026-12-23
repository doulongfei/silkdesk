package main

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"io"
	"strings"
	"unicode/utf8"

	"golang.org/x/crypto/argon2"
)

// A short-lived process, separate from the HTTP helper. Neither the input nor
// the verifier is passed in argv or included in diagnostics.
func credential(in io.Reader, out io.Writer) bool {
	var input struct{ Value, Record string }
	if json.NewDecoder(io.LimitReader(in, 8192)).Decode(&input) != nil {
		return false
	}
	if n := utf8.RuneCountInString(input.Value); n < 4 || n > 128 || strings.TrimSpace(input.Value) != input.Value {
		return false
	}
	const prefix = "tr-argon2id-v1:"
	var salt []byte
	var expected []byte
	if input.Record == "" {
		salt = make([]byte, 16)
		if _, err := rand.Read(salt); err != nil {
			return false
		}
	} else {
		if !strings.HasPrefix(input.Record, prefix) {
			return false
		}
		b, err := base64.RawURLEncoding.DecodeString(strings.TrimPrefix(input.Record, prefix))
		if err != nil || len(b) != 48 {
			return false
		}
		salt, expected = b[:16], b[16:]
	}
	digest := argon2.IDKey([]byte(input.Value), salt, 3, 64*1024, 1, 32)
	if expected != nil {
		if subtle.ConstantTimeCompare(expected, digest) != 1 {
			return false
		}
		_, err := io.WriteString(out, "ok")
		return err == nil
	}
	_, err := io.WriteString(out, prefix+base64.RawURLEncoding.EncodeToString(append(salt, digest...)))
	return err == nil
}
