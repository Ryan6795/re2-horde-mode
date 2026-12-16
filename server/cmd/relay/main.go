// Command relay runs the co-op relay for the RE2 horde mod.
//
//	relay -addr :27915
package main

import (
	"flag"
	"log"
	"net"

	"re2-horde/server/internal/relay"
)

func main() {
	addr := flag.String("addr", ":27915", "TCP address to listen on")
	flag.Parse()
	l, err := net.Listen("tcp", *addr)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("relay listening on %s", l.Addr())
	log.Fatal(relay.New().Serve(l))
}
