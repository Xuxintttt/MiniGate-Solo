//go:build darwin || linux

package main

import (
	"os"
	"syscall"
)

func ownedApproval(st os.FileInfo) bool {
	raw, ok := st.Sys().(*syscall.Stat_t)
	return ok && raw.Uid == 0 && raw.Nlink == 1
}
