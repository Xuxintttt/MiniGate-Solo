package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
	"gvisor.dev/gvisor/pkg/tcpip/transport/udp"
	"gvisor.dev/gvisor/pkg/waiter"
	"io"
	"net"
	"net/netip"
	"time"
)

func (g *relay) send(b []byte) error {
	if len(b) > 16384 || len(b) == 0 {
		return net.ErrClosed
	}
	g.write.Lock()
	defer g.write.Unlock()
	_, e := g.pipe.Write(append(binary.BigEndian.AppendUint16(nil, uint16(len(b))), b...))
	return e
}
func (g *relay) notify(msg any) error {
	b, err := json.Marshal(msg)
	if err != nil || len(b) == 0 || len(b) > 16384 || g.control == nil {
		return net.ErrClosed
	}
	g.controlWrite.Lock()
	defer g.controlWrite.Unlock()
	raw := append(binary.BigEndian.AppendUint16(nil, uint16(len(b))), b...)
	n, err := g.control.Write(raw)
	if err == nil && n != len(raw) {
		return io.ErrShortWrite
	}
	return err
}
func (g *relay) acceptTCP(r *tcp.ForwarderRequest) {
	id := r.ID()
	dst := id.LocalAddress.String()
	p := id.LocalPort
	local := dst == dnsIP && (p == 8080 || p == 53)
	if id.RemoteAddress.String() != source || (!local && (!g.available() || !g.cfg.permitted(dst, p))) {
		if p == 53 || p == 853 {
			g.DirectDNS.Add(1)
			g.noteDeniedDNS(dst, p, true)
		}
		if dst == dnsIP && p != 53 && p != 8080 {
			g.Management.Add(1)
		}
		g.Other.Add(1)
		r.Complete(true)
		return
	}
	var q waiter.Queue
	ep, e := r.CreateEndpoint(&q)
	r.Complete(e != nil)
	if e != nil {
		return
	}
	c := gonet.NewTCPConn(&q, ep)
	defer c.Close()
	if local {
		if p == 8080 {
			g.diagnostic(c)
			return
		}
		var b [2]byte
		for i := 0; i < 32; i++ {
			c.SetDeadline(time.Now().Add(12 * time.Second))
			if _, e := io.ReadFull(c, b[:]); e != nil {
				return
			}
			n := binary.BigEndian.Uint16(b[:])
			if n > 4096 {
				return
			}
			query := make([]byte, n)
			if _, e := io.ReadFull(c, query); e != nil {
				return
			}
			res := g.dnsReply(query, true)
			if res == nil {
				return
			}
			c.Write(append(binary.BigEndian.AppendUint16(nil, uint16(len(res))), res...))
		}
		return
	}
	ctx, cancel := context.WithTimeout(g.ctx, 15*time.Second)
	defer cancel()
	up, closeUp, err := g.dial(ctx, fmt.Sprintf("%s:%d", dst, p))
	if err != nil {
		return
	}
	defer closeUp()
	defer up.Close()
	g.Flows.Add(1)
	g.activeFlows.Add(1)
	defer g.activeFlows.Add(-1)
	g.splice(c, c, up)
}
func (g *relay) acceptPacket(b []byte) bool {
	if len(b) < 20 || len(b) > 1420 || b[0]>>4 != 4 {
		if len(b) > 0 && b[0]>>4 == 6 {
			g.IPv6.Add(1)
		}
		return false
	}
	if binary.BigEndian.Uint16(b[2:4]) != uint16(len(b)) || b[0] != 0x45 || binary.BigEndian.Uint16(b[6:8])&0x3fff != 0 || netip.AddrFrom4([4]byte(b[12:16])).String() != source {
		return false
	}
	if b[9] == 6 {
		return true
	}
	if b[9] != 17 || len(b) < 28 {
		return false
	}
	dst := netip.AddrFrom4([4]byte(b[16:20])).String()
	port := binary.BigEndian.Uint16(b[22:24])
	if dst == dnsIP && port == 53 {
		return true
	}
	g.UDP.Add(1)
	// Count a denial on every UDP port, but only well-formed datagrams
	// may supply protocol evidence. Never forward a packet from this branch.
	if int(binary.BigEndian.Uint16(b[24:26])) != len(b)-20 {
		return false
	}
	if port == 53 || port == 853 {
		g.DirectDNS.Add(1)
		g.noteDeniedDNS(dst, port, false)
	}
	g.countUDP(dst, port, b[28:])
	return false
}
func (g *relay) network(reader io.Reader, evidence chan<- audit) {
	s := stack.New(stack.Options{NetworkProtocols: []stack.NetworkProtocolFactory{ipv4.NewProtocol}, TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol, udp.NewProtocol}})
	nic := channel.New(4096, 1420, "")
	defer func() { s.Close(); nic.Close() }()
	defer g.fail("Mac 数据连接已关闭")
	if s.CreateNIC(1, nic) != nil || s.SetPromiscuousMode(1, true) != nil || s.SetSpoofing(1, true) != nil {
		return
	}
	addr := tcpip.AddrFrom4(netip.MustParseAddr(dnsIP).As4())
	if s.AddProtocolAddress(1, tcpip.ProtocolAddress{Protocol: ipv4.ProtocolNumber, AddressWithPrefix: addr.WithPrefix()}, stack.AddressProperties{}) != nil {
		return
	}
	s.SetRouteTable([]tcpip.Route{{Destination: header.IPv4EmptySubnet, NIC: 1}})
	f := tcp.NewForwarder(s, 0, 512, g.acceptTCP)
	s.SetTransportProtocolHandler(tcp.ProtocolNumber, f.HandlePacket)
	dns, e := gonet.DialUDP(s, &tcpip.FullAddress{NIC: 1, Addr: addr, Port: 53}, nil, ipv4.ProtocolNumber)
	if e != nil {
		return
	}
	defer dns.Close()
	go func() {
		sem := make(chan bool, 96)
		for {
			buf := make([]byte, 4097)
			n, a, e := dns.ReadFrom(buf)
			if e != nil {
				return
			}
			select {
			case sem <- true:
				go func() {
					defer func() { <-sem }()
					if res := g.answer(buf[:n]); len(res) > 0 {
						dns.WriteTo(res, a)
					}
				}()
			default:
			}
		}
	}()
	go func() {
		for {
			p := nic.ReadContext(g.ctx)
			if p == nil {
				return
			}
			v := p.ToView()
			p.DecRef()
			err := g.send(v.AsSlice())
			v.Release()
			if err != nil {
				g.fail("Mac 传输停止")
				return
			}
		}
	}()
	r := bufio.NewReaderSize(reader, 65536)
	var size [2]byte
	for g.ctx.Err() == nil {
		if _, e := io.ReadFull(r, size[:]); e != nil {
			return
		}
		n := int(binary.BigEndian.Uint16(size[:]))
		if n < 1 || n > 16384 {
			return
		}
		b := make([]byte, n)
		if _, e := io.ReadFull(r, b); e != nil {
			return
		}
		if b[0] == '!' {
			var x audit
			if json.Unmarshal(b[1:], &x) != nil {
				return
			}
			if x.Ready {
				continue
			}
			if err := g.record(x); err != nil {
				g.fail(err.Error())
				return
			}
			if x.Proof != "" {
				select {
				case g.receipts <- x:
				default:
					g.fail("现场确认队列已过期")
					return
				}
			}
			select {
			case evidence <- x:
			default:
			}
		} else if g.mode.Load() == opened && !g.available() {
			g.fail("授权或防火墙证据已过期")
			return
		} else if g.acceptPacket(b) {
			p := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(b)})
			nic.InjectInbound(ipv4.ProtocolNumber, p)
			p.DecRef()
		}
	}
}
