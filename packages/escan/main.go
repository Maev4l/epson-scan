// Command escan scans from an Epson PX710W multifunction printer over the
// network, without Epson's drivers.
package main

import (
	"os"

	"github.com/maev4l/epson-scanner/packages/escan/cmd"
)

func main() {
	os.Exit(cmd.Execute())
}
