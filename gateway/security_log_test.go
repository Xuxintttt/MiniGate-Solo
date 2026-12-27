package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestDiagnosisCategorizesTransport(t *testing.T) {
	for _, v := range []struct {
		e    error
		want string
	}{
		{context.DeadlineExceeded, "timeout"}, {syscall.ECONNREFUSED, "refused"},
		{io.ErrUnexpectedEOF, "eof"}, {syscall.ECONNRESET, "reset"}, {errors.New("private error"), "other"},
	} {
		for _, p := range []string{"tcp", "ssh"} {
			if got := transportFailure(p, &net.OpError{Op: "dial", Net: "tcp", Err: v.e}); got != p+"_"+v.want {
				t.Fatal(got)
			}
		}
	}
	if transportFailure("tcp", syscall.ENETDOWN) != "unreachable" || transportFailure("ssh", context.Canceled) != "cancelled" {
		t.Fatal("unavailable network")
	}
}
func TestObservationIsPassive(t *testing.T) {
	for _, v := range []struct {
		notice, want string
		pinned       bool
	}{
		{limitNotice, "limit_hint", false},
		{limitNotice + "trailing", "ssh_eof", false},
		{"SSH-2.0-secret-server\r\n", "ssh_eof", false},
		{limitNotice, "ssh_eof", true},
	} {
		client, peer := net.Pipe()
		tr := newRecord()
		w := &observedWire{Conn: client, start: time.Now(), record: tr}
		w.SetDeadline(time.Now().Add(4 * time.Second))
		go func() { defer peer.Close(); peer.Write([]byte(v.notice)); io.Copy(io.Discard, peer) }()
		for _, b := range []byte(v.notice) {
			var one [1]byte
			if n, e := w.Read(one[:]); e != nil || n != 1 || b != one[0] {
				t.Fatal("read changed")
			}
		}
		if _, e := w.Write([]byte("secret-input")); e != nil {
			t.Fatal(e)
		}
		w.finish(v.pinned, io.EOF)
		if w.record.Code != v.want || w.record.First < 0 || w.record.RX != len(v.notice) || w.record.TX != 12 {
			t.Fatal(*w.record)
		}
		if _, e := w.Write([]byte("post-handshake data")); e != nil {
			t.Fatal(e)
		}
		raw, _ := json.Marshal(w.record)
		if strings.Contains(string(raw), "secret") || w.record.TX != 12 {
			t.Fatal("retained private text or user data")
		}
		w.Close()
	}
}
func TestObservedWireRace(t *testing.T) {
	x, y := net.Pipe()
	defer x.Close()
	defer y.Close()
	w := &observedWire{Conn: x, start: time.Now(), record: newRecord()}
	done := make(chan bool)
	go func() { var b [1]byte; _, e := w.Read(b[:]); done <- e == nil }()
	y.Write([]byte{1})
	w.finish(true, nil)
	if !<-done || !w.record.Pinned || w.record.Code != "connected" {
		t.Fatal("incomplete")
	}
}
