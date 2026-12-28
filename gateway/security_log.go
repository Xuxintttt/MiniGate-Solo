package main

// Transport observation only. No protocol decisions, raw peer text, credentials
// or application payloads are passed to the event log.
import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

// Only the main transport publishes connection progress, never background
// data channels. A stopped reporter cannot overwrite a later open status.
const (
	phaseTCP = iota
	phaseBanner
	phaseKey
	phaseAuth
)

func dialStatus(phase int32, elapsed int) string {
	labels := [...]string{"连接服务器 TCP", "等待 SSH 首字节", "核对 SSH 主机指纹", "指纹已核对，等待身份确认"}
	if phase < 0 || int(phase) >= len(labels) {
		phase = phaseTCP
	}
	return fmt.Sprintf("正在核验 · %s · %d 秒", labels[phase], elapsed)
}
func reportDial(ctx context.Context, r *dialRecord, emit func(string)) func() {
	r.phase = new(atomic.Int32)
	stop := make(chan struct{})
	done := make(chan struct{})
	began := time.Now()
	emit(dialStatus(phaseTCP, 0))
	go func() {
		defer close(done)
		t := time.NewTicker(time.Second)
		defer t.Stop()
		for {
			select {
			case <-stop:
				return
			case <-ctx.Done():
				return
			case <-t.C:
				emit(dialStatus(r.phase.Load(), int(time.Since(began)/time.Second)))
			}
		}
	}()
	return func() { close(stop); <-done }
}

type dialRecord struct {
	phase           *atomic.Int32
	PID             int
	At              int64
	Code            string
	TCP, SSH, First int64
	RX, TX          int
	Pinned          bool
	KeyMS, LimitMS  int64
	Link            *linkSample  `json:",omitempty"`
	Check           *checkSample `json:",omitempty"`
	conn            net.Conn
}

func newRecord() *dialRecord {
	return &dialRecord{PID: os.Getpid(), TCP: -1, SSH: -1, First: -1, KeyMS: -1, Code: "pending"}
}
func (r *dialRecord) publish() {
	// One snapshot at dial completion and an optional one on a failed check.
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
	mu       sync.Mutex
	done     atomic.Bool
	start    time.Time
	record   *dialRecord
	matched  int
	deadline time.Time
	parent   time.Time
}

// Only the connecting socket can get more time. Time without an inbound
// response is bounded even if the client keeps writing. No lease is extended.
const initialHandshake = 11 * time.Second

func progressBudget(elapsed time.Duration, received int, pinned bool) time.Duration {
	switch {
	case pinned:
		return min(20*time.Second, max(15*time.Second, elapsed+8*time.Second))
	case received >= 256:
		return min(16*time.Second, max(initialHandshake, elapsed+7*time.Second))
	case received > 0:
		return min(14*time.Second, max(initialHandshake, elapsed+5*time.Second))
	default:
		return initialHandshake
	}
}
func (w *observedWire) arm(ctx context.Context) error {
	w.parent, _ = ctx.Deadline()
	w.deadline = w.start.Add(initialHandshake)
	if !w.parent.IsZero() && w.deadline.After(w.parent) {
		w.deadline = w.parent
	}
	w.record.LimitMS = max(0, w.deadline.Sub(w.start).Milliseconds())
	return w.Conn.SetDeadline(w.deadline)
}

// Caller holds mu. A late read must never resurrect an expired deadline.
func (w *observedWire) progress(now time.Time) {
	if w.deadline.IsZero() || !now.Before(w.deadline) {
		return
	}
	next := w.start.Add(progressBudget(now.Sub(w.start), w.record.RX, w.record.KeyMS >= 0))
	if !w.parent.IsZero() && next.After(w.parent) {
		next = w.parent
	}
	if next.After(w.deadline) && w.Conn.SetDeadline(next) == nil {
		w.deadline = next
		w.record.LimitMS = next.Sub(w.start).Milliseconds()
	}
}
func (w *observedWire) acceptedKey() {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.done.Load() || w.record.KeyMS >= 0 {
		return
	}
	now := time.Now()
	w.record.KeyMS = now.Sub(w.start).Milliseconds()
	if w.record.phase != nil {
		w.record.phase.Store(phaseAuth)
	}
	w.progress(now)
}

func (w *observedWire) Read(b []byte) (int, error) {
	n, e := w.Conn.Read(b)
	if n > 0 && !w.done.Load() {
		w.mu.Lock()
		if !w.done.Load() {
			if w.record.First < 0 {
				w.record.First = time.Since(w.start).Milliseconds()
				if w.record.phase != nil {
					w.record.phase.CompareAndSwap(phaseBanner, phaseKey)
				}
			}
			w.record.RX += n
			w.progress(time.Now())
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
func (w *observedWire) Close() error {
	if !w.done.Load() {
		w.mu.Lock()
		if !w.done.Load() && w.record.Link == nil {
			w.record.Link = socketSample(w.Conn)
		}
		w.mu.Unlock()
	}
	return w.Conn.Close()
}
func (w *observedWire) expired(now time.Time) bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	return !w.deadline.IsZero() && !now.Before(w.deadline)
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
