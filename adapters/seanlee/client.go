// SPDX-License-Identifier: MIT
package main

// `client run` and `client <Action>`: a station, seanlee0923/ocpp's station.Station.

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net/url"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/seanlee0923/ocpp/station"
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
	rawURL := f.get("url", "")
	if !strings.HasPrefix(rawURL, "ws://") && !strings.HasPrefix(rawURL, "wss://") {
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
	if strings.HasPrefix(rawURL, "wss://") != (profile >= 2) {
		return usagef("--url must be wss:// with security profiles 2 and 3, and ws:// otherwise")
	}
	opts := connectOptions{profile: profile}
	if profile >= 2 {
		if opts.tls, err = clientTLS(f.get("tls-dir", ""), profile); err != nil {
			return err
		}
	}
	if f.has("compression") {
		// station.Config has no way to offer permessage-deflate (only the CSMS negotiates it).
		return unsupportedError{"--compression: seanlee0923/ocpp's station cannot offer permessage-deflate"}
	}
	if f.has("station") && f.get("station", "") == "" {
		return unsupportedError{"--station \"\": seanlee0923/ocpp's station requires an identity and appends it to the URL"}
	}
	if !run {
		// What the station cannot send is refused before the fixture is read
		// and before any network access; execute refuses it before it uses
		// the fixture or a connection.
		pre := newEndpoint(version, nil, "station", false)
		if doc := pre.execute(f.get("station", ""), action, payload, timeoutMs, nil, nil); doc.errCode == "unsupported" {
			writeLine(doc.object())
			return exitCode(5)
		}
	}
	fx, err := fixtureOf(f, version)
	if err != nil {
		return err
	}
	base := strings.TrimRight(rawURL, "/")
	id := f.get("station", fx.firstStation)
	if _, ok := fx.stations[id]; (profile == 1 || profile == 2) && !ok {
		return usagef("--station %q is not in the fixture: security profiles 1 and 2 need its password", id)
	}
	fullURL := base + "/" + url.PathEscape(id)
	connectTimeout := time.Duration(connectTimeoutMs) * time.Millisecond
	if run {
		return exitCode(clientRun(version, base, fullURL, id, fx, opts, connectTimeout, holdMs, f.has("reconnect"),
			f.get("ready-file", readyFile), f.get("control-socket", controlSocket)))
	}

	started := time.Now()
	e := newEndpoint(version, fx, "station", false)
	conn, err := connectStation(base, id, e, opts, connectTimeout, false)
	var doc resultDoc
	if err != nil {
		doc = resultDoc{version: version, operation: action, request: payload, errCode: "connect-failed",
			errMsg: fmt.Sprintf("%s: %v", fullURL, err)}
	} else {
		doc = e.execute(id, action, payload, timeoutMs, &target{station: conn.station}, conn.current())
		conn.close()
	}
	doc.elapsedMs = time.Since(started).Milliseconds()
	writeLine(doc.object())
	return exitCode(exitCodeOf(doc.errCode))
}

// stationConn is a station's connection. With --reconnect, Run re-dials
// after a lost connection (station.ReconnectPolicy) and closed is replaced
// for each new connection.
type stationConn struct {
	station *station.Station
	cancel  context.CancelFunc // ends Run
	stopped chan struct{}      // Run returned
	mu      sync.Mutex
	closed  chan struct{} // the current connection is gone
	err     error         // why it was lost
	dialErr error         // why the last dial failed
	// With client run --reconnect: called, outside mu, for each connection
	// that closes and each further one that opens.
	onClosed func(err error)
	onOpened func()
	// With client run --reconnect, once connected: called, outside mu,
	// for each re-dial that fails.
	onRedialFailed func(err error)
}

// current is the closed channel of the current connection.
func (c *stationConn) current() chan struct{} {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.closed
}

// close stops the station: seanlee0923/ocpp sends the close frame 1000
// "station stopped" and closes the TCP connection.
func (c *stationConn) close() {
	c.station.Stop()
	select {
	case <-c.stopped:
	case <-time.After(5 * time.Second):
	}
	c.cancel()
}

// connectOptions are the transport settings of a station.
type connectOptions struct {
	profile int
	tls     *tls.Config // profiles 2 and 3
}

