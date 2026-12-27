package main

// Transport observation only. No protocol decisions, raw peer text, credentials
// or application payloads are passed to the event log.
import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

type dialRecord struct {
	PID             int
	At              int64
	Code            string
	TCP, SSH, First int64
	RX, TX          int
	Pinned          bool
}

func newRecord() *dialRecord {
	return &dialRecord{PID: os.Getpid(), TCP: -1, SSH: -1, First: -1, Code: "pending"}
}
func (r *dialRecord) publish() {
	// One small snapshot per main transport, never in a traffic processing loop.
	if r == nil {
		return
	}
	r.At = time.Now().Unix()
	b, err := json.Marshal(r)
	if err != nil {
		return
	}
	path := "/private/var/run/minigate-solo.attempt"
	if os.WriteFile(path+".new", b, 0600) == nil {
		_ = os.Rename(path+".new", path)
	}
}
func transportFailure(phase string, e error) string {
	var ne net.Error
	switch {
	case errors.Is(e, context.Canceled):
		return "cancelled"
	case errors.Is(e, context.DeadlineExceeded) || (errors.As(e, &ne) && ne.Timeout()):
		return phase + "_timeout"
	case errors.Is(e, syscall.ECONNREFUSED):
		return phase + "_refused"
	case errors.Is(e, syscall.ENETUNREACH) || errors.Is(e, syscall.EHOSTUNREACH) || errors.Is(e, syscall.ENETDOWN) || errors.Is(e, syscall.EADDRNOTAVAIL):
		return "unreachable"
	case errors.Is(e, syscall.ECONNRESET) || errors.Is(e, syscall.EPIPE) || errors.Is(e, syscall.ECONNABORTED):
		return phase + "_reset"
	case errors.Is(e, io.EOF) || errors.Is(e, io.ErrUnexpectedEOF):
		return phase + "_eof"
	}
	return phase + "_other"
}

// Pre-authentication banners are untrusted. Match the exact known line in a
// streaming comparison without retaining bytes. It is only a congestion hint.
const limitNotice = "Exceeded MaxStartups\r\n"

type observedWire struct {
	net.Conn
	mu      sync.Mutex
	done    atomic.Bool
	start   time.Time
	record  *dialRecord
	matched int
}

func (w *observedWire) Read(b []byte) (int, error) {
	n, e := w.Conn.Read(b)
	if n > 0 && !w.done.Load() {
		w.mu.Lock()
		if !w.done.Load() {
			if w.record.First < 0 {
				w.record.First = time.Since(w.start).Milliseconds()
			}
			w.record.RX += n
			for _, ch := range b[:n] {
				if w.matched < 0 || w.matched == len(limitNotice) {
					break
				}
				if ch != limitNotice[w.matched] {
					w.matched = -1
					break
				}
				w.matched++
			}
		}
		w.mu.Unlock()
	}
	return n, e
}
func (w *observedWire) Write(b []byte) (int, error) {
	n, e := w.Conn.Write(b)
	if n > 0 && !w.done.Load() {
		w.mu.Lock()
		if !w.done.Load() {
			w.record.TX += n
		}
		w.mu.Unlock()
	}
	return n, e
}
func (w *observedWire) finish(pinned bool, err error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.done.Store(true)
	w.record.Pinned = pinned
	w.record.SSH = time.Since(w.start).Milliseconds()
	if err == nil {
		w.record.Code = "connected"
		return
	}
	w.record.Code = transportFailure("ssh", err)
	if !pinned && w.matched == len(limitNotice) && w.record.RX == len(limitNotice) {
		w.record.Code = "limit_hint"
	}
}
