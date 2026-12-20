// Package esci drives an Epson scanner with the ESC/I "FS" extended command
// set, the same commands VueScan sends to the PX710W (recovered from VueScan's
// own command log and replayed against the device).
//
// A scan is: upload gamma tables (ESC z), set parameters (FS W), start (FS G),
// then pull the image in fixed-size blocks, acknowledging each one (ACK) or
// cancelling (CAN) instead.
package esci

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"math"
	"strings"
	"time"
)

// Transactor sends one ESC/I payload and returns exactly replyLen reply bytes.
// It is satisfied by transport.Conn; the indirection keeps this package
// testable without a network.
type Transactor interface {
	Transact(payload []byte, replyLen int) ([]byte, error)
}

const (
	esc = 0x1b
	fs  = 0x1c
	ack = 0x06
	can = 0x18

	// Status bits of the FS G header and FS F reply.
	statusFatal     = 0x80
	statusWarmingUp = 0x02 // in FS F byte 0

	// Trailing error byte appended to each data block.
	blockErrCancelRequested = 0x10

	// Block header returned by FS G: STX, status, then three little-endian uint32.
	fsGHeaderLen = 14
	fsILen       = 0x50
	escFLen      = 4 + 0x2a
)

// Device describes the scanner's fixed capabilities, read from FS I.
type Device struct {
	Product       string
	CommandLevel  string
	OpticalDPI    int
	MinDPI        int
	MaxDPI        int
	FlatbedPixels int // bed width in pixels at OpticalDPI
	FlatbedLines  int // bed height in lines at OpticalDPI
}

// WidthMM and HeightMM return the usable bed size.
func (d Device) WidthMM() float64  { return float64(d.FlatbedPixels) / float64(d.OpticalDPI) * 25.4 }
func (d Device) HeightMM() float64 { return float64(d.FlatbedLines) / float64(d.OpticalDPI) * 25.4 }

// Resolutions lists the resolutions the scanner advertises in ESC i. They are
// hard-coded because every PX710W/Artisan 710 reports the same list and
// non-listed values are silently rounded by the firmware.
var Resolutions = []int{75, 150, 300, 600, 1200, 2400}

// Identify reads the device's capabilities.
func Identify(t Transactor) (Device, error) {
	b, err := t.Transact([]byte{fs, 'I'}, fsILen)
	if err != nil {
		return Device{}, fmt.Errorf("FS I: %w", err)
	}
	le := binary.LittleEndian
	d := Device{
		CommandLevel:  string(b[0:2]),
		OpticalDPI:    int(le.Uint32(b[4:8])),
		MinDPI:        int(le.Uint32(b[8:12])),
		MaxDPI:        int(le.Uint32(b[12:16])),
		FlatbedPixels: int(le.Uint32(b[20:24])),
		FlatbedLines:  int(le.Uint32(b[24:28])),
	}
	if d.OpticalDPI == 0 {
		return Device{}, fmt.Errorf("FS I: implausible reply % x", b)
	}
	// ESC f carries the product id string ("PID 0852") in a fixed slot.
	if f, err := t.Transact([]byte{esc, 'f'}, escFLen); err == nil && len(f) >= 4+42 {
		d.Product = strings.TrimSpace(string(f[4+26 : 4+42]))
	}
	return d, nil
}

// Params describes one scan. Geometry is in pixels at DPI.
type Params struct {
	DPI    int
	Color  bool
	X, Y   int
	Width  int
	Height int
	// Gamma is applied by the scanner through uploaded lookup tables. Doing it
	// on the device keeps the precision of its internal higher-bit ADC, which a
	// gamma applied afterwards to 8-bit data would lose (banding in shadows).
	Gamma float64
}

// BytesPerPixel returns 3 for color and 1 for gray scans.
func (p Params) BytesPerPixel() int {
	if p.Color {
		return 3
	}
	return 1
}

// ErrCancelled is returned when the scan was stopped by the caller.
var ErrCancelled = errors.New("scan cancelled")

// Scan runs one scan and passes the image to sink, a few raw rows at a time
// (packed RGB or gray, 8 bits per sample). Cancelling ctx stops the scanner
// cleanly at the next block boundary.
func Scan(ctx context.Context, t Transactor, p Params, sink func(rows []byte) error, progress func(done, total int)) error {
	if err := uploadGamma(t, p); err != nil {
		return err
	}
	if err := setParams(t, p); err != nil {
		return err
	}
	blocks, err := start(ctx, t)
	if err != nil {
		return err
	}

	// Request the first block with an empty payload: FS G only returned the
	// block header, the data must be pulled explicitly.
	payload := []byte{}
	for i, n := range blocks {
		b, err := t.Transact(payload, n+1)
		if err != nil {
			return fmt.Errorf("read block %d/%d: %w", i+1, len(blocks), err)
		}
		if e := b[n]; e&statusFatal != 0 {
			return fmt.Errorf("scanner reported error 0x%02x in block %d", e, i+1)
		}
		if err := sink(b[:n]); err != nil {
			_ = cancel(t)
			return err
		}
		if progress != nil {
			progress(i+1, len(blocks))
		}
		cancelled := ctx.Err() != nil || b[n]&blockErrCancelRequested != 0
		if cancelled {
			// CAN replaces the ACK: the scanner stops and parks the head.
			_ = cancel(t)
			return ErrCancelled
		}
		if i+1 < len(blocks) {
			payload = []byte{ack}
		}
	}
	return nil
}