// connectStation connects with seanlee0923/ocpp: one attempt (no
// ReconnectPolicy), or with reconnect seanlee0923/ocpp's ReconnectPolicy
// with its defaults; the error says why it could not.
func connectStation(base, id string, e *endpoint, opts connectOptions, connectTimeout time.Duration,
	reconnect bool) (*stationConn, error) {
	vi := versions[e.version]
	conn := &stationConn{closed: make(chan struct{}), stopped: make(chan struct{})}
	connected := make(chan struct{})
	var first sync.Once
	cfg := station.Config{
		URL:       base,
		Identity:  id,
		Version:   vi.wire,
		TLSConfig: opts.tls,
		// Every CALL has the deadline of its --timeout-ms.
		CallTimeout:      time.Hour,
		HandshakeTimeout: connectTimeout,
		// Run calls OnConnect and OnDisconnect on its own goroutine, in
		// order, once per connection.
		OnConnect: func(*station.Station) {
			conn.mu.Lock()
			var notify func()
			select {
			case <-conn.closed:
				// A connection after a lost one (--reconnect).
				conn.closed, conn.err = make(chan struct{}), nil
				notify = conn.onOpened
			default:
			}
			conn.mu.Unlock()
			first.Do(func() { close(connected) })
			if notify != nil {
				notify()
			}
		},
		OnConnectError: func(_ *station.Station, err error) {
			conn.mu.Lock()
			conn.dialErr = err
			notify := conn.onRedialFailed
			conn.mu.Unlock()
			if notify != nil {
				notify(err)
			}
		},
		OnDisconnect: func(_ *station.Station, err error) {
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
		},
	}
	if reconnect {
		// seanlee0923/ocpp's own back-off, its defaults.
		cfg.ReconnectPolicy = &station.ReconnectPolicy{}
	}
	if opts.profile == 1 || opts.profile == 2 {
		cfg.BasicAuth = &station.BasicCredentials{Username: id, Password: e.fixture.password(id)}
	}
	st, err := station.New(cfg)
	if err != nil {
		return nil, err
	}
	for action, ops := range actionTable[e.version] {
		if !e.receives()[action] || !knows(e.version, action) || ops.send {
			continue
		}
		if err := ops.stationHandle(st, e.answerer(id, action)); err != nil {
			return nil, fmt.Errorf("cannot register %s: %w", action, err)
		}
	}
	conn.station = st
	ctx, cancel := context.WithCancel(context.Background())
	conn.cancel = cancel
	result := make(chan error, 1)
	go func() {
		result <- st.Run(ctx)
		close(conn.stopped)
	}()
	select {
	case <-connected:
		return conn, nil
	case err := <-result:
		cancel()
		if err == nil {
			err = errors.New("the station stopped before it connected")
		}
		return nil, err
	case <-time.After(connectTimeout):
		st.Stop()
		cancel()
		conn.mu.Lock()
		dialErr := conn.dialErr
		conn.mu.Unlock()
		if reconnect && dialErr != nil {
			// Run kept re-dialling; the last attempt's error says why.
			return nil, fmt.Errorf("no connection within --connect-timeout-ms: %w", dialErr)
		}
		return nil, errors.New("the WebSocket handshake did not complete within --connect-timeout-ms")
	}
}

func clientRun(version, base, fullURL, id string, fx *fixture, opts connectOptions, connectTimeout time.Duration,
	holdMs int64, reconnect bool, ready, controlPath string) int {
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT)
	e := newEndpoint(version, fx, "station", true)
	conn, err := connectStation(base, id, e, opts, connectTimeout, reconnect)
	if err != nil {
		event("connection-failed", id, "url", fullURL, "detail", err.Error())
		event("stopped", "")
		return 3
	}
	// station.Config cannot offer permessage-deflate.
	event("connection-opened", id, "subprotocol", string(conn.station.Version()), "remote", fullURL,
		"compression", false)
	if reconnect {
		// Run keeps re-dialling; each connection reports its open and its
		// close.
		conn.mu.Lock()
		conn.onClosed = func(err error) {
			code, reason := closeOf(err)
			event("connection-closed", id, "code", code, "reason", reason)
		}
		conn.onOpened = func() {
			event("connection-opened", id, "subprotocol", string(conn.station.Version()), "remote", fullURL,
				"compression", false)
		}
		conn.onRedialFailed = func(err error) {
			event("connection-failed", id, "url", fullURL, "detail", err.Error())
		}
		select {
		case <-conn.closed:
			// Closed before the handler was set.
			code, reason := closeOf(conn.err)
			event("connection-closed", id, "code", code, "reason", reason)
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
		if wanted != nil && *wanted != "" && *wanted != id {
			return resultDoc{version: version, operation: action, request: payload, errCode: "not-connected",
				errMsg: fmt.Sprintf("no open connection for station %q", *wanted)}
		}
		return e.execute(id, action, payload, timeoutMs, &target{station: conn.station}, closed)
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "client: cannot open the control socket %s: %v\n", controlPath, err)
		conn.close()
		return 3
	}
	if err := os.WriteFile(ready, []byte("ready\n"), 0o644); err != nil {
		fmt.Fprintf(os.Stderr, "client: cannot write %s: %v\n", ready, err)
		return 1
	}
	event("ready", id, "version", version, "url", fullURL)

	var hold <-chan time.Time
	if holdMs > 0 {
		hold = time.After(time.Duration(holdMs) * time.Millisecond)
	}
	var lostC <-chan struct{}
	if !reconnect {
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
	if reconnect {
		conn.mu.Lock()
		conn.onClosed, conn.onOpened, conn.onRedialFailed = nil, nil, nil
		closed := conn.closed
		conn.mu.Unlock()
		select {
		case <-closed:
			// Its close is reported; Run may be waiting to re-dial, which
			// Stop ends.
			conn.close()
			event("stopped", "")
			return 0
		default:
		}
	}
	if lost {
		conn.mu.Lock()
		code, reason := closeOf(conn.err)
		conn.mu.Unlock()
		event("connection-closed", id, "code", code, "reason", reason)
		conn.close()
		event("stopped", "")
		return 1
	}
	// Stopped or cancelled, seanlee0923/ocpp's station sends the close frame
	// 1000 "station stopped" before it closes the TCP connection
	// (stationConn.sendCloseFrame, since v0.6.1).
	conn.close()
	event("connection-closed", id, "code", 1000, "reason", "station stopped")
	event("stopped", "")
	return 0
}
