package transport

import (
	"bytes"
	"encoding/binary"
	"io"
	"net"
	"testing"
	"time"
)

func readRequest(t *testing.T, c net.Conn) (cmd uint16, payload []byte, replyLen uint32) {
	t.Helper()
	h := make([]byte, 12)
	if _, err := io.ReadFull(c, h); err != nil {
		t.Fatalf("read header: %v", err)
	}
	if !bytes.Equal(h[:2], []byte("IS")) || h[5] != 0x0c {
		t.Fatalf("bad header % x", h)
	}
	cmd = binary.BigEndian.Uint16(h[2:4])
	size := binary.BigEndian.Uint32(h[6:10])
	body := make([]byte, size)
	if _, err := io.ReadFull(c, body); err != nil {
		t.Fatalf("read body: %v", err)
	}
	if cmd == cmdData {
		replyLen = binary.BigEndian.Uint32(body[4:8])
		payload = body[8 : 8+binary.BigEndian.Uint32(body[0:4])]
	} else {
		payload = body
	}
	return cmd, payload, replyLen
}

func writeReply(t *testing.T, c net.Conn, payload []byte) {
	t.Helper()
	h := []byte{'I', 'S', 0xa0, 0x00, 0x30, 0x0c, 0, 0, 0, 0, 0, 0}
	binary.BigEndian.PutUint32(h[6:10], uint32(len(payload)))
	if _, err := c.Write(append(h, payload...)); err != nil {
		t.Fatalf("write reply: %v", err)
	}
}

func TestTransactEncodesReplyLengthAndJoinsSplitReplies(t *testing.T) {
	client, server := net.Pipe()
	defer func() { _ = client.Close() }()
	conn := NewConn(client, time.Second)

	done := make(chan struct{})
	go func() {
		defer close(done)
		cmd, payload, rl := readRequest(t, server)
		if cmd != cmdData || !bytes.Equal(payload, []byte{0x1b, 'I'}) || rl != 6 {
			t.Errorf("got cmd %x payload % x replyLen %d", cmd, payload, rl)
		}
		// Deliberately split the reply in two packets.
		writeReply(t, server, []byte{1, 2, 3})
		writeReply(t, server, []byte{4, 5, 6})
	}()

	got, err := conn.Transact([]byte{0x1b, 'I'}, 6)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, []byte{1, 2, 3, 4, 5, 6}) {
		t.Fatalf("got % x", got)
	}
	<-done
}

func TestTransactKeepsOverDeliveredBytes(t *testing.T) {
	client, server := net.Pipe()
	defer func() { _ = client.Close() }()
	conn := NewConn(client, time.Second)

	go func() {
		readRequest(t, server)
		writeReply(t, server, []byte{1, 2, 3, 4})
		readRequest(t, server)
	}()

	first, err := conn.Transact(nil, 2)
	if err != nil {
		t.Fatal(err)
	}
	second, err := conn.Transact(nil, 2)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(first, []byte{1, 2}) || !bytes.Equal(second, []byte{3, 4}) {
		t.Fatalf("got % x then % x", first, second)
	}
}

func TestTransactRejectsZeroReplyLength(t *testing.T) {
	client, _ := net.Pipe()
	defer func() { _ = client.Close() }()
	if _, err := NewConn(client, time.Second).Transact([]byte{0x06}, 0); err == nil {
		t.Fatal("expected an error")
	}
}
