package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/encoding"
	"google.golang.org/protobuf/encoding/protowire"
)

const (
	eventNew    = 0
	eventUpdate = 1
	eventClosed = 2
)

type rawMessage struct {
	data []byte
}

type rawCodec struct{}

func (rawCodec) Marshal(v any) ([]byte, error) {
	switch m := v.(type) {
	case *rawMessage:
		return m.data, nil
	case rawMessage:
		return m.data, nil
	default:
		return nil, fmt.Errorf("raw codec: unsupported type %T", v)
	}
}

func (rawCodec) Unmarshal(data []byte, v any) error {
	m, ok := v.(*rawMessage)
	if !ok {
		return fmt.Errorf("raw codec: unsupported type %T", v)
	}
	m.data = append(m.data[:0], data...)
	return nil
}

func (rawCodec) Name() string { return "proto" }

var _ encoding.Codec = rawCodec{}

type processInfo struct {
	processID   uint32
	userID      int32
	userName    string
	processPath string
}

type connection struct {
	inbound       string
	inboundType   string
	network       string
	source        string
	destination   string
	domain        string
	protocol      string
	fromOutbound  string
	rule          string
	outbound      string
	chain         []string
	uploadTotal   int64
	downloadTotal int64
	process       processInfo
}

type connectionEvent struct {
	kind          int32
	id            string
	connection    *connection
	uploadDelta   int64
	downloadDelta int64
}

type metricKey struct {
	direction       string
	inbound         string
	rule            string
	outbound        string
	chain           string
	process         string
	source          string
	destination     string
	destinationPort string
	network         string
	appProtocol     string
	fromOutbound    string
}

type connectionState struct {
	key           metricKey
	uploadTotal   int64
	downloadTotal int64
}

type store struct {
	mu       sync.Mutex
	counters map[metricKey]float64
	conns    map[string]*connectionState
	up       bool
}

func newStore() *store {
	return &store{
		counters: make(map[metricKey]float64),
		conns:    make(map[string]*connectionState),
	}
}

func (s *store) setUp(value bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.up = value
}

func (s *store) add(key metricKey, value int64) {
	if value <= 0 {
		return
	}
	s.counters[key] += float64(value)
}

func (s *store) handle(events []connectionEvent, reset bool) {
	s.mu.Lock()
	defer s.mu.Unlock()

	seen := make(map[string]bool)
	for i := range events {
		event := &events[i]
		if reset && event.id != "" {
			seen[event.id] = true
		}
		switch event.kind {
		case eventNew:
			if event.connection == nil {
				continue
			}
			key := labelsFor(event.connection)
			state, exists := s.conns[event.id]
			if !exists {
				upload := event.connection.uploadTotal
				download := event.connection.downloadTotal
				s.add(withDirection(key, "upload"), upload)
				s.add(withDirection(key, "download"), download)
				s.conns[event.id] = &connectionState{
					key:           key,
					uploadTotal:   upload,
					downloadTotal: download,
				}
				continue
			}
			if event.connection.uploadTotal >= state.uploadTotal {
				s.add(withDirection(key, "upload"), event.connection.uploadTotal-state.uploadTotal)
				state.uploadTotal = event.connection.uploadTotal
			} else {
				state.uploadTotal = event.connection.uploadTotal
			}
			if event.connection.downloadTotal >= state.downloadTotal {
				s.add(withDirection(key, "download"), event.connection.downloadTotal-state.downloadTotal)
				state.downloadTotal = event.connection.downloadTotal
			} else {
				state.downloadTotal = event.connection.downloadTotal
			}
			state.key = key
		case eventUpdate:
			state, exists := s.conns[event.id]
			if !exists {
				continue
			}
			s.add(withDirection(state.key, "upload"), event.uploadDelta)
			s.add(withDirection(state.key, "download"), event.downloadDelta)
			if event.uploadDelta > 0 {
				state.uploadTotal += event.uploadDelta
			}
			if event.downloadDelta > 0 {
				state.downloadTotal += event.downloadDelta
			}
		case eventClosed:
			state, exists := s.conns[event.id]
			if !exists {
				continue
			}
			if event.connection != nil {
				key := labelsFor(event.connection)
				if event.connection.uploadTotal >= state.uploadTotal {
					s.add(withDirection(key, "upload"), event.connection.uploadTotal-state.uploadTotal)
				}
				if event.connection.downloadTotal >= state.downloadTotal {
					s.add(withDirection(key, "download"), event.connection.downloadTotal-state.downloadTotal)
				}
			}
			delete(s.conns, event.id)
		}
	}

	if reset {
		for id := range s.conns {
			if !seen[id] {
				delete(s.conns, id)
			}
		}
	}
}

