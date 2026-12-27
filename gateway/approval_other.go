//go:build !darwin && !linux

package main

import "os"

func ownedApproval(st os.FileInfo) bool { return false }
