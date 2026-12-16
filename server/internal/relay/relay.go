// Package relay is the co-op relay for the RE2 horde mod: a few friends connect, name a room, and
// every data frame one of them sends is passed to the others in that room. The relay does not look
// inside the data; the game scripts decide what it means. The first player in a room is its host.
//
// Wire format (TCP). Every frame, in both directions, is a 2-byte big-endian body length and a body.
// The first body byte is the frame type:
//
//	client -> relay   'H' room-name          join a room (must be the first frame)
//	                  'D' payload            pass payload to the other players in the room
//	relay -> client   'W' id other-ids...    welcome: your player id, then the ids already in the room
//	                  'J' id                 a player joined
//	                  'L' id                 a player left
//	                  'D' id payload         payload from player id
//	                  'E' text               refused (room full, bad hello); the relay then closes
//
// Player ids are 1..MaxPlayers. The lowest id present is the host.
package relay

import (
	"bufio"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"sync"
	"time"
)

const (
	MaxPlayers  = 4
	MaxBody     = 16 * 1024
	maxRoomName = 64
	helloWait   = 10 * time.Second
	sendQueue   = 256
)

// Server holds the rooms. The zero value is not usable; call New.
type Server struct {
	mu    sync.Mutex
	rooms map[string]*room
	Logf  func(format string, args ...any)
}

type room struct {
	name    string
	players [MaxPlayers + 1]*player // index = id; [0] unused
}

type player struct {
	id   byte
	conn net.Conn
	out  chan []byte // frames (body only) waiting to be written
}

func New() *Server {
	return &Server{rooms: map[string]*room{}, Logf: log.Printf}
}

// Serve accepts connections until the listener is closed.
func (s *Server) Serve(l net.Listener) error {
	for {
		conn, err := l.Accept()
		if err != nil {
			return err
		}
		go s.handle(conn)
	}
}

// ReadFrame reads one frame body.
func ReadFrame(r io.Reader) ([]byte, error) {
	var head [2]byte
	if _, err := io.ReadFull(r, head[:]); err != nil {
		return nil, err
	}
	n := int(binary.BigEndian.Uint16(head[:]))
	if n == 0 || n > MaxBody {
		return nil, fmt.Errorf("frame body of %d bytes", n)
	}
	body := make([]byte, n)
	if _, err := io.ReadFull(r, body); err != nil {
		return nil, err
	}
	return body, nil
}

// WriteFrame writes one frame.
func WriteFrame(w io.Writer, body []byte) error {
	if len(body) == 0 || len(body) > MaxBody {
		return fmt.Errorf("frame body of %d bytes", len(body))
	}
	buf := make([]byte, 2+len(body))
	binary.BigEndian.PutUint16(buf, uint16(len(body)))
	copy(buf[2:], body)
	_, err := w.Write(buf)
	return err
}

func (s *Server) handle(conn net.Conn) {
	defer conn.Close()
	if tcp, ok := conn.(*net.TCPConn); ok {
		tcp.SetNoDelay(true)
	}
	r := bufio.NewReader(conn)

	conn.SetReadDeadline(time.Now().Add(helloWait))
	hello, err := ReadFrame(r)
	if err != nil || hello[0] != 'H' || len(hello) < 2 || len(hello) > 1+maxRoomName {
		WriteFrame(conn, []byte("Ebad hello"))
		return
	}
	conn.SetReadDeadline(time.Time{})
	name := string(hello[1:])

	p, others, err := s.join(name, conn)
	if err != nil {
		WriteFrame(conn, append([]byte{'E'}, err.Error()...))
		return
	}
	s.Logf("room %q: player %d joined from %s", name, p.id, conn.RemoteAddr())
	defer func() {
		s.leave(name, p)
		s.Logf("room %q: player %d left", name, p.id)
	}()

	go p.writeLoop()
	p.out <- append([]byte{'W', p.id}, others...)

	for {
		body, err := ReadFrame(r)
		if err != nil {
			return
		}
		if body[0] != 'D' {
			continue
		}
		frame := make([]byte, 0, len(body)+1)
		frame = append(frame, 'D', p.id)
		frame = append(frame, body[1:]...)
		s.broadcast(name, p.id, frame)
	}
}

func (p *player) writeLoop() {
	for body := range p.out {
		if err := WriteFrame(p.conn, body); err != nil {
			p.conn.Close()
			for range p.out { // drain until leave closes the queue
			}
			return
		}
	}
}

// send queues a frame; a player whose queue is full is too far behind and is dropped.
func (p *player) send(body []byte) {
	select {
	case p.out <- body:
	default:
		p.conn.Close()
	}
}

func (s *Server) join(name string, conn net.Conn) (*player, []byte, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[name]
	if rm == nil {
		rm = &room{name: name}
		s.rooms[name] = rm
	}
	var id byte
	var others []byte
	for i := 1; i <= MaxPlayers; i++ {
		if rm.players[i] == nil {
			if id == 0 {
				id = byte(i)
			}
		} else {
			others = append(others, byte(i))
		}
	}
	if id == 0 {
		return nil, nil, errors.New("room full")
	}
	p := &player{id: id, conn: conn, out: make(chan []byte, sendQueue)}
	for _, other := range others {
		rm.players[other].send([]byte{'J', id})
	}
	rm.players[id] = p
	return p, others, nil
}

func (s *Server) leave(name string, p *player) {
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[name]
	if rm == nil || rm.players[p.id] != p {
		return
	}
	rm.players[p.id] = nil
	close(p.out)
	empty := true
	for i := 1; i <= MaxPlayers; i++ {
		if other := rm.players[i]; other != nil {
			empty = false
			other.send([]byte{'L', p.id})
		}
	}
	if empty {
		delete(s.rooms, name)
	}
}

func (s *Server) broadcast(name string, from byte, frame []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	rm := s.rooms[name]
	if rm == nil {
		return
	}
	for i := 1; i <= MaxPlayers; i++ {
		if other := rm.players[i]; other != nil && other.id != from {
			other.send(frame)
		}
	}
}
