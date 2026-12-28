package main

import (
	"errors"
	"strings"
	"testing"
)

func TestWebFailureNeverSuppliesICE(t *testing.T) {
	for _, tc := range []struct {
		result string
		code   int
		want   string
	}{
		{"denied", -1001, "timeout"}, {"timeout", 0, "timeout"}, {"denied", -1202, "tls"},
		{"denied", -1005, "transport"}, {"private-data", 0, "validation"}, {"denied", -1003, "transport"},
	} {
		w := webObservation{Result: tc.result, Code: tc.code, Tries: 2, Elapsed: 1200, FirstMS: 600, LastMS: 350}
		e := w.pageFailure("web")
		var r *checkError
		if !errors.As(e, &r) || r.sample.Reason != tc.want || r.sample.Target != "web" || r.sample.Attempts != 2 || r.sample.LastMS != 350 || strings.Contains(e.Error(), "private-data") {
			t.Fatal(tc, e)
		}
		if w.validateRTC(1) == nil {
			t.Fatal("navigation substituted for RTC")
		}
	}
	for _, v := range []webObservation{{Result: "ok"}, {RTC: "literal"}, {RTC: "nonhost"}, {RTC: "error"}, {Result: "timeout", IP: "example"}} {
		if v.pageFailure("web") != nil || v.validateRTC(3) == nil {
			t.Fatal("masked invalid ICE", v)
		}
	}
}
