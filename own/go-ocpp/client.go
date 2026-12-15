// SPDX-License-Identifier: MIT
package main

// `client run` and `client <Action>`: a station, go-ocpp's client.Client.

import (
	"context"
	"crypto/tls"
	"fmt"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/otfabric/go-ocpp"
	"github.com/otfabric/go-ocpp/client"
)

func commandClient(args []string) error {
	if len(args) == 0 || strings.HasPrefix(args[0], "--") {
		return usagef("client needs 'run' or an action")
	}
	mode, run := args[0], args[0] == "run"
	known := []string{"version", "url", "station", "fixture", "security-profile", "tls-dir", "compression",
		"connect-timeout-ms", "timeout-ms"}
	if run {
		known = append(known, "hold-ms", "ready-file", "control-socket", "reconnect")
	} else {
		known = append(known, "payload")
	}
	f, err := parseFlags(args[1:], known...)
	if err != nil {
		return err
	}
	if len(f.positional) > 0 {
		return usagef("unexpected argument %q", f.positional[0])
	}
	action := ""
	if !run {
		if action, err = actionOf(mode); err != nil {
			return err
		}
	}
	if !f.has("url") {
		return usagef("--url is required")
	}
	url := f.get("url", "")
	if !strings.HasPrefix(url, "ws://") && !strings.HasPrefix(url, "wss://") {
		return usagef("--url must start with ws:// or wss://")
	}
	connectTimeoutMs, err := f.number("connect-timeout-ms", 5000, 1, 3600000)
	if err != nil {
		return err
	}
	timeoutMs, err := f.number("timeout-ms", 10000, 1, 3600000)
	if err != nil {
		return err
	}
	var holdMs int64
	if run {
		if holdMs, err = f.number("hold-ms", 0, 0, 1<<31); err != nil {
			return err
		}
	}
	payload := map[string]any{}
	if !run {
		if payload, err = payloadOf(f); err != nil {
			return err
		}
	}
	version, err := versionOf(f)
	if err != nil {
		return err
	}
	profile, err := securityProfileOf(f)
	if err != nil {
		return err
	}
	if strings.HasPrefix(url, "wss://") != (profile >= 2) {
		return usagef("--url must be wss:// with security profiles 2 and 3, and ws:// otherwise")
	}
	opts := connectOptions{profile: profile, compression: f.has("compression")}
	if profile >= 2 {
		if opts.tls, err = clientTLS(f.get("tls-dir", ""), profile); err != nil {
			return err
		}
	}
	if !run {
		// What the station cannot send is refused before the fixture is read
		// and before any network access; execute refuses it before it uses
		// the fixture or a connection.
		pre := &endpoint{version: version, role: "station", tracker: newTracker(false)}
		if doc := pre.execute(f.get("station", ""), action, payload, timeoutMs, refuseCaller{}, nil); doc.errCode == "unsupported" {
			writeLine(doc.object())
			return exitCode(5)
		}
	}
	fx, err := fixtureOf(f, version)
	if err != nil {
		return err
	}
	base := strings.TrimRight(url, "/")
	station := f.get("station", fx.firstStation)
	fullURL := base
	if station != "" {
		fullURL = base + "/" + station
	} else {
		// go-ocpp takes the identity from the last segment of the URL.
		station = base[strings.LastIndex(base, "/")+1:]
	}
	if _, ok := fx.stations[station]; (profile == 1 || profile == 2) && !ok {
		return usagef("--station %q is not in the fixture: security profiles 1 and 2 need its password", station)
	}
	connectTimeout := time.Duration(connectTimeoutMs) * time.Millisecond
	if run {
		opts.reconnect = f.has("reconnect")
		return exitCode(clientRun(version, fullURL, station, fx, opts, connectTimeout, holdMs,
			f.get("ready-file", readyFile), f.get("control-socket", controlSocket)))
	}

	started := time.Now()
	e := &endpoint{version: version, fixture: fx, role: "station", tracker: newTracker(false)}
	conn, err := connectStation(fullURL, station, e, opts, connectTimeout)
	var doc resultDoc
	if err != nil {
		doc = resultDoc{version: version, operation: action, request: payload, errCode: "connect-failed",
			errMsg: fmt.Sprintf("%s: %v", fullURL, err)}
	} else {
		doc = e.execute(station, action, payload, timeoutMs, conn.client, conn.current())
		conn.client.Close()
	}
	doc.elapsedMs = time.Since(started).Milliseconds()
	writeLine(doc.object())
	return exitCode(exitCodeOf(doc.errCode))
}

