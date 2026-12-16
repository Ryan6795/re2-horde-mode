package relay

import (
	"bufio"
	"bytes"
	"net"
	"testing"
	"time"
)

type client struct {
	t    *testing.T
	conn net.Conn
	r    *bufio.Reader
}

func start(t *testing.T) string {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	s := New()
	s.Logf = t.Logf
	go s.Serve(l)
	return l.Addr().String()
}

func dial(t *testing.T, addr, room string) *client {
	t.Helper()
	conn, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	c := &client{t: t, conn: conn, r: bufio.NewReader(conn)}
	c.write(append([]byte{'H'}, room...))
	return c
}

func (c *client) write(body []byte) {
	c.t.Helper()
	if err := WriteFrame(c.conn, body); err != nil {
		c.t.Fatal(err)
	}
}

func (c *client) read() []byte {
	c.t.Helper()
	c.conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	body, err := ReadFrame(c.r)
	if err != nil {
		c.t.Fatalf("read: %v", err)
	}
	return body
}

func (c *client) want(body []byte) {
	c.t.Helper()
	if got := c.read(); !bytes.Equal(got, body) {
		c.t.Fatalf("got frame %q, want %q", got, body)
	}
}

func TestTwoPlayersSeeEachOther(t *testing.T) {
	addr := start(t)
	a := dial(t, addr, "friends")
	a.want([]byte{'W', 1})
	b := dial(t, addr, "friends")
	b.want([]byte{'W', 2, 1})
	a.want([]byte{'J', 2})

	a.write([]byte("Dhello from a"))
	b.want(append([]byte{'D', 1}, "hello from a"...))
	b.write([]byte("Dand back"))
	a.want(append([]byte{'D', 2}, "and back"...))
}

func TestSenderDoesNotGetItsOwnData(t *testing.T) {
	addr := start(t)
	a := dial(t, addr, "r")
	a.want([]byte{'W', 1})
	b := dial(t, addr, "r")
	b.want([]byte{'W', 2, 1})
	a.want([]byte{'J', 2})
	a.write([]byte("Dx"))
	b.write([]byte("Dy"))
	a.want([]byte{'D', 2, 'y'}) // not its own "x"
}

func TestRoomsAreSeparate(t *testing.T) {
	addr := start(t)
	a := dial(t, addr, "one")
	a.want([]byte{'W', 1})
	b := dial(t, addr, "two")
	b.want([]byte{'W', 1})
	c := dial(t, addr, "one")
	c.want([]byte{'W', 2, 1})
	a.want([]byte{'J', 2})
	b.write([]byte("Dfor room two"))
	c.write([]byte("Dfor room one"))
	a.want(append([]byte{'D', 2}, "for room one"...))
}

func TestLeaveIsAnnouncedAndIdIsReused(t *testing.T) {
	addr := start(t)
	a := dial(t, addr, "r")
	a.want([]byte{'W', 1})
	b := dial(t, addr, "r")
	b.want([]byte{'W', 2, 1})
	a.want([]byte{'J', 2})
	a.conn.Close()
	b.want([]byte{'L', 1})
	c := dial(t, addr, "r")
	c.want([]byte{'W', 1, 2})
	b.want([]byte{'J', 1})
}

func TestRoomFull(t *testing.T) {
	addr := start(t)
	for i := 1; i <= MaxPlayers; i++ {
		c := dial(t, addr, "r")
		if got := c.read(); got[0] != 'W' || got[1] != byte(i) {
			t.Fatalf("player %d got %q", i, got)
		}
	}
	extra := dial(t, addr, "r")
	extra.want([]byte("Eroom full"))
}

func TestBadHelloIsRefused(t *testing.T) {
	addr := start(t)
	conn, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	c := &client{t: t, conn: conn, r: bufio.NewReader(conn)}
	c.write([]byte("Dnot a hello"))
	c.want([]byte("Ebad hello"))
}