func withDirection(key metricKey, direction string) metricKey {
	key.direction = direction
	return key
}

func labelsFor(c *connection) metricKey {
	source, _ := splitHostPort(c.source)
	destinationHost, destinationPort := splitHostPort(c.destination)
	destination := destinationHost
	if c.domain != "" {
		destination = c.domain
	}
	rule := c.rule
	if rule == "" {
		rule = "final"
	}
	return metricKey{
		inbound:         fallback(c.inbound),
		rule:            rule,
		outbound:        fallback(c.outbound),
		chain:           fallback(strings.Join(c.chain, ",")),
		process:         fallback(c.process.processPath),
		source:          fallback(source),
		destination:     fallback(destination),
		destinationPort: fallback(destinationPort),
		network:         fallback(c.network),
		appProtocol:     fallback(c.protocol),
		fromOutbound:    fallback(c.fromOutbound),
	}
}

func fallback(value string) string {
	if value == "" {
		return "unknown"
	}
	return value
}

func splitHostPort(value string) (string, string) {
	if value == "" {
		return "", ""
	}
	host, port, err := net.SplitHostPort(value)
	if err != nil {
		return value, ""
	}
	return host, port
}

func (s *store) metrics(writer http.ResponseWriter, request *http.Request) {
	if request.URL.Path != metricsPath {
		http.NotFound(writer, request)
		return
	}

	s.mu.Lock()
	type sample struct {
		key   metricKey
		value float64
	}
	samples := make([]sample, 0, len(s.counters))
	for key, value := range s.counters {
		samples = append(samples, sample{key: key, value: value})
	}
	up := s.up
	s.mu.Unlock()

	sort.Slice(samples, func(i, j int) bool {
		return samples[i].key.sortKey() < samples[j].key.sortKey()
	})

	writer.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
	fmt.Fprintln(writer, "# HELP singbox_exporter_up Whether the sing-box connection stream is connected.")
	fmt.Fprintln(writer, "# TYPE singbox_exporter_up gauge")
	if up {
		fmt.Fprintln(writer, "singbox_exporter_up 1")
	} else {
		fmt.Fprintln(writer, "singbox_exporter_up 0")
	}
	fmt.Fprintln(writer, "# HELP singbox_connection_traffic_bytes_total Traffic bytes attributed to sing-box connections.")
	fmt.Fprintln(writer, "# TYPE singbox_connection_traffic_bytes_total counter")
	for _, sample := range samples {
		fmt.Fprintf(writer, "singbox_connection_traffic_bytes_total%s %s\n", sample.key.labels(), strconv.FormatFloat(sample.value, 'f', 0, 64))
	}
}

func (key metricKey) sortKey() string {
	return strings.Join([]string{
		key.direction,
		key.inbound,
		key.rule,
		key.outbound,
		key.chain,
		key.process,
		key.source,
		key.destination,
		key.destinationPort,
		key.network,
		key.appProtocol,
		key.fromOutbound,
	}, "\x00")
}

func (key metricKey) labels() string {
	values := []struct {
		name  string
		value string
	}{
		{"direction", key.direction},
		{"inbound", key.inbound},
		{"rule", key.rule},
		{"outbound", key.outbound},
		{"chain", key.chain},
		{"process", key.process},
		{"source", key.source},
		{"destination", key.destination},
		{"destination_port", key.destinationPort},
		{"network", key.network},
		{"app_protocol", key.appProtocol},
		{"from_outbound", key.fromOutbound},
	}
	var builder strings.Builder
	builder.WriteByte('{')
	for index, label := range values {
		if index > 0 {
			builder.WriteByte(',')
		}
		builder.WriteString(label.name)
		builder.WriteString(`="`)
		builder.WriteString(escapeLabel(label.value))
		builder.WriteByte('"')
	}
	builder.WriteByte('}')
	return builder.String()
}

