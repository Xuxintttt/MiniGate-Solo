//go:build darwin

package main

import (
	"net"

	"golang.org/x/sys/unix"
)

// The existing control socket only. No active traffic, payloads or addresses.
func socketSample(c net.Conn) *linkSample {
	tcp, ok := c.(*net.TCPConn)
	if !ok {
		return nil
	}
	raw, err := tcp.SyscallConn()
	if err != nil {
		return nil
	}
	var info *unix.TCPConnectionInfo
	if raw.Control(func(fd uintptr) {
		info, _ = unix.GetsockoptTCPConnectionInfo(int(fd), unix.IPPROTO_TCP, unix.TCP_CONNECTION_INFO)
	}) != nil || info == nil {
		return nil
	}
	return &linkSample{RTT: int64(info.Srtt), Retrans: info.Txretransmitpackets, Packets: info.Txpackets}
}
