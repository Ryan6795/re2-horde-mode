// Command echopeer is a stand-in second player for testing with one copy of the game: it joins a
// room and sends every data frame it receives straight back, after a delay. In the game this shows
// up as another player who copies everything you do a moment later, over the real network path.
//
//	echopeer -addr 127.0.0.1:27915 -room test -delay 1s
package main

import (
	"bufio"
	"flag"
	"log"
	"net"
	"time"

	"re2-horde/server/internal/relay"
)

func main() {
	addr := flag.String("addr", "127.0.0.1:27915", "relay address")
	room := flag.String("room", "test", "room name")
	delay := flag.Duration("delay", time.Second, "how long to hold each frame before sending it back")
	flag.Parse()

	conn, err := net.Dial("tcp", *addr)
	if err != nil {
		log.Fatal(err)
	}
	defer conn.Close()
	if err := relay.WriteFrame(conn, append([]byte{'H'}, *room...)); err != nil {
		log.Fatal(err)
	}
	type held struct {
		at   time.Time
		body []byte
	}
	queue := make(chan held, 4096)
	go func() {
		for h := range queue {
			time.Sleep(time.Until(h.at))
			if err := relay.WriteFrame(conn, h.body); err != nil {
				log.Fatal(err)
			}
		}
	}()
	r := bufio.NewReader(conn)
	frames := 0
	for {
		body, err := relay.ReadFrame(r)
		if err != nil {
			log.Fatal(err)
		}
		switch body[0] {
		case 'W':
			log.Printf("joined room %q as player %d", *room, body[1])
		case 'J', 'L':
			log.Printf("player %d %s", body[1], map[byte]string{'J': "joined", 'L': "left"}[body[0]])
		case 'E':
			log.Fatalf("refused: %s", body[1:])
		case 'D':
			// 'D' sender payload  ->  'D' payload
			out := append([]byte{'D'}, body[2:]...)
			queue <- held{time.Now().Add(*delay), out}
			if frames++; frames%200 == 0 {
				log.Printf("echoed %d frames", frames)
			}
		}
	}
}
