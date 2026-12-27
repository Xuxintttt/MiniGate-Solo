package main

import (
	"encoding/json"
	"errors"
	"github.com/miekg/dns"
	"net/netip"
	"os"
	"sort"
	"strings"
	"sync"
)

// No browsing history or raw DNS logs. This volatile, root-only set contains
// only filtered IPv4 destinations of the managed client for the current session.
const peerPath = "/private/var/run/minigate-solo.peers"

var peerLock sync.Mutex

func managedName(name string) bool {
	host := strings.TrimSuffix(strings.ToLower(name), ".")
	for _, d := range []string{"claude.ai", "claude.com", "claudeusercontent.com", "claude.site", "anthropic.com", "claudeusercontent.net"} {
		if host == d || strings.HasSuffix(host, "."+d) {
			return true
		}
	}
	return false
}
func observedAddresses(records []dns.RR) []string {
	var values []string
	for _, answer := range records {
		switch v := answer.(type) {
		case *dns.A:
			values = append(values, v.A.String())
		case *dns.HTTPS:
			for _, k := range v.Value {
				if hint, ok := k.(*dns.SVCBIPv4Hint); ok {
					for _, ip := range hint.Hint {
						values = append(values, ip.String())
					}
				}
			}
		}
	}
	return values
}
func retainPeers(path string, values []string) error {
	if len(values) == 0 {
		return nil
	}
	peerLock.Lock()
	defer peerLock.Unlock()
	var old []string
	raw, e := os.ReadFile(path)
	if e != nil && !os.IsNotExist(e) {
		return e
	}
	if e == nil && (len(raw) > 65536 || json.Unmarshal(raw, &old) != nil) {
		return errors.New("peer record")
	}
	seen := map[string]bool{}
	list := []string{}
	for _, s := range append(old, values...) {
		a, err := netip.ParseAddr(s)
		if err != nil || !a.Is4() || !a.IsGlobalUnicast() || a.IsPrivate() || a.String() != s {
			return errors.New("peer address")
		}
		if !seen[s] {
			list = append(list, s)
			seen[s] = true
		}
		if len(list) > 1024 {
			return errors.New("peer capacity")
		}
	}
	if len(list) == len(old) {
		return nil
	}
	sort.Strings(list)
	data, e := json.Marshal(list)
	if e != nil {
		return e
	}
	if e = os.WriteFile(path+".tmp", data, 0600); e != nil {
		return e
	}
	return os.Rename(path+".tmp", path)
}
