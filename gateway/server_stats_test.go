package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"encoding/pem"
	"golang.org/x/crypto/ssh"
	"testing"
	"time"
)

func TestDeviceAuthCannotFallBack(t *testing.T) {
	_, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	enc, err := ssh.MarshalPrivateKey(key, "test")
	if err != nil {
		t.Fatal(err)
	}
	m := machine{DeviceAuth: keyedDevice, CredentialSlot: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
	r := record{KeyProfile: keyedDevice, Private: string(pem.EncodeToMemory(enc)), ServerUser: "mgsolo"}
	if !validTransport(r, m) {
		t.Fatal("good key rejected")
	}
	methods1, err := methods(login{Private: r.Private})
	if len(methods1) != 1 || err != nil {
		t.Fatal("expected one signer")
	}
	for _, mutate := range []func(*record, *machine){
		func(r *record, m *machine) { m.DeviceAuth = "" },
		func(r *record, m *machine) { m.CredentialSlot = "" },
		func(r *record, m *machine) { r.Password = "mock" },
		func(r *record, m *machine) { r.ServerUser = "root" },
		func(r *record, m *machine) { r.KeyProfile = "bogus" },
		func(r *record, m *machine) { r.Private = "corrupt" },
		func(r *record, m *machine) { r.Enrollment = "pending" },
		func(r *record, m *machine) { r.Private = ""; r.Password = "mock" },
	} {
		p, q := r, m
		mutate(&p, &q)
		if validTransport(p, q) {
			t.Fatal("invalid key mode accepted")
		}
	}
	if !validTransport(record{Password: "mock"}, machine{}) {
		t.Fatal("legacy configuration unavailable")
	}
}
func TestServerObservation(t *testing.T) {
	m := map[string]any{}
	for _, n := range summaryFields {
		m[n] = 0
	}
	m["updated"] = time.Now().Unix()
	m["since"] = m["updated"]
	m["version"] = 1
	valid := func() bool {
		raw, _ := json.Marshal(m)
		_, err := decodeStats(string(raw), time.Now())
		return err == nil
	}
	if !valid() {
		t.Fatal("valid metrics rejected")
	}
	for k, v := range map[string]any{"address": "sensitive", "active": -1, "updated": time.Now().Unix() - 60, "lastMac": time.Now().Unix() + 500, "failed": "text", "other": nil} {
		old, ok := m[k]
		m[k] = v
		if valid() {
			t.Fatalf("bad value accepted for %s", k)
		}
		if ok {
			m[k] = old
		} else {
			delete(m, k)
		}
	}
	delete(m, "unknown")
	if valid() {
		t.Fatal("missing field accepted")
	}
}
