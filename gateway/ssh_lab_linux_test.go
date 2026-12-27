//go:build linux

package main

// Integration fixture, never included in a shipping binary. The controller
// creates a pair of isolated network namespaces. No real SSH account is used.
// This fixture has no shell handler: the only requests it accepts are the
// bundled server program, the exact static proof, and the test source probe.
import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"errors"
	"fmt"
	"golang.org/x/crypto/ssh"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

const labHost = "9.9.9.9"
const labExit = "8.8.4.4"
const labBind = "192.168.49.21"

func labConfig() config {
	return config{Server: login{Host: labHost, Bind: labBind, Port: 22, User: "fixture", Secret: "synthetic-lab-only"}, Target: labExit, Country: "KR", Mode: "cage"}
}
func labGuard(t *testing.T) (string, string) {
	role := os.Getenv("MG_LAB_ROLE")
	if role == "" {
		t.Skip("only run by tests/server_ssh.py")
	}
	root := os.Getenv("MG_LAB_ROOT")
	ns, err := os.Readlink("/proc/self/ns/net")
	parent, _ := os.Readlink("/proc/1/ns/net")
	if err != nil || ns == parent || ns != os.Getenv("MG_LAB_NAMESPACE") || !regexp.MustCompile("^/run/mg-qa-[a-z0-9_]+$").MatchString(root) {
		t.Fatal("namespace check")
	}
	nics, err := net.Interfaces()
	if err != nil || len(nics) != 2 {
		t.Fatal("unexpected network")
	}
	for _, nic := range nics {
		if nic.Name != "lo" && nic.Name != "ens18" && nic.Name != "mac-lab" {
			t.Fatal("not the fixture")
		}
	}
	return root, role
}

func labExec(root, cmd string, src []byte) ([]byte, error) {
	var p *exec.Cmd
	if cmd == proofCommand && len(src) == 0 {
		name := filepath.Base(root) + "-guard.service"
		readback := strings.ReplaceAll(proofCommand, "cage-residential.service", name)
		readback = strings.ReplaceAll(readback, " = enabled ]", " = enabled-runtime ]")
		p = exec.Command("/bin/sh", "-c", readback)
	} else {
		if !bytes.Equal(src, serverPolicy) {
			return nil, errors.New("not the fixture")
		}
		c := labConfig()
		fields := strings.Fields(cmd)
		if len(fields) < 3 {
			return nil, errSettings
		}
		allowed := ""
		for _, v := range []string{"inspect", "stage", "verify", "confirm"} {
			hash := ""
			if v == "stage" {
				c.Enrollment = fields[len(fields)-2]
				hash = fields[len(fields)-1]
			}
			if v == "verify" || v == "confirm" {
				c.Enrollment = fields[len(fields)-1]
			}
			want, e := serverInvocation(c, v, hash)
			if e == nil && want == cmd {
				allowed = want
				break
			}
		}
		if allowed == "" {
			return nil, errSettings
		}
		// Reconstruct a fixed command from validated values and feed only the
		// local, namespaced fixture script. Never execute incoming command text.
		body, err := os.ReadFile(filepath.Join(root, "policy.py"))
		if err != nil {
			return nil, err
		}
		p = exec.Command("/bin/sh", "-c", allowed)
		p.Stdin = bytes.NewReader(body)
	}
	p.Env = []string{"PATH=/usr/sbin:/usr/bin:/sbin:/bin", "SSH_CONNECTION=" + labBind + " 46000 " + labHost + " 22"}
	return p.Output()
}

func serveFixture(t *testing.T, root string) {
	_, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	signer, e := ssh.NewSignerFromKey(priv)
	if e != nil {
		t.Fatal(e)
	}
	cfg := &ssh.ServerConfig{PasswordCallback: func(meta ssh.ConnMetadata, pass []byte) (*ssh.Permissions, error) {
		if meta.User() != "fixture" || !bytes.Equal(pass, []byte(labConfig().Server.Secret)) {
			return nil, errors.New("denied")
		}
		f, er := os.OpenFile(filepath.Join(root, "auth"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0600)
		if er != nil {
			return nil, er
		}
		f.WriteString("1")
		f.Close()
		return nil, nil
	}}
	cfg.AddHostKey(signer)
	ln, e := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.ParseIP(labHost), Port: 22})
	if e != nil {
		t.Fatal(e)
	}
	defer ln.Close()
	ln.SetDeadline(time.Now().Add(120 * time.Second))
	if e := os.WriteFile(filepath.Join(root, "pin"), []byte(ssh.FingerprintSHA256(signer.PublicKey())), 0600); e != nil {
		t.Fatal(e)
	}
	for {
		raw, e := ln.Accept()
		if e != nil {
			return
		}
		go func() {
			defer raw.Close()
			raw.SetDeadline(time.Now().Add(85 * time.Second))
			server, chans, reqs, e := ssh.NewServerConn(raw, cfg)
			if e != nil {
				return
			}
			defer server.Close()
			go ssh.DiscardRequests(reqs)
			for ch := range chans {
				if ch.ChannelType() == "direct-tcpip" {
					if _, e := os.Stat(filepath.Join(root, "deny-forward")); e == nil {
						ch.Reject(ssh.Prohibited, "prohibited")
						continue
					}
					var req struct {
						Host       string
						Port       uint32
						Origin     string
						OriginPort uint32
					}
					if ssh.Unmarshal(ch.ExtraData(), &req) != nil || req.Host != "1.1.1.1" || req.Port != 443 {
						ch.Reject(ssh.Prohibited, "not allowed")
						continue
					}
					link, err := net.DialTimeout("tcp4", "1.1.1.1:443", 3*time.Second)
					if err != nil {
						ch.Reject(ssh.ConnectionFailed, "probe failed")
						continue
					}
					link.SetDeadline(time.Now().Add(time.Second * 6))
					channel, requests, err := ch.Accept()
					if err != nil {
						link.Close()
						continue
					}
					go ssh.DiscardRequests(requests)
					go func() { defer link.Close(); defer channel.Close(); go io.Copy(link, channel); io.Copy(channel, link) }()
					continue
				}
				if ch.ChannelType() != "session" {
					ch.Reject(ssh.Prohibited, "not allowed")
					continue
				}
				channel, requests, err := ch.Accept()
				if err != nil {
					continue
				}
				go func() {
					defer channel.Close()
					req, open := <-requests
					if !open || req.Type != "exec" {
						return
					}
					var data struct{ Cmd string }
					if ssh.Unmarshal(req.Payload, &data) != nil {
						return
					}
					req.Reply(true, nil)
					payload, er := io.ReadAll(io.LimitReader(channel, 131073))
					if er != nil {
						return
					}
					out, er := labExec(root, data.Cmd, payload)
					status := uint32(0)
					if er != nil {
						status = 1
					}
					channel.Write(out)
					channel.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{status}))
				}()
			}
		}()
	}
}

