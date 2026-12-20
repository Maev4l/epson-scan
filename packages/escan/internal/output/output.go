// Package output turns raw scanner rows into PNG, JPEG or PDF files.
package output

import (
	"bufio"
	"bytes"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Format is an output file format.
type Format string

const (
	PNG  Format = "png"
	JPEG Format = "jpeg"
	PDF  Format = "pdf"
)

// FormatFromPath infers the format from the file extension.
func FormatFromPath(path string) (Format, error) {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".png":
		return PNG, nil
	case ".jpg", ".jpeg":
		return JPEG, nil
	case ".pdf":
		return PDF, nil
	}
	return "", fmt.Errorf("unsupported output extension %q (use .pdf, .jpg or .png)", filepath.Ext(path))
}

// NewImage wraps packed 8-bit RGB (bpp 3) or gray (bpp 1) rows in an
// image.Image without copying the pixels.
func NewImage(data []byte, width, bpp int) (image.Image, error) {
	if width <= 0 || len(data)%(width*bpp) != 0 {
		return nil, fmt.Errorf("image data (%d bytes) is not a whole number of %d-pixel rows", len(data), width)
	}
	height := len(data) / (width * bpp)
	rect := image.Rect(0, 0, width, height)
	if bpp == 1 {
		return &image.Gray{Pix: data, Stride: width, Rect: rect}, nil
	}
	// image.RGBA needs 4 bytes per pixel, so expand once; the stdlib encoders
	// have fast paths for *image.RGBA that a custom image type would miss.
	rgba := image.NewRGBA(rect)
	for i, j := 0, 0; i < len(data); i, j = i+3, j+4 {
		rgba.Pix[j], rgba.Pix[j+1], rgba.Pix[j+2], rgba.Pix[j+3] = data[i], data[i+1], data[i+2], 0xff
	}
	return rgba, nil
}

// WriteFile encodes img to path. dpi is recorded in PDF page size so the
// document prints at its physical size.
func WriteFile(path string, f Format, img image.Image, dpi int, quality int) error {
	out, err := os.Create(path)
	if err != nil {
		return err
	}
	w := bufio.NewWriter(out)
	switch f {
	case PNG:
		err = png.Encode(w, img)
	case JPEG:
		err = jpeg.Encode(w, img, &jpeg.Options{Quality: quality})
	case PDF:
		err = writePDF(w, img, dpi, quality)
	default:
		err = fmt.Errorf("unknown format %q", f)
	}
	if err == nil {
		err = w.Flush()
	}
	if cerr := out.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		_ = os.Remove(path)
	}
	return err
}

// writePDF writes a one-page PDF holding the scan as a JPEG (DCTDecode)
// image. Embedding the JPEG stream directly keeps the PDF small and avoids a
// PDF library dependency for what is a fixed, tiny document structure.
func writePDF(w io.Writer, img image.Image, dpi int, quality int) error {
	var jpg bytes.Buffer
	if err := jpeg.Encode(&jpg, img, &jpeg.Options{Quality: quality}); err != nil {
		return err
	}
	b := img.Bounds()
	colorSpace := "/DeviceRGB"
	if _, ok := img.(*image.Gray); ok {
		colorSpace = "/DeviceGray"
	}
	// PDF user space unit is 1/72 inch.
	pw := float64(b.Dx()) * 72 / float64(dpi)
	ph := float64(b.Dy()) * 72 / float64(dpi)
	content := fmt.Sprintf("q %.2f 0 0 %.2f 0 0 cm /Im0 Do Q", pw, ph)

	objects := []string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
		fmt.Sprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>", pw, ph),
		fmt.Sprintf("<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace %s /BitsPerComponent 8 /Filter /DCTDecode /Length %d >>\nstream\n%s\nendstream",
			b.Dx(), b.Dy(), colorSpace, jpg.Len(), jpg.String()),
		fmt.Sprintf("<< /Length %d >>\nstream\n%s\nendstream", len(content), content),
	}

	cw := &countingWriter{w: w}
	cw.printf("%s", "%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
	offsets := make([]int64, len(objects))
	for i, o := range objects {
		offsets[i] = cw.n
		cw.printf("%d 0 obj\n%s\nendobj\n", i+1, o)
	}
	xref := cw.n
	cw.printf("xref\n0 %d\n0000000000 65535 f \n", len(objects)+1)
	for _, off := range offsets {
		cw.printf("%010d 00000 n \n", off)
	}
	cw.printf("trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(objects)+1, xref)
	return cw.err
}

// countingWriter tracks the byte offset of each PDF object for the xref table
// and remembers the first write error so callers can check it once.
type countingWriter struct {
	w   io.Writer
	n   int64
	err error
}

func (c *countingWriter) Write(p []byte) (int, error) {
	if c.err != nil {
		return 0, c.err
	}
	n, err := c.w.Write(p)
	c.n += int64(n)
	c.err = err
	return n, err
}

// printf writes formatted text; errors are deliberately not returned here
// because they are latched in c.err and checked once at the end.
func (c *countingWriter) printf(format string, args ...any) {
	_, _ = fmt.Fprintf(c, format, args...)
}