// refuseCaller is never called: execute refuses an unsupported action
// before it calls.
type refuseCaller struct{}

func (refuseCaller) Call(context.Context, string, any, any) error { return ocpp.ErrNotConnected }

// stationConn is a station's connection. With --reconnect go-ocpp redials
// after a lost connection (client.WithReconnect), and closed is replaced for
// each new connection.
type stationConn struct {
	client *client.Client
	mu     sync.Mutex
	closed chan struct{} // the current connection is gone
	err    error         // why it was lost; nil after a local Close
	// compression: whether the handshake negotiated permessage-deflate
	// (go-ocpp's ConnInfo.Compression, from OnConnect).
	compression bool
	// With client run --reconnect: called, outside mu, for each connection
	// that closes and each further one that opens. go-ocpp reports them in
	// order, one at a time.
	onClosed func(err error)
	onOpened func(compression bool)
}

// current is the closed channel of the current connection.
func (c *stationConn) current() chan struct{} {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.closed
}

// connectOptions are the transport settings of a station.
type connectOptions struct {
	profile     int
	tls         *tls.Config // profiles 2 and 3
	compression bool        // offer permessage-deflate
	reconnect   bool        // client run --reconnect
}

// maxMessageSize is the largest message go-ocpp accepts, in both roles
// (WithMaxMessageSize; go-ocpp's default is 64 KiB): the contract sends
// messages of 128 KiB.
const maxMessageSize = 1 << 20

// reconnectPing is the WebSocket ping interval of client run --reconnect
// (client.WithPingInterval; go-ocpp's default is none): without pings a
// connection whose packets are dropped is not found lost until a CALL times
// out.
const reconnectPing = 10 * time.Second

// connectStation connects with go-ocpp; the error says why it could not.
func connectStation(url, station string, e *endpoint, opts connectOptions, connectTimeout time.Duration) (*stationConn, error) {
	vi := versions[e.version]
	conn := &stationConn{closed: make(chan struct{})}
	// go-ocpp (v0.7.0) reports OnConnect after the client's lock is released:
	// on the goroutine of Connect before it returns, unless a report is already
	// running on another goroutine (after a connection lost at once), which
	// then reports it. Connect waits for it below.
	reported := make(chan struct{})
	var reportOnce sync.Once
	m := &metrics{t: e.tracker, connected: func(info ocpp.ConnInfo) {
		conn.mu.Lock()
		conn.compression = info.Compression
		var notify func(bool)
		select {
		case <-conn.closed:
			// A connection after a lost one (--reconnect).
			conn.closed, conn.err = make(chan struct{}), nil
			notify = conn.onOpened
		default:
		}
		conn.mu.Unlock()
		reportOnce.Do(func() { close(reported) })
		if notify != nil {
			notify(info.Compression)
		}
	}, disconnected: func(_ ocpp.ConnInfo, err error) {
		conn.mu.Lock()
		select {
		case <-conn.closed:
			conn.mu.Unlock()
			return
		default:
		}
		conn.err = err
		close(conn.closed)
		notify := conn.onClosed
		conn.mu.Unlock()
		if notify != nil {
			notify(err)
		}
	}}
	options := []client.Option{
		client.WithHandler(vi.version, e.dispatcher()),
		client.WithVersions(vi.version),
		client.WithHandshakeTimeout(connectTimeout),
		client.WithResponseTimeout(time.Hour), // every call has the deadline of its --timeout-ms
		client.WithFrameObserver(e.tracker.observe),
		client.WithCallInterceptor(e.tracker.intercept),
		client.WithMetrics(m),
		client.WithLogger(logger()),
		client.WithMaxMessageSize(maxMessageSize),
	}
	if opts.reconnect {
		// go-ocpp's own redial, with its default back-off.
		options = append(options, client.WithReconnect(client.DefaultReconnect()),
			client.WithPingInterval(reconnectPing))
	}
	if opts.tls != nil {
		options = append(options, client.WithTLS(opts.tls))
	} else {
		options = append(options, client.WithInsecureTransport())
	}
	if opts.profile == 1 || opts.profile == 2 {
		options = append(options, client.WithBasicAuth(station, e.fixture.password(station)))
	}
	if opts.compression {
		options = append(options, client.WithCompression())
	}
	c, err := client.New(url, options...)
	if err != nil {
		return nil, err
	}
	conn.client = c
	ctx, cancel := context.WithTimeout(context.Background(), connectTimeout)
	defer cancel()
	if err := c.Connect(ctx); err != nil {
		c.Close()
		return nil, err
	}
	awaitReport(ctx, reported)
	return conn, nil
}

