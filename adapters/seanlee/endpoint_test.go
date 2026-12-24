// SPDX-License-Identifier: MIT
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"os"
	"testing"
)

// events runs f with stdout captured and returns the JSON lines it wrote.
func events(t *testing.T, f func()) []map[string]any {
	t.Helper()
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout := os.Stdout
	os.Stdout = w
	defer func() { os.Stdout = stdout }()
	lines := make(chan []map[string]any)
	go func() {
		var out []map[string]any
		scanner := bufio.NewScanner(r)
		for scanner.Scan() {
			var line map[string]any
			if json.Unmarshal(scanner.Bytes(), &line) == nil {
				out = append(out, line)
			}
		}
		lines <- out
	}()
	f()
	os.Stdout = stdout
	w.Close()
	out := <-lines
	r.Close()
	return out
}

// TestCallAnsweredReportsWhatIsSent: an answer of the fixture that is not a
// valid confirmation of the library's types is answered with an InternalError
// CALLERROR, and call-answered reports that CALLERROR, not the payload.
func TestCallAnsweredReportsWhatIsSent(t *testing.T) {
	for _, c := range []struct {
		name, version, role, action string
		answer                      map[string]any
		refused                     bool
	}{
		{name: "1.6 CSMS, valid", version: "1.6", role: "csms", action: "Heartbeat",
			answer: map[string]any{"currentTime": "2026-11-15T00:00:00Z"}},
		{name: "1.6 CSMS, not a confirmation", version: "1.6", role: "csms", action: "Heartbeat",
			answer: map[string]any{"currentTime": 5}, refused: true},
		{name: "2.0.1 CSMS, not a confirmation", version: "2.0.1", role: "csms", action: "Heartbeat",
			answer: map[string]any{"currentTime": 5}, refused: true},
		{name: "1.6 station, not a valid confirmation", version: "1.6", role: "station", action: "ClearCache",
			answer: map[string]any{"status": "Bogus"}, refused: true},
		{name: "2.0.1 station, not a valid confirmation", version: "2.0.1", role: "station", action: "ClearCache",
			answer: map[string]any{"status": "Bogus"}, refused: true},
		{name: "2.0.1 station, valid", version: "2.0.1", role: "station", action: "ClearCache",
			answer: map[string]any{"status": "Accepted"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			doc := map[string]any{"answers": map[string]any{c.role: map[string]any{c.action: map[string]any{"payload": c.answer}}}}
			e := newEndpoint(c.version, &fixture{doc: doc, version: c.version}, c.role, true)
			var err error
			got := events(t, func() {
				_, err = e.answerer("CP001", c.action)(context.Background(), json.RawMessage(`{}`))
			})
			var answered map[string]any
			for _, ev := range got {
				if ev["event"] == "call-answered" {
					answered = ev
				}
			}
			if answered == nil {
				t.Fatalf("no call-answered event in %v", got)
			}
			if c.refused {
				ce, _ := answered["error"].(map[string]any)
				if err == nil || ce["code"] != "InternalError" || answered["payload"] != nil {
					t.Fatalf("answer error %v, call-answered %v: want the InternalError CALLERROR", err, answered)
				}
				return
			}
			if err != nil || answered["error"] != nil || answered["payload"] == nil {
				t.Fatalf("answer error %v, call-answered %v: want the payload", err, answered)
			}
		})
	}
}

// TestOffersDeflate: connection-opened reports compression null, not false,
// when the station offered permessage-deflate.
func TestOffersDeflate(t *testing.T) {
	for _, c := range []struct {
		values []string
		want   bool
	}{
		{nil, false},
		{[]string{"permessage-deflate"}, true},
		{[]string{"x-unknown; a=1, permessage-deflate; client_max_window_bits"}, true},
		{[]string{"x-unknown", "permessage-deflate"}, true},
		{[]string{"x-permessage-deflate"}, false},
	} {
		if got := offersDeflate(c.values); got != c.want {
			t.Errorf("offersDeflate(%q) = %v, want %v", c.values, got, c.want)
		}
	}
}

// TestWireIsTheLibrarysEncoding: the request a result document and
// call-sent report is the one csms.Call and station.Call write, json.Marshal
// of the decoded request type, not the payload the test asked for.
func TestWireIsTheLibrarysEncoding(t *testing.T) {
	for _, c := range []struct {
		name, version, action, request, want string
	}{
		{name: "2.0.1 DataTransfer data null", version: "2.0.1", action: "DataTransfer",
			request: `{"vendorId":"v","messageId":"Null","data":null}`, want: `{"messageId":"Null","vendorId":"v"}`},
		{name: "1.6 SendLocalList empty list", version: "1.6", action: "SendLocalList",
			request: `{"listVersion":3,"updateType":"Full","localAuthorizationList":[]}`,
			want:    `{"listVersion":3,"updateType":"Full","localAuthorizationList":[]}`},
		{name: "1.6 Heartbeat", version: "1.6", action: "Heartbeat", request: `{}`, want: `{}`},
	} {
		t.Run(c.name, func(t *testing.T) {
			got, err := actionTable[c.version][c.action].wire(json.RawMessage(c.request))
			if err != nil {
				t.Fatal(err)
			}
			var g, w any
			if err := json.Unmarshal(got, &g); err != nil {
				t.Fatal(err)
			}
			_ = json.Unmarshal([]byte(c.want), &w)
			gb, _ := json.Marshal(g)
			wb, _ := json.Marshal(w)
			if string(gb) != string(wb) {
				t.Errorf("wire = %s, want %s", got, c.want)
			}
		})
	}
}
