package cmd

import (
	"context"
	"errors"
	"fmt"
	"math"
	"os"
	"os/signal"
	"slices"
	"syscall"
	"time"

	"github.com/rs/zerolog/log"
	"github.com/spf13/cobra"

	"github.com/maev4l/epson-scanner/packages/escan/internal/esci"
	"github.com/maev4l/epson-scanner/packages/escan/internal/output"
)

// paperSizes in millimetres. "full" is resolved against the device's bed.
var paperSizes = map[string][2]float64{
	"a4":     {210, 297},
	"a5":     {148, 210},
	"a6":     {105, 148},
	"letter": {215.9, 279.4},
}

var scanCmd = &cobra.Command{
	Use:   "scan [output.pdf|.jpg|.png]",
	Short: "Scan the flatbed to a file",
	Long: "Scan the flatbed to a file. The format follows the extension; without an " +
		"argument the scan is saved as scan-<date>-<time>.pdf in the current directory.\n" +
		"Press Ctrl-C to stop a scan: the scanner is told to cancel and the head returns home.",
	Args: cobra.MaximumNArgs(1),
	RunE: runScan,
}

func init() {
	f := scanCmd.Flags()
	f.Int("dpi", 300, fmt.Sprintf("resolution, one of %v", esci.Resolutions))
	f.String("mode", "color", "color or gray")
	f.String("paper", "a4", "area to scan from the top-left corner: a4, a5, a6, letter or full")
	f.Float64("width", 0, "custom area width in mm (overrides --paper)")
	f.Float64("height", 0, "custom area height in mm (overrides --paper)")
	f.Float64("gamma", 2.2, "gamma applied by the scanner (1.0 = linear sensor data)")
	f.Int("quality", 85, "JPEG quality for .jpg and .pdf output (1-100)")
}

func runScan(cmd *cobra.Command, args []string) error {
	c, err := loadConfig(cmd)
	if err != nil {
		return err
	}
	path := fmt.Sprintf("scan-%s.pdf", time.Now().Format("20060102-150405"))
	if len(args) == 1 {
		path = args[0]
	}
	format, err := output.FormatFromPath(path)
	if err != nil {
		return err
	}
	if !slices.Contains(esci.Resolutions, c.DPI) {
		return fmt.Errorf("unsupported --dpi %d, choose one of %v", c.DPI, esci.Resolutions)
	}
	if c.Mode != "color" && c.Mode != "gray" {
		return fmt.Errorf("unsupported --mode %q, choose color or gray", c.Mode)
	}
	if c.Gamma <= 0 || c.Quality < 1 || c.Quality > 100 {
		return errors.New("--gamma must be > 0 and --quality between 1 and 100")
	}

	conn, err := dial(c)
	if err != nil {
		return err
	}
	defer func() { _ = conn.Close() }()

	dev, err := esci.Identify(conn)
	if err != nil {
		return err
	}
	p, err := scanParams(c, dev)
	if err != nil {
		return err
	}

	// Ctrl-C cancels the context; the scan loop then sends CAN so the scanner
	// stops cleanly instead of waiting for a dropped connection to time out.
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	log.Info().Int("dpi", p.DPI).Str("mode", c.Mode).
		Str("area", fmt.Sprintf("%dx%d px", p.Width, p.Height)).Msg("scanning (the lamp may need to warm up)")
	started := time.Now()
	data := make([]byte, 0, p.Width*p.Height*p.BytesPerPixel())
	lastPct := -1
	err = esci.Scan(ctx, conn, p,
		func(rows []byte) error { data = append(data, rows...); return nil },
		func(done, total int) {
			if pct := done * 100 / total; pct/10 != lastPct/10 {
				lastPct = pct
				log.Info().Msgf("%d%%", pct)
			}
		})
	if err != nil {
		return err
	}
	log.Info().Str("took", time.Since(started).Round(time.Second).String()).Msg("scan complete")

	img, err := output.NewImage(data, p.Width, p.BytesPerPixel())
	if err != nil {
		return err
	}
	if err := output.WriteFile(path, format, img, p.DPI, c.Quality); err != nil {
		return fmt.Errorf("write %s: %w", path, err)
	}
	log.Info().Str("file", path).Msg("saved")
	return nil
}

// scanParams converts the requested area in millimetres into the pixel
// geometry FS W expects, clamped to the bed so a paper size slightly larger
// than the glass (letter width, A4 rounding) still scans.
func scanParams(c Config, dev esci.Device) (esci.Params, error) {
	w, h := c.Width, c.Height
	if w == 0 || h == 0 {
		if c.Paper == "full" {
			w, h = dev.WidthMM(), dev.HeightMM()
		} else {
			size, ok := paperSizes[c.Paper]
			if !ok {
				return esci.Params{}, fmt.Errorf("unknown --paper %q", c.Paper)
			}
			w, h = size[0], size[1]
		}
	}
	toPx := func(mm float64) int { return int(math.Round(mm / 25.4 * float64(c.DPI))) }
	maxW := dev.FlatbedPixels * c.DPI / dev.OpticalDPI
	maxH := dev.FlatbedLines * c.DPI / dev.OpticalDPI
	return esci.Params{
		DPI:    c.DPI,
		Color:  c.Mode == "color",
		Width:  min(toPx(w), maxW),
		Height: min(toPx(h), maxH),
		Gamma:  c.Gamma,
	}, nil
}
