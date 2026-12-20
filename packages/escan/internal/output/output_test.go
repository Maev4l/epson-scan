package output

import (
	"bytes"
	"image"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"testing"
)

func TestNewImageRGB(t *testing.T) {
	img, err := NewImage([]byte{10, 20, 30, 40, 50, 60}, 2, 3)
	if err != nil {
		t.Fatal(err)
	}
	r, g, b, a := img.At(1, 0).RGBA()
	if r>>8 != 40 || g>>8 != 50 || b>>8 != 60 || a>>8 != 255 {
		t.Fatalf("got %d %d %d %d", r>>8, g>>8, b>>8, a>>8)
	}
	if _, err := NewImage([]byte{1, 2}, 2, 3); err == nil {
		t.Fatal("expected error on partial row")
	}
}

func TestPDFXrefOffsetsPointAtObjects(t *testing.T) {
	img := image.NewGray(image.Rect(0, 0, 150, 300))
	path := filepath.Join(t.TempDir(), "scan.pdf")
	if err := WriteFile(path, PDF, img, 150, 85); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	// 150x300 px at 150 dpi is 1x2 inches = 72x144 points.
	if !bytes.Contains(data, []byte("/MediaBox [0 0 72.00 144.00]")) || !bytes.Contains(data, []byte("/DeviceGray")) {
		t.Fatal("unexpected page geometry or color space")
	}
	entries := regexp.MustCompile(`(\d{10}) 00000 n`).FindAllSubmatch(data, -1)
	if len(entries) != 5 {
		t.Fatalf("got %d xref entries", len(entries))
	}
	for i, e := range entries {
		off, _ := strconv.Atoi(string(e[1]))
		want := strconv.Itoa(i+1) + " 0 obj"
		if !bytes.HasPrefix(data[off:], []byte(want)) {
			t.Fatalf("xref entry %d does not point at %q", i+1, want)
		}
	}
}

func TestFormatFromPath(t *testing.T) {
	for path, want := range map[string]Format{"a.PDF": PDF, "b.jpg": JPEG, "c.jpeg": JPEG, "d.png": PNG} {
		if got, err := FormatFromPath(path); err != nil || got != want {
			t.Fatalf("%s: got %q %v", path, got, err)
		}
	}
	if _, err := FormatFromPath("x.tiff"); err == nil {
		t.Fatal("expected error")
	}
}
