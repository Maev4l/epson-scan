package cmd

import (
	"fmt"

	"github.com/spf13/cobra"

	"github.com/maev4l/epson-scanner/packages/escan/internal/esci"
)

var infoCmd = &cobra.Command{
	Use:   "info",
	Short: "Show the scanner's identity and capabilities",
	Args:  cobra.NoArgs,
	RunE: func(cmd *cobra.Command, _ []string) error {
		c, err := loadConfig(cmd)
		if err != nil {
			return err
		}
		conn, err := dial(c)
		if err != nil {
			return err
		}
		defer func() { _ = conn.Close() }()

		d, err := esci.Identify(conn)
		if err != nil {
			return err
		}
		_, err = fmt.Fprintf(cmd.OutOrStdout(),
			"Host:          %s\nProduct:       %s\nCommand level: %s\n"+
				"Optical DPI:   %d (range %d-%d)\nFlatbed:       %.1f x %.1f mm\nResolutions:   %v\n",
			c.Host, d.Product, d.CommandLevel, d.OpticalDPI, d.MinDPI, d.MaxDPI,
			d.WidthMM(), d.HeightMM(), esci.Resolutions)
		return err
	},
}
