package main

import "errors"

type webObservation struct {
	Code, Tries                           int
	FirstMS, LastMS, Elapsed              int64
	Result, IP, TZ, Lang, Platform, Agent string
	Offset                                *int // UTC zero still requires a reported value.
	RTC, ICEState                         string
}

// No address, SDP, device identifier, random mDNS name or ICE transaction
// ever enters the status file. A window limit is not a gathering-complete event.
type iceReport struct {
	Candidate string `json:"candidate"`
	State     string `json:"state"`
	Path      string `json:"path"`
}

// A navigation failure before the page readback cannot supply an ICE
// result. Report that earlier failure accurately and still close the grant.
func (o webObservation) pageFailure(target string) error {
	if o.Result == "ok" || o.RTC != "" || o.IP != "" {
		return nil
	}
	problem, reason := "未取得有效页面", "validation"
	switch o.Result {
	case "timeout":
		problem, reason = "加载超时", "timeout"
	case "denied":
		switch o.Code {
		case -1001:
			problem, reason = "加载超时", "timeout"
		case -1200, -1201, -1202, -1203, -1204, -1205, -1206:
			problem, reason = "TLS 核验失败", "tls"
		case -1003, -1004, -1005, -1006, -1009:
			problem, reason = "连接未完成", "transport"
		}
	}
	label := "WebKit 出口页"
	if target == "compare" {
		label = "WebKit 对照页"
	}
	return &checkError{cause: errors.New(label + problem + "，保持阻断"), sample: checkSample{
		Target: target, Reason: reason, Attempts: o.Tries, Elapsed: o.Elapsed, FirstMS: o.FirstMS, LastMS: o.LastMS}}
}
func (o webObservation) settings(m machine, offset int) bool {
	return o.Result == "ok" && o.TZ == m.Zone && o.Offset != nil && *o.Offset == offset &&
		(o.Platform == "MacIntel" || o.Platform == "MacARM") && o.Agent == "webkit-mac"
}
func (o webObservation) validateRTC(receipts int) error {
	switch o.RTC {
	case "literal", "nonhost", "unexpected":
		return errors.New("WebRTC 候选异常，已锁定 · 出现明文地址、非主机候选或未知格式")
	case "none", "mdns":
	case "unavailable":
		return errors.New("WebKit 无法使用 WebRTC，缺少阻断证据")
	default:
		return errors.New("WebRTC 探针未返回有效结果")
	}
	if o.ICEState != "window" && o.ICEState != "complete" {
		return errors.New("WebRTC 收集状态不完整")
	}
	if receipts < 1 {
		return errors.New("缺少本轮 WebRTC STUN 拒绝记录")
	}
	return nil
}
func (o webObservation) candidateLabel() string {
	if o.RTC == "mdns" {
		return "仅 mDNS 名称"
	}
	return "观察期无候选"
}
func (o webObservation) report(initial bool) iceReport {
	path := "native"
	if initial {
		path = "diagnostic"
	}
	return iceReport{Candidate: o.RTC, State: o.ICEState, Path: path}
}
