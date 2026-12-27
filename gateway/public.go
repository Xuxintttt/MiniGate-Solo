package main

import (
	"net/netip"
	"strings"
)

func publicHost(h string) bool {
	h = strings.TrimSuffix(strings.ToLower(h), ".")
	if a, e := netip.ParseAddr(h); e == nil {
		if !a.Is4() {
			return false
		}
		if !a.Is4() || a.IsPrivate() || !a.IsGlobalUnicast() || a.IsLoopback() {
			return false
		}
		for _, s := range []string{"0.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16", "198.18.0.0/15", "240.0.0.0/4", "192.0.2.0/24", "198.51.100.0/24", "203.0.113.0/24", "192.0.0.0/24", "192.88.99.0/24"} {
			if netip.MustParsePrefix(s).Contains(a) {
				return false
			}
		}
		return true
	}
	if len(h) < 4 || len(h) > 253 || !strings.Contains(h, ".") {
		return false
	}
	for _, s := range []string{".lan", ".local", ".localhost", ".internal", ".home", ".invalid", ".arpa", ".test"} {
		if strings.HasSuffix(h, s) {
			return false
		}
	}
	last := h[strings.LastIndexByte(h, '.')+1:]
	if len(last) < 2 || last[0] < 'a' || last[0] > 'z' {
		return false
	}
	for _, l := range strings.Split(h, ".") {
		if len(l) == 0 || len(l) > 63 || l[0] == '-' || l[len(l)-1] == '-' {
			return false
		}
		for _, v := range l {
			if !(v == '-' || v >= 'a' && v <= 'z' || v >= '0' && v <= '9') {
				return false
			}
		}
	}
	return true
}
