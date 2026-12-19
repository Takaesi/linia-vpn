package main

import (
	"fmt"
	"os"

	"linia.dev/windows/internal/system"
)

func main() {
	var err error
	switch {
	case len(os.Args) == 2 && os.Args[1] == "--install":
		err = system.Install()
	case len(os.Args) == 2 && os.Args[1] == "--remove":
		err = system.Remove()
	case len(os.Args) == 3 && os.Args[1] == "--service":
		err = system.Run(os.Args[2])
	default:
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
