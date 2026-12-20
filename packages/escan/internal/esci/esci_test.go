package esci

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"testing"
)

// fakeScanner emulates the PX710W replies seen in VueScan's log: FS G fails
// once while the lamp warms up, FS F reports warming up once, then data flows.
type fakeScanner struct {
	t          *testing.T
	blocks     [][]byte
	sent       [][]byte
	warmingUp  bool
	fsFCalls   int
	nextBlock  int
	cancelSeen bool
}

func (f *fakeScanner) Transact(payload []byte, replyLen int) ([]byte, error) {
	f.sent = append(f.sent, append([]byte(nil), payload...))
	switch {
	case bytes.Equal(payload, []byte{fs, 'G'}):
		h := make([]byte, 14)
		h[0] = 0x02
		if f.warmingUp {
			h[1] = 0x82
			return h, nil
		}
		h[1] = 0x02
		le := binary.LittleEndian
		le.PutUint32(h[2:], uint32(len(f.blocks[0])))
		le.PutUint32(h[6:], uint32(len(f.blocks)-1))
		le.PutUint32(h[10:], uint32(len(f.blocks[len(f.blocks)-1])))
		return h, nil
	case bytes.Equal(payload, []byte{fs, 'F'}):
		f.fsFCalls++
		r := make([]byte, 16)
		r[0] = 0x01
		if f.fsFCalls == 1 {
			r[0] = 0x03
		} else {
			f.warmingUp = false
		}
		return r, nil
	case len(payload) == 0 || bytes.Equal(payload, []byte{ack}):
		b := f.blocks[f.nextBlock]
		f.nextBlock++
		if replyLen != len(b)+1 {
			f.t.Errorf("block %d: asked %d bytes, want %d", f.nextBlock, replyLen, len(b)+1)
		}
		return append(append([]byte(nil), b...), 0x00), nil
	case bytes.Equal(payload, []byte{can}):
		f.cancelSeen = true
		return []byte{ack}, nil
	default:
		return []byte{ack}, nil
	}
}

func TestScanWarmsUpAndStreamsAllBlocks(t *testing.T) {
	f := &fakeScanner{
		t:         t,
		warmingUp: true,
		blocks:    [][]byte{{1, 2, 3, 4, 5, 6}, {7, 8, 9, 10, 11, 12}, {13, 14, 15}},
	}
	var got []byte
	err := Scan(context.Background(), f, Params{DPI: 75, Color: true, Width: 1, Height: 5, Gamma: 2.2},
		func(rows []byte) error { got = append(got, rows...); return nil }, nil)
	if err != nil {
		t.Fatal(err)
	}
	want := []byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	if !bytes.Equal(got, want) {
		t.Fatalf("got % x", got)
	}
	// Color scans upload three gamma tables: ESC z + table, for R, G and B.
	if f.sent[1][0] != 'R' || f.sent[3][0] != 'G' || f.sent[5][0] != 'B' || len(f.sent[1]) != 257 {
		t.Fatalf("unexpected gamma upload sequence")
	}
}

func TestScanSendsCANWhenContextIsCancelled(t *testing.T) {
	f := &fakeScanner{t: t, blocks: [][]byte{{1}, {2}, {3}}}
	ctx, stop := context.WithCancel(context.Background())
	err := Scan(ctx, f, Params{DPI: 75, Width: 1, Height: 3, Gamma: 2.2},
		func([]byte) error { stop(); return nil }, nil)
	if !errors.Is(err, ErrCancelled) {
		t.Fatalf("got %v", err)
	}
	if !f.cancelSeen || f.nextBlock != 1 {
		t.Fatalf("cancel %v after %d blocks", f.cancelSeen, f.nextBlock)
	}
}

func TestEncodeParamsMatchesVueScan(t *testing.T) {
	// Exact FS W block VueScan sent for a 300 dpi A4 color scan.
	want := []byte{
		0x2c, 0x01, 0, 0, 0x2c, 0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0xb0, 0x09, 0, 0, 0xb4, 0x0d, 0, 0, 0x13, 0x08, 0x00, 0x01, 0x08, 0x03, 0x00, 0x80,
	}
	got := EncodeParams(Params{DPI: 300, Color: true, Width: 2480, Height: 3508})
	if !bytes.Equal(got[:32], want) || !bytes.Equal(got[32:], make([]byte, 32)) {
		t.Fatalf("got % x", got)
	}
}

func TestGammaTableEndpoints(t *testing.T) {
	g := GammaTable(2.2)
	if g[0] != 0 || g[255] != 255 || g[128] < 180 || g[128] > 190 {
		t.Fatalf("unexpected table: g[128]=%d", g[128])
	}
}