func runFixture(t *testing.T, root string) {
	pin, e := os.ReadFile(filepath.Join(root, "pin"))
	if e != nil {
		t.Fatal(e)
	}
	c := labConfig()
	ctx, cancel := context.WithTimeout(context.Background(), 75*time.Second)
	defer cancel()
	// A mismatched pin and an explicit cancellation must both precede auth.
	_, err := reviewServer(ctx, c, "different", func(setupEvent) bool { t.Fatal("mismatch prompted instead of failing"); return false })
	if err == nil {
		t.Fatal("unexpected host accepted")
	}
	_, err = reviewServer(ctx, c, "", func(setupEvent) bool { return false })
	if !errors.Is(err, errCancelSetup) {
		t.Fatal("cancellation", err)
	}
	if _, err = os.Stat(filepath.Join(root, "auth")); !os.IsNotExist(err) {
		t.Fatal("password transmitted too early")
	}
	fmt.Println("PASS host change and fingerprint cancellation before password")
	if err = os.WriteFile(filepath.Join(root, "deny-forward"), []byte("test"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := reviewServer(ctx, c, string(pin), func(e setupEvent) bool {
		if e.Kind == "plan" {
			t.Fatal("allowed plan without forwarding")
		}
		return true
	}); err == nil || !strings.Contains(err.Error(), "TCP 转发") {
		t.Fatal("wrong error for disabled forwarding", err)
	}
	if err = os.Remove(filepath.Join(root, "deny-forward")); err != nil {
		t.Fatal(err)
	}
	fmt.Println("PASS SSH forwarding refusal detected before install")
	prompts := []string{}
	approved, err := reviewServer(ctx, c, "", func(e setupEvent) bool {
		prompts = append(prompts, e.Kind)
		if e.Kind == "fingerprint" {
			return string(pin) == e.Key
		}
		return e.Kind == "plan" && !e.Existing && e.NIC == "ens18" && !e.Package
	})
	if err != nil || strings.Join(prompts, " ") != "fingerprint plan" || !idRx.MatchString(approved.Tx) {
		t.Fatal("preflight", err, prompts)
	}
	c.Server.Key = approved.Key
	c.Enrollment = approved.Tx
	sub, stop := context.WithTimeout(ctx, 25*time.Second)
	client, err := connect(sub, c.Server)
	if err != nil {
		t.Fatal(err)
	}
	_, err = c.serverStep(sub, client, "stage", approved.Hash)
	client.Close()
	stop()
	if err != nil {
		t.Fatal("stage", err)
	}
	fmt.Println("PASS explicit preflight and staging over encrypted SSH")
	fresh, err := connect(ctx, c.Server)
	if err != nil {
		t.Fatal("independent management reconnect", err)
	}
	defer fresh.Close()
	if err = c.checkEnrollment(ctx, fresh, false); err != nil {
		t.Fatal("candidate", err)
	}
	if err = c.serverProof(ctx, fresh); err != nil {
		t.Fatal("proof", err)
	}
	echo, err := fresh.DialContext(ctx, "tcp", "1.1.1.1:443")
	if err != nil {
		t.Fatal("controlled stream", err)
	}
	seen, err := io.ReadAll(io.LimitReader(echo, 64))
	echo.Close()
	if err != nil || string(seen) != labExit {
		t.Fatal("wrong source on actual packets", string(seen), err)
	}
	fmt.Println("PASS independent SSH reconnect, server proof and egress observed by isolated peer")
	if err = c.checkEnrollment(ctx, fresh, true); err != nil {
		t.Fatal("commit", err)
	}
	if err = c.checkEnrollment(ctx, fresh, true); err != nil {
		t.Fatal("repeat commit", err)
	}
	approved, err = reviewServer(ctx, c, c.Server.Key, func(e setupEvent) bool { return e.Kind == "fingerprint" || e.Existing })
	if err != nil || approved.Tx != "" || approved.Hash != "" {
		t.Fatal("idempotent preflight", err)
	}
	fmt.Println("PASS typed confirmation and read-only reuse")
}

func TestSSHNamespace(t *testing.T) {
	root, role := labGuard(t)
	if role == "server" {
		serveFixture(t, root)
		return
	}
	if role != "client" {
		t.Fatal("wrong role")
	}
	runFixture(t, root)
}