func escapeLabel(value string) string {
	value = strings.ReplaceAll(value, `\`, `\\`)
	value = strings.ReplaceAll(value, `"`, `\"`)
	value = strings.ReplaceAll(value, "\n", `\n`)
	return value
}

func parseConnectionEvents(data []byte) ([]connectionEvent, bool, error) {
	var events []connectionEvent
	var reset bool
	for len(data) > 0 {
		number, wireType, tagLength := protowire.ConsumeTag(data)
		if tagLength < 0 {
			return nil, false, protowire.ParseError(tagLength)
		}
		data = data[tagLength:]
		switch {
		case number == 1 && wireType == protowire.BytesType:
			value, length := protowire.ConsumeBytes(data)
			if length < 0 {
				return nil, false, protowire.ParseError(length)
			}
			event, err := parseConnectionEvent(value)
			if err != nil {
				return nil, false, err
			}
			events = append(events, event)
			data = data[length:]
		case number == 2 && wireType == protowire.VarintType:
			value, length := protowire.ConsumeVarint(data)
			if length < 0 {
				return nil, false, protowire.ParseError(length)
			}
			reset = value != 0
			data = data[length:]
		default:
			length := protowire.ConsumeFieldValue(number, wireType, data)
			if length < 0 {
				return nil, false, protowire.ParseError(length)
			}
			data = data[length:]
		}
	}
	return events, reset, nil
}

func parseConnectionEvent(data []byte) (connectionEvent, error) {
	var event connectionEvent
	for len(data) > 0 {
		number, wireType, tagLength := protowire.ConsumeTag(data)
		if tagLength < 0 {
			return event, protowire.ParseError(tagLength)
		}
		data = data[tagLength:]
		switch {
		case number == 1 && wireType == protowire.VarintType:
			value, length := protowire.ConsumeVarint(data)
			if length < 0 {
				return event, protowire.ParseError(length)
			}
			event.kind = int32(value)
			data = data[length:]
		case number == 2 && wireType == protowire.BytesType:
			value, length := protowire.ConsumeBytes(data)
			if length < 0 {
				return event, protowire.ParseError(length)
			}
			event.id = string(value)
			data = data[length:]
		case number == 3 && wireType == protowire.BytesType:
			value, length := protowire.ConsumeBytes(data)
			if length < 0 {
				return event, protowire.ParseError(length)
			}
			connection, err := parseConnection(value)
			if err != nil {
				return event, err
			}
			event.connection = connection
			data = data[length:]
		case number == 4 && wireType == protowire.VarintType:
			value, length := protowire.ConsumeVarint(data)
			if length < 0 {
				return event, protowire.ParseError(length)
			}
			event.uploadDelta = int64(value)
			data = data[length:]
		case number == 5 && wireType == protowire.VarintType:
			value, length := protowire.ConsumeVarint(data)
			if length < 0 {
				return event, protowire.ParseError(length)
			}
			event.downloadDelta = int64(value)
			data = data[length:]
		default:
			length := protowire.ConsumeFieldValue(number, wireType, data)
			if length < 0 {
				return event, protowire.ParseError(length)
			}
			data = data[length:]
		}
	}
	return event, nil
}

func parseConnection(data []byte) (*connection, error) {
	result := &connection{}
	for len(data) > 0 {
		number, wireType, tagLength := protowire.ConsumeTag(data)
		if tagLength < 0 {
			return nil, protowire.ParseError(tagLength)
		}
		data = data[tagLength:]
		bytesField := func() ([]byte, error) {
			data = data
			value, length := protowire.ConsumeBytes(data)
			if length < 0 {
				return nil, protowire.ParseError(length)
			}
			data = data[length:]
			return value, nil
		}
		switch {
		case number == 2 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.inbound = string(value)
		case number == 3 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.inboundType = string(value)
		case number == 5 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.network = string(value)
		case number == 6 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.source = string(value)
		case number == 7 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.destination = string(value)
		case number == 8 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.domain = string(value)
		case number == 9 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.protocol = string(value)
		case number == 11 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.fromOutbound = string(value)
		case number == 16 && wireType == protowire.VarintType:
			value, length := protowire.ConsumeVarint(data)
			if length < 0 {
				return nil, protowire.ParseError(length)
			}
			result.uploadTotal = int64(value)
			data = data[length:]
		case number == 17 && wireType == protowire.VarintType:
			value, length := protowire.ConsumeVarint(data)
			if length < 0 {
				return nil, protowire.ParseError(length)
			}
			result.downloadTotal = int64(value)
			data = data[length:]
		case number == 18 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.rule = string(value)
		case number == 19 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.outbound = string(value)
		case number == 21 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			result.chain = append(result.chain, string(value))
		case number == 22 && wireType == protowire.BytesType:
			value, err := bytesField()
			if err != nil {
				return nil, err
			}
			process, err := parseProcessInfo(value)
			if err != nil {
				return nil, err
			}
			result.process = process
		default:
			length := protowire.ConsumeFieldValue(number, wireType, data)
			if length < 0 {
				return nil, protowire.ParseError(length)
			}
			data = data[length:]
		}
	}
	return result, nil
}

func parseProcessInfo(data []byte) (processInfo, error) {
	var result processInfo
	for len(data) > 0 {
		number, wireType, tagLength := protowire.ConsumeTag(data)
		if tagLength < 0 {
			return result, protowire.ParseError(tagLength)
		}
		data = data[tagLength:]
		switch {
		case number == 1 && wireType == protowire.VarintType:
			value, length := protowire.ConsumeVarint(data)
			if length < 0 {
				return result, protowire.ParseError(length)
			}
			result.processID = uint32(value)
			data = data[length:]
		case number == 2 && wireType == protowire.VarintType:
			value, length := protowire.ConsumeVarint(data)
			if length < 0 {
				return result, protowire.ParseError(length)
			}
			result.userID = int32(value)
			data = data[length:]
		case number == 3 && wireType == protowire.BytesType:
			value, length := protowire.ConsumeBytes(data)
			if length < 0 {
				return result, protowire.ParseError(length)
			}
			result.userName = string(value)
			data = data[length:]
		case number == 4 && wireType == protowire.BytesType:
			value, length := protowire.ConsumeBytes(data)
			if length < 0 {
				return result, protowire.ParseError(length)
			}
			result.processPath = string(value)
			data = data[length:]
		default:
			length := protowire.ConsumeFieldValue(number, wireType, data)
			if length < 0 {
				return result, protowire.ParseError(length)
			}
			data = data[length:]
		}
	}
	return result, nil
}

func encodeSubscribeRequest(interval time.Duration) []byte {
	message := protowire.AppendTag(nil, 1, protowire.VarintType)
	message = protowire.AppendVarint(message, uint64(interval.Nanoseconds()))
	return message
}

func consume(ctx context.Context, connection *grpc.ClientConn, interval time.Duration, state *store) error {
	stream, err := connection.NewStream(ctx, &grpc.StreamDesc{ServerStreams: true}, "/daemon.StartedService/SubscribeConnections")
	if err != nil {
		return err
	}
	if err := stream.SendMsg(&rawMessage{data: encodeSubscribeRequest(interval)}); err != nil {
		return err
	}
	if err := stream.CloseSend(); err != nil {
		return err
	}
	for {
		var message rawMessage
		if err := stream.RecvMsg(&message); err != nil {
			return err
		}
		events, reset, err := parseConnectionEvents(message.data)
		if err != nil {
			return err
		}
		state.setUp(true)
		state.handle(events, reset)
	}
}

const metricsPath = "/metrics"

func envOr(name, fallback string) string {
	if value := os.Getenv(name); value != "" {
		return value
	}
	return fallback
}

func main() {
	apiURL := flag.String("api", envOr("SINGBOX_API_URL", "http://127.0.0.1:9091"), "sing-box API URL")
	listen := flag.String("listen", envOr("SINGBOX_EXPORTER_LISTEN", "0.0.0.0:9102"), "address to listen on")
	interval := flag.Duration("interval", time.Second, "connection snapshot interval")
	flag.Parse()

	target := strings.TrimPrefix(*apiURL, "http://")
	target = strings.TrimPrefix(target, "https://")
	target = strings.TrimSuffix(target, "/")

	connection, err := grpc.DialContext(context.Background(), target,
		grpc.WithTransportCredentials(insecure.NewCredentials()),
		grpc.WithDefaultCallOptions(grpc.ForceCodec(rawCodec{})),
	)
	if err != nil {
		log.Fatal(err)
	}
	defer connection.Close()

	state := newStore()
	mux := http.NewServeMux()
	mux.HandleFunc(metricsPath, state.metrics)
	server := &http.Server{
		Addr:              *listen,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}
	go func() {
		log.Printf("singbox-exporter listening on %s", *listen)
		if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatal(err)
		}
	}()

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	for {
		state.setUp(false)
		err := consume(ctx, connection, *interval, state)
		if ctx.Err() != nil {
			break
		}
		log.Printf("connection stream ended: %v", err)
		select {
		case <-ctx.Done():
		case <-time.After(3 * time.Second):
		}
	}

	shutdownContext, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = server.Shutdown(shutdownContext)
}