// awaitReport waits until reported is closed or ctx ends: a Connect that
// returned nil has recorded its OnConnect, which comes unless a callback does
// not return.
func awaitReport(ctx context.Context, reported <-chan struct{}) {
	select {
	case <-reported:
	case <-ctx.Done():
	}
}

func clientRun(version, fullURL, station string, fx *fixture, opts connectOptions, connectTimeout time.Duration,
	holdMs int64, ready, controlPath string) int {
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT)
	e := &endpoint{version: version, fixture: fx, role: "station", tracker: newTracker(true)}
	conn, err := connectStation(fullURL, station, e, opts, connectTimeout)
	if err != nil {
		event("connection-failed", station, "url", fullURL, "detail", err.Error())
		event("stopped", "")
		return 3
	}
	conn.mu.Lock()
	compression := conn.compression
	conn.mu.Unlock()
	event("connection-opened", station, "subprotocol", conn.client.Version().Subprotocol(), "remote", fullURL,
		"compression", compression)
	if opts.reconnect {
		// go-ocpp keeps redialling; each connection reports its open and its
		// close.
		conn.mu.Lock()
		conn.onClosed = func(err error) {
			code, reason := closeOf(err)
			event("connection-closed", station, "code", code, "reason", reason)
		}
		conn.onOpened = func(compression bool) {
			event("connection-opened", station, "subprotocol", conn.client.Version().Subprotocol(), "remote", fullURL,
				"compression", compression)
		}
		select {
		case <-conn.closed:
			// Closed before the handler was set.
			code, reason := closeOf(conn.err)
			event("connection-closed", station, "code", code, "reason", reason)
		default:
		}
		conn.mu.Unlock()
	}
	control, err := serveControl(controlPath, func(wanted *string, action string, payload map[string]any,
		timeoutMs int64) resultDoc {
		closed := conn.current()
		select {
		case <-closed:
			return resultDoc{version: version, operation: action, request: payload, errCode: "not-connected",
				errMsg: "the connection is closed"}
		default:
		}
		if wanted != nil && *wanted != "" && *wanted != station {
			return resultDoc{version: version, operation: action, request: payload, errCode: "not-connected",
				errMsg: fmt.Sprintf("no open connection for station %q", *wanted)}
		}
		return e.execute(station, action, payload, timeoutMs, conn.client, closed)
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "client: cannot open the control socket %s: %v\n", controlPath, err)
		conn.client.Close()
		return 3
	}
	if err := os.WriteFile(ready, []byte("ready\n"), 0o644); err != nil {
		fmt.Fprintf(os.Stderr, "client: cannot write %s: %v\n", ready, err)
		return 1
	}
	event("ready", station, "version", version, "url", fullURL)

	var hold <-chan time.Time
	if holdMs > 0 {
		hold = time.After(time.Duration(holdMs) * time.Millisecond)
	}
	var lostC <-chan struct{}
	if !opts.reconnect {
		lostC = conn.current()
	}
	lost := false
	select {
	case <-signals:
	case <-hold:
	case <-lostC:
		lost = true
	}
	_ = os.Remove(ready)
	control.Close()
	if opts.reconnect {
		conn.mu.Lock()
		conn.onClosed, conn.onOpened = nil, nil
		closed := conn.closed
		conn.mu.Unlock()
		select {
		case <-closed:
			// Its close is reported; go-ocpp may be waiting to redial,
			// which Close ends.
			conn.client.Close()
			event("stopped", "")
			return 0
		default:
		}
	}
	if lost {
		conn.mu.Lock()
		code, reason := closeOf(conn.err)
		conn.mu.Unlock()
		event("connection-closed", station, "code", code, "reason", reason)
		event("stopped", "")
		return 1
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	_ = conn.client.Shutdown(ctx)
	cancel()
	// go-ocpp closes the connection with status 1000 and no reason.
	event("connection-closed", station, "code", 1000, "reason", "")
	event("stopped", "")
	return 0
}
