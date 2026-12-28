package main

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"strings"
	"sync/atomic"
)

// Each relay owns its transports. Never use a control or DNS session for
// application streams, never share a transport across a grant revocation.
// SSH direct-tcpip channels retain independent destinations and end-to-end TLS.
type dataSSH interface {
	DialContext(context.Context, string, string) (net.Conn, error)
	Close() error
	Wait() error
}
type dataConnector func(context.Context) (dataSSH, error)
type dataSession struct {
	ssh   dataSSH
	ended atomic.Bool
}
type dataLink struct {
	lock    chan struct{}
	session *dataSession
}

func (g *relay) verifiedDataSSH(ctx context.Context) (dataSSH, error) {
	s, err := connectObserved(ctx, g.cfg.Server, newRecord())
	if err != nil {
		if strings.Contains(err.Error(), "公钥") || strings.Contains(err.Error(), "身份") {
			g.fail(err.Error())
		}
		return nil, err
	}
	// New data transports must prove the same server-side rules as the
	// independent control transport, before any application data can flow.
	stop := context.AfterFunc(ctx, func() { s.Close() })
	defer stop()
	if err = g.cfg.serverProof(ctx, s); err != nil {
		s.Close()
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		g.fail(err.Error())
		return nil, err
	}
	return s, nil
}

func (g *relay) acquireLink(ctx context.Context, l *dataLink) (*dataSession, error) {
	select {
	case l.lock <- struct{}{}:
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-g.ctx.Done():
		return nil, net.ErrClosed
	}
	defer func() { <-l.lock }()
	if !g.available() || ctx.Err() != nil {
		return nil, net.ErrClosed
	}
	if old := l.session; old != nil && !old.ended.Load() {
		return old, nil
	}
	s, e := g.dataConnect(ctx)
	if e != nil {
		return nil, e
	}
	if !g.available() || ctx.Err() != nil {
		s.Close()
		return nil, net.ErrClosed
	}
	session := &dataSession{ssh: s}
	g.linkStarts.Add(1)
	l.session = session
	stop := context.AfterFunc(g.ctx, func() { s.Close() })
	go func() {
		_ = s.Wait()
		session.ended.Store(true)
		stop()
	}()
	return session, nil
}

func (g *relay) dial(ctx context.Context, addr string) (net.Conn, func(), error) {
	return g.dialWithRetry(ctx, addr, g.openFlow)
}
func (g *relay) openFlow(ctx context.Context, addr string) (net.Conn, func(), error) {
	dst, err := netip.ParseAddrPort(addr)
	if err != nil || dst.String() != addr || !g.cfg.permitted(dst.Addr().String(), dst.Port()) || !g.available() {
		return nil, nil, net.ErrClosed
	}
	select {
	case g.channels <- struct{}{}:
	case <-ctx.Done():
		return nil, nil, ctx.Err()
	case <-g.ctx.Done():
		return nil, nil, net.ErrClosed
	}
	defer func() { <-g.channels }()
	l := &g.links[(g.nextLink.Add(1)-1)%uint64(len(g.links))]
	s, e := g.acquireLink(ctx, l)
	if e != nil {
		return nil, nil, e
	}
	if !g.available() || ctx.Err() != nil {
		return nil, nil, net.ErrClosed
	}
	c, e := s.ssh.DialContext(ctx, "tcp", addr)
	if e != nil {
		// Only the failing channel fails. An ordinary refused destination
		// cannot tear down other active streams or force a direct fallback.
		if transientTransport(e) || errors.Is(e, net.ErrClosed) {
			return nil, nil, errConnectTransient
		}
		return nil, nil, net.ErrClosed
	}
	if !g.available() || ctx.Err() != nil {
		c.Close()
		return nil, nil, net.ErrClosed
	}
	// The caller closes this channel. The relay owns the parent transport.
	return c, func() {}, nil
}
