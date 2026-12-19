//go:build !windows

package engine

import (
	"os"
	"os/exec"
)

func configureProcess(*exec.Cmd)        {}
func guardProcess(int) (func(), error)  { return nil, nil }
func signalProcess(process *os.Process) { _ = process.Signal(os.Interrupt) }
