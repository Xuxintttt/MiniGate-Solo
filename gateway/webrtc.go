package main

import "errors"

type webObservation struct {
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
