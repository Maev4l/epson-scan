// Package transport implements the TCP framing Epson network scanners expect on
// port 1865 before any ESC/I command can be exchanged.
//
// Every message, in both directions, is wrapped in a 12-byte header that starts
// with the ASCII bytes "IS". A request that expects an answer carries an extra
// 8-byte block telling the scanner how many reply bytes to send back: the
// scanner never volunteers data, so the client must always say how much it
// wants. This was confirmed against a PX710W: asking for 4 bytes after ESC I
// returns only the info header, and an empty request then pulls the rest.
package transport

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"time"
)

// DefaultPort is the TCP port Epson multifunction printers listen on for scanning.
const DefaultPort = 1865

const (
	headerLen = 12

	// Request types. 0x2000 carries a raw ESC/I command; lock and unlock reserve
	// the scanner so another computer cannot interleave commands mid-scan.
	cmdData   = 0x2000
	cmdLock   = 0x2100
	cmdUnlock = 0x2101

	ack = 0x06
)

var magic = []byte("IS")

// Conn is an exclusive (locked) session with a networked Epson scanner.
type Conn struct {
	conn    net.Conn
	timeout time.Duration
	// pending holds reply bytes that arrived beyond what the last Transact asked
	// for, so they are not lost if the scanner ever over-delivers.
	pending []byte
}

// Dial connects to the scanner, consumes its greeting and locks it.
// timeout bounds every single network read or write, not the whole session,
// because a high-resolution scan can legitimately last many minutes.
func Dial(addr string, timeout time.Duration) (*Conn, error) {
	nc, err := net.DialTimeout("tcp", addr, timeout)
	if err != nil {
		return nil, fmt.Errorf("connect to scanner %s: %w", addr, err)
	}
	c := &Conn{conn: nc, timeout: timeout}

	// The scanner speaks first with an unsolicited greeting packet; it must be
	// drained or it would be mistaken for the reply to our first command.
	if _, _, err := c.readPacket(); err != nil {
		_ = nc.Close()
		return nil, fmt.Errorf("read scanner greeting: %w", err)
	}
	if err := c.writePacket(cmdLock, []byte{0x01}, 0); err != nil {
		_ = nc.Close()
		return nil, fmt.Errorf("lock scanner: %w", err)
	}
	_, reply, err := c.readPacket()
	if err != nil {
		_ = nc.Close()
		return nil, fmt.Errorf("lock scanner: %w", err)
	}
	if len(reply) != 1 || reply[0] != ack {
		_ = nc.Close()
		return nil, fmt.Errorf("scanner refused lock (reply % x): it may be in use by another computer", reply)
	}
	return c, nil
}

// NewConn wraps an already-connected stream without the greeting/lock
// handshake. It exists for tests that drive a fake scanner over net.Pipe.
func NewConn(nc net.Conn, timeout time.Duration) *Conn {
	return &Conn{conn: nc, timeout: timeout}
}

// Transact sends one ESC/I payload (possibly empty, to pull more of a previous
// reply) and returns exactly replyLen bytes of answer. replyLen must be > 0:
// the protocol has no way to send a command without stating the reply size.
func (c *Conn) Transact(payload []byte, replyLen int) ([]byte, error) {
	if replyLen <= 0 {
		return nil, errors.New("transport: replyLen must be positive")
	}
	if err := c.writePacket(cmdData, payload, replyLen); err != nil {
		return nil, err
	}
	// A large reply (a scan block can be hundreds of KiB) is not guaranteed to
	// fit in one packet, so keep reading packets until the requested size is met.
	out := make([]byte, 0, replyLen)
	if len(c.pending) > 0 {
		n := min(len(c.pending), replyLen)
		out = append(out, c.pending[:n]...)
		c.pending = c.pending[n:]
	}
	for len(out) < replyLen {
		_, p, err := c.readPacket()
		if err != nil {
			return nil, err
		}
		need := replyLen - len(out)
		if len(p) > need {
			c.pending = append(c.pending, p[need:]...)
			p = p[:need]
		}
		out = append(out, p...)
	}
	return out, nil
}

// Close releases the scanner lock (best effort) and closes the connection.
// Unlocking matters: a scanner left locked refuses other clients until it
// notices the dropped connection.
func (c *Conn) Close() error {
	_ = c.writePacket(cmdUnlock, nil, 0)
	return c.conn.Close()
}

func (c *Conn) writePacket(cmd uint16, payload []byte, replyLen int) error {
	var buf bytes.Buffer
	buf.Write(magic)
	_ = binary.Write(&buf, binary.BigEndian, cmd)
	// Bytes 4-5 are the header length (12); the scanner rejects other values.
	buf.Write([]byte{0x00, 0x0c})
	if replyLen > 0 {
		_ = binary.Write(&buf, binary.BigEndian, uint32(len(payload)+8))
		buf.Write([]byte{0x00, 0x00})
		_ = binary.Write(&buf, binary.BigEndian, uint32(len(payload)))
		_ = binary.Write(&buf, binary.BigEndian, uint32(replyLen))
	} else {
		_ = binary.Write(&buf, binary.BigEndian, uint32(len(payload)))
		buf.Write([]byte{0x00, 0x00})
	}
	buf.Write(payload)

	if err := c.conn.SetWriteDeadline(time.Now().Add(c.timeout)); err != nil {
		return err
	}
	if _, err := c.conn.Write(buf.Bytes()); err != nil {
		return fmt.Errorf("send to scanner: %w", err)
	}
	return nil
}

// readPacket returns the command code of the reply header and its payload.
func (c *Conn) readPacket() (uint16, []byte, error) {
	if err := c.conn.SetReadDeadline(time.Now().Add(c.timeout)); err != nil {
		return 0, nil, err
	}
	h := make([]byte, headerLen)
	if _, err := io.ReadFull(c.conn, h); err != nil {
		return 0, nil, fmt.Errorf("read from scanner: %w", err)
	}
	if !bytes.Equal(h[:2], magic) {
		return 0, nil, fmt.Errorf("unexpected packet header % x", h)
	}
	size := binary.BigEndian.Uint32(h[6:10])
	// Guard against a corrupt length allocating gigabytes; the largest real
	// reply is one scan block, far below this bound.
	if size > 64<<20 {
		return 0, nil, fmt.Errorf("packet too large (%d bytes)", size)
	}
	p := make([]byte, size)
	if _, err := io.ReadFull(c.conn, p); err != nil {
		return 0, nil, fmt.Errorf("read from scanner: %w", err)
	}
	return binary.BigEndian.Uint16(h[2:4]), p, nil
}
