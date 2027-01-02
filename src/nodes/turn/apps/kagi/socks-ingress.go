//go:build linux && (amd64 || arm64)

package main

import (
	"context"
	"encoding/binary"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"strconv"
	"sync"
	"syscall"
	"time"
)

const ipv6Transparent = 0x4b // linux/include/uapi/linux/in6.h: IPV6_TRANSPARENT

func main() {
	listenPort := flag.Int("listen-port", 2080, "TCP port for the transparent listener")
	socksHost := flag.String("socks-host", "127.0.0.1", "host to reach the SOCKS5 listeners on")
	handshakeTimeout := flag.Duration("handshake-timeout", 10*time.Second, "timeout for connecting and speaking SOCKS5")
	verbose := flag.Bool("verbose", false, "log per-connection errors")
	normalPrefixRaw := flag.String("normal-prefix", "", "IPv6 prefix for target-port forwarding addresses (required)")
	socksPrefixRaw := flag.String("socks-prefix", "", "IPv6 prefix for raw SOCKS addresses (required)")
	flag.Parse()

	if *normalPrefixRaw == "" || *socksPrefixRaw == "" {
		log.Fatal("-normal-prefix and -socks-prefix are required")
	}
	normalPrefix, err := netip.ParsePrefix(*normalPrefixRaw)
	if err != nil {
		log.Fatalf("parse -normal-prefix: %v", err)
	}
	socksPrefix, err := netip.ParsePrefix(*socksPrefixRaw)
	if err != nil {
		log.Fatalf("parse -socks-prefix: %v", err)
	}
	if !normalPrefix.Addr().Is6() || !socksPrefix.Addr().Is6() {
		log.Fatal("-normal-prefix and -socks-prefix must be IPv6 prefixes")
	}
	if normalPrefix.Overlaps(socksPrefix) {
		log.Fatal("-normal-prefix and -socks-prefix must not overlap")
	}

	listener, err := listenTransparent(*listenPort)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("listening transparent tcp6 [::]:%d", *listenPort)

	for {
		client, err := listener.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return
			}
			log.Fatal(err)
		}
		go handle(client, normalPrefix, socksPrefix, *socksHost, *handshakeTimeout, *verbose)
	}
}

func listenTransparent(port int) (net.Listener, error) {
	config := net.ListenConfig{
		Control: func(_, _ string, raw syscall.RawConn) error {
			var sockErr error
			if err := raw.Control(func(fd uintptr) {
				if err := syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IPV6, syscall.IPV6_V6ONLY, 1); err != nil {
					sockErr = fmt.Errorf("set IPV6_V6ONLY: %w", err)
					return
				}
				if err := syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IPV6, ipv6Transparent, 1); err != nil {
					sockErr = fmt.Errorf("set IPV6_TRANSPARENT: %w", err)
				}
			}); err != nil {
				return err
			}
			return sockErr
		},
	}
	return config.Listen(context.Background(), "tcp6", net.JoinHostPort("::", strconv.Itoa(port)))
}

func handle(client net.Conn, normalPrefix, socksPrefix netip.Prefix, socksHost string, timeout time.Duration, verbose bool) {
	defer client.Close()

	local, ok := client.LocalAddr().(*net.TCPAddr)
	if !ok {
		logError(verbose, "unexpected local address %T", client.LocalAddr())
		return
	}
	ip := local.IP.To16()
	if ip == nil {
		logError(verbose, "unexpected local IP %v", local.IP)
		return
	}
	localIP, ok := netip.AddrFromSlice(ip)
	if !ok {
		logError(verbose, "unexpected local IP %v", local.IP)
		return
	}
	isSocks := socksPrefix.Contains(localIP)
	if !isSocks && !normalPrefix.Contains(localIP) {
		logError(verbose, "destination %s is outside configured prefixes", localIP)
		return
	}
	socksPort := binary.BigEndian.Uint16(ip[14:16])
	// The low 16 bits of the destination address select the SOCKS5 listener.

	dialer := net.Dialer{Timeout: timeout}
	upstream, err := dialer.Dial("tcp", net.JoinHostPort(socksHost, strconv.Itoa(int(socksPort))))
	if err != nil {
		logError(verbose, "dial socks %s:%d: %v", socksHost, socksPort, err)
		return
	}
	defer upstream.Close()

	if !isSocks {
		if err := socks5Connect(upstream, local.Port, timeout); err != nil {
			logError(verbose, "socks5 connect to 127.0.0.1:%d via SOCKS port %d: %v", local.Port, socksPort, err)
			return
		}
	}
	relay(client, upstream, verbose)
}

func socks5Connect(conn net.Conn, targetPort int, timeout time.Duration) error {
	if err := conn.SetDeadline(time.Now().Add(timeout)); err != nil {
		return err
	}
	defer conn.SetDeadline(time.Time{})

	if _, err := conn.Write([]byte{5, 1, 0}); err != nil {
		return fmt.Errorf("write greeting: %w", err)
	}
	var greeting [2]byte
	if _, err := io.ReadFull(conn, greeting[:]); err != nil {
		return fmt.Errorf("read greeting reply: %w", err)
	}
	if greeting[0] != 5 || greeting[1] != 0 {
		return fmt.Errorf("unexpected greeting reply %v", greeting)
	}

	request := []byte{5, 1, 0, 1, 127, 0, 0, 1, byte(targetPort >> 8), byte(targetPort)}
	if _, err := conn.Write(request); err != nil {
		return fmt.Errorf("write connect request: %w", err)
	}

	var reply [4]byte
	if _, err := io.ReadFull(conn, reply[:]); err != nil {
		return fmt.Errorf("read connect reply: %w", err)
	}
	if reply[0] != 5 || reply[1] != 0 {
		return fmt.Errorf("connect failed: reply %v", reply)
	}

	var addressLen int
	switch reply[3] {
	case 1:
		addressLen = 4
	case 4:
		addressLen = 16
	case 3:
		var length [1]byte
		if _, err := io.ReadFull(conn, length[:]); err != nil {
			return fmt.Errorf("read reply address length: %w", err)
		}
		addressLen = int(length[0])
	default:
		return fmt.Errorf("unknown reply address type %d", reply[3])
	}
	if _, err := io.CopyN(io.Discard, conn, int64(addressLen+2)); err != nil {
		return fmt.Errorf("read reply address: %w", err)
	}
	return nil
}

func relay(client, upstream net.Conn, verbose bool) {
	var wg sync.WaitGroup
	copyDirection := func(dst, src net.Conn, description string) {
		defer wg.Done()
		if _, err := io.Copy(dst, src); err != nil {
			logError(verbose, "%s: %v", description, err)
			_ = client.Close()
			_ = upstream.Close()
			return
		}
		if tcp, ok := dst.(*net.TCPConn); ok {
			_ = tcp.CloseWrite()
		} else {
			_ = dst.Close()
		}
	}

	wg.Add(2)
	go copyDirection(upstream, client, "client to socks")
	go copyDirection(client, upstream, "socks to client")
	wg.Wait()
}

func logError(verbose bool, format string, args ...any) {
	if verbose {
		log.Printf(format, args...)
	}
}