func cancel(t Transactor) error {
	_, err := t.Transact([]byte{can}, 1)
	return err
}

// expectAck sends payload and checks that the scanner accepted it.
func expectAck(t Transactor, what string, payload []byte) error {
	r, err := t.Transact(payload, 1)
	if err != nil {
		return fmt.Errorf("%s: %w", what, err)
	}
	if r[0] != ack {
		return fmt.Errorf("%s: scanner rejected command (reply 0x%02x)", what, r[0])
	}
	return nil
}

// GammaTable builds a 256-entry lookup table encoding linear sensor values
// with the given gamma (2.2 matches what VueScan uploads to this scanner).
func GammaTable(gamma float64) []byte {
	tbl := make([]byte, 256)
	for i := range tbl {
		tbl[i] = byte(math.Round(255 * math.Pow(float64(i)/255, 1/gamma)))
	}
	return tbl
}

func uploadGamma(t Transactor, p Params) error {
	tbl := GammaTable(p.Gamma)
	// 'M' is the single table used for monochrome/gray scans.
	channels := []byte{'M'}
	if p.Color {
		channels = []byte{'R', 'G', 'B'}
	}
	for _, ch := range channels {
		if err := expectAck(t, "ESC z", []byte{esc, 'z'}); err != nil {
			return err
		}
		if err := expectAck(t, "gamma table", append([]byte{ch}, tbl...)); err != nil {
			return err
		}
	}
	return nil
}

// EncodeParams builds the 64-byte FS W parameter block.
func EncodeParams(p Params) []byte {
	b := make([]byte, 64)
	le := binary.LittleEndian
	le.PutUint32(b[0:], uint32(p.DPI)) // main (horizontal) resolution
	le.PutUint32(b[4:], uint32(p.DPI)) // sub (vertical) resolution
	le.PutUint32(b[8:], uint32(p.X))
	le.PutUint32(b[12:], uint32(p.Y))
	le.PutUint32(b[16:], uint32(p.Width))
	le.PutUint32(b[20:], uint32(p.Height))
	if p.Color {
		b[24] = 0x13 // 24-bit RGB, pixel-interleaved
	} else {
		b[24] = 0x00 // gray
	}
	b[25] = 8    // bits per sample
	b[26] = 0    // option unit: flatbed
	b[27] = 1    // scan mode, as sent by VueScan
	b[28] = 8    // lines per data block: small blocks keep progress and cancel responsive
	b[29] = 0x03 // gamma: use the uploaded user tables
	b[30] = 0    // brightness: neutral
	b[31] = 0x80 // color correction: user-defined (identity, no ESC m sent)
	return b
}

func setParams(t Transactor, p Params) error {
	if err := expectAck(t, "FS W", []byte{fs, 'W'}); err != nil {
		return err
	}
	return expectAck(t, "scan parameters", EncodeParams(p))
}

// start issues FS G and returns the size of every data block. The first FS G
// after idle fails with a fatal status while the lamp warms up; the scanner
// then reports "warming up" in FS F until it is ready, after which FS G is
// retried. This mirrors the sequence observed in VueScan's log.
func start(ctx context.Context, t Transactor) ([]int, error) {
	deadline := time.Now().Add(3 * time.Minute)
	for attempt := 0; ; attempt++ {
		h, err := t.Transact([]byte{fs, 'G'}, fsGHeaderLen)
		if err != nil {
			return nil, fmt.Errorf("FS G: %w", err)
		}
		if h[1]&statusFatal == 0 {
			le := binary.LittleEndian
			size := int(le.Uint32(h[2:6]))
			count := int(le.Uint32(h[6:10]))
			last := int(le.Uint32(h[10:14]))
			blocks := make([]int, 0, count+1)
			for range count {
				blocks = append(blocks, size)
			}
			if last > 0 {
				blocks = append(blocks, last)
			}
			return blocks, nil
		}
		if attempt >= 3 {
			return nil, fmt.Errorf("scanner cannot start (status 0x%02x): check the lid and that no other job is running", h[1])
		}
		if err := waitReady(ctx, t, deadline); err != nil {
			return nil, err
		}
	}
}

func waitReady(ctx context.Context, t Transactor, deadline time.Time) error {
	for {
		s, err := t.Transact([]byte{fs, 'F'}, 16)
		if err != nil {
			return fmt.Errorf("FS F: %w", err)
		}
		if s[0]&statusWarmingUp == 0 {
			return nil
		}
		if time.Now().After(deadline) {
			return errors.New("scanner did not finish warming up")
		}
		select {
		case <-ctx.Done():
			return ErrCancelled
		case <-time.After(time.Second):
		}
	}
}
