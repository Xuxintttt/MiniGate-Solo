//go:build !darwin

package main

import "net"

func socketSample(net.Conn) *linkSample { return nil }
