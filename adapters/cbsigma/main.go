// SPDX-License-Identifier: MIT

// Command ocpp-interop is the ocpp-interop adapter for cB-Sigma/ocpp (Go),
// behind the container contract (docs/CONTAINER_CONTRACT.md): a reference
// CSMS and station for OCPP 1.6J, 2.0.1 and 2.1, with the OCPP 2.1 SEND and
// CALLRESULTERROR message types.
//
// The adapter is glue: argument parsing, fixture loading, the control socket
// and JSON output. Framing, schema validation, request routing, pending
// requests, timeouts, SEND, CALLRESULTERROR and the WebSocket transport are
// cB-Sigma's (packages ocpp, csms, chargepoint).
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// Set at build time (-ldflags -X).
var (
	adapterVersion   = "dev"
	upstreamVersion  = "unknown"
	upstreamRevision = "0000000000000000000000000000000000000000"
)

const (
	adapterName     = "cbsigma"
	schemaVersion   = "1.0"
	contractVersion = "0.9"
	readyFile       = "/run/ocpp-interop/ready"
	controlSocket   = "/run/ocpp-interop/control.sock"
)

var (
	actionName  = regexp.MustCompile(`^[A-Z][A-Za-z0-9]+$`)
	fixtureName = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)
)

const usage = `usage:
  ocpp-interop server --version V [--fixture PATH] [--bind-address ADDR] [--port N]
                      [--security-profile N] [--tls-dir DIR] [--ready-file PATH] [--control-socket PATH]
  ocpp-interop client run --version V --url URL [--station ID] [--fixture PATH] [--security-profile N]
                      [--tls-dir DIR] [--compression] [--connect-timeout-ms N] [--timeout-ms N] [--hold-ms N]
                      [--reconnect] [--ready-file PATH] [--control-socket PATH]
  ocpp-interop client <Action> --version V --url URL [--station ID] [--fixture PATH] [--payload JSON]
                      [--security-profile N] [--tls-dir DIR] [--compression] [--connect-timeout-ms N]
                      [--timeout-ms N]
  ocpp-interop call [--station ID] <Action> [--payload JSON] [--timeout-ms N] [--control-socket PATH]
  ocpp-interop print-capabilities
  ocpp-interop print-fixture --version V [NAME]
  ocpp-interop version`

// usageError: exit 2, nothing was sent.
type usageError struct{ msg string }

func (e usageError) Error() string { return e.msg }

// unsupportedError: exit 5, a version, role, profile, action or fixture
// answer this adapter does not support.
type unsupportedError struct{ msg string }

func (e unsupportedError) Error() string { return e.msg }

// fixtureError: exit 4, the fixture is missing or invalid.
type fixtureError struct{ msg string }

func (e fixtureError) Error() string { return e.msg }

func usagef(format string, args ...any) error { return usageError{fmt.Sprintf(format, args...)} }

func unsupportedf(format string, args ...any) error {
	return unsupportedError{fmt.Sprintf(format, args...)}
}

// flagSet holds `--name value` pairs and the positional arguments.
type flagSet struct {
	given      map[string]string
	positional []string
}

// switches are the flags without a value (docs/CONTAINER_CONTRACT.md, Commands).
var switches = map[string]bool{"compression": true, "reconnect": true}

func parseFlags(args []string, known ...string) (*flagSet, error) {
	allowed := map[string]bool{}
	for _, k := range known {
		allowed[k] = true
	}
	f := &flagSet{given: map[string]string{}}
	for i := 0; i < len(args); i++ {
		arg := args[i]
		if !strings.HasPrefix(arg, "--") {
			f.positional = append(f.positional, arg)
			continue
		}
		name := arg[2:]
		if !allowed[name] {
			return nil, usagef("unknown flag %q", arg)
		}
		if switches[name] {
			if _, dup := f.given[name]; dup {
				return nil, usagef("%s is given more than once", arg)
			}
			f.given[name] = "true"
			continue
		}
		if i+1 >= len(args) {
			return nil, usagef("%s needs a value", arg)
		}
		if _, dup := f.given[name]; dup {
			return nil, usagef("%s is given more than once", arg)
		}
		f.given[name] = args[i+1]
		i++
	}
	return f, nil
}

func (f *flagSet) get(name, fallback string) string {
	if v, ok := f.given[name]; ok {
		return v
	}
	return fallback
}

func (f *flagSet) has(name string) bool { _, ok := f.given[name]; return ok }

func (f *flagSet) number(name string, fallback, low, high int64) (int64, error) {
	text, ok := f.given[name]
	if !ok {
		return fallback, nil
	}
	if !regexp.MustCompile(`^[0-9]{1,12}$`).MatchString(text) {
		return 0, usagef("--%s: %q is not a number", name, text)
	}
	v, _ := strconv.ParseInt(text, 10, 64)
	if v < low || v > high {
		return 0, usagef("--%s: %d is not within %d..%d", name, v, low, high)
	}
	return v, nil
}

func versionOf(f *flagSet) (string, error) {
	if !f.has("version") {
		return "", usagef("--version is required")
	}
	v := f.get("version", "")
	if _, ok := versionDirs[v]; !ok {
		return "", usagef("--version: %q is not 1.6, 2.0.1 or 2.1", v)
	}
	if _, ok := versions[v]; !ok {
		return "", unsupportedf("OCPP %s is not supported by this adapter", v)
	}
	return v, nil
}

func securityProfileOf(f *flagSet) (int, error) {
	p, err := f.number("security-profile", 0, 0, 3)
	if err != nil {
		return 0, err
	}
	if f.has("tls-dir") && p < 2 {
		return 0, usagef("--tls-dir is for security profiles 2 and 3")
	}
	if p >= 2 && !f.has("tls-dir") {
		return 0, usagef("security profile %d needs --tls-dir", p)
	}
	return int(p), nil
}

func payloadOf(f *flagSet) (map[string]any, error) {
	var v any
	dec := json.NewDecoder(strings.NewReader(f.get("payload", "{}")))
	dec.UseNumber()
	if err := dec.Decode(&v); err != nil {
		return nil, usagef("--payload is not JSON: %v", err)
	}
	if dec.More() {
		return nil, usagef("--payload is not one JSON value")
	}
	obj, ok := v.(map[string]any)
	if !ok {
		return nil, usagef("--payload must be a JSON object")
	}
	return obj, nil
}

func actionOf(text string) (string, error) {
	if !actionName.MatchString(text) {
		return "", usagef("%q is not an OCPP action name", text)
	}
	return text, nil
}

func fixtureOf(f *flagSet, version string) (*fixture, error) {
	return loadFixture(f.get("fixture", defaultFixturePath(version)), version)
}

func main() {
	setupLogging()
	code := run(os.Args[1:])
	os.Exit(code)
}

func run(args []string) int {
	err := dispatch(args)
	var code exitCode
	var usage usageError
	var unsupported unsupportedError
	var invalid fixtureError
	switch {
	case err == nil:
		return 0
	case errors.As(err, &code):
		return int(code)
	case errors.As(err, &usage):
		fmt.Fprintf(os.Stderr, "usage error: %s\n%s\n", usage.msg, usageText())
		return 2
	case errors.As(err, &unsupported):
		fmt.Fprintf(os.Stderr, "unsupported: %s\n", unsupported.msg)
		return 5
	case errors.As(err, &invalid):
		fmt.Fprintf(os.Stderr, "invalid fixture: %s\n", invalid.msg)
		return 4
	default:
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		return 1
	}
}

func usageText() string { return usage }

// exitCode ends a command with that exit code, after it wrote its output.
type exitCode int

func (e exitCode) Error() string { return "exit " + strconv.Itoa(int(e)) }

func dispatch(args []string) error {
	if len(args) == 0 {
		return usagef("no command")
	}
	rest := args[1:]
	switch args[0] {
	case "server":
		return commandServer(rest)
	case "client":
		return commandClient(rest)
	case "call":
		return commandCall(rest)
	case "print-capabilities":
		if len(rest) > 0 {
			return usagef("print-capabilities takes no arguments")
		}
		writeLine(capabilities())
		return nil
	case "print-fixture":
		return commandPrintFixture(rest)
	case "version":
		if len(rest) > 0 {
			return usagef("version takes no arguments")
		}
		writeText(fmt.Sprintf("ocpp-interop-%s %s (cB-Sigma/ocpp %s, contract %s)", adapterName, adapterVersion,
			upstreamVersion, contractVersion))
		return nil
	default:
		return usagef("unknown command %q", args[0])
	}
}

func commandCall(args []string) error {
	f, err := parseFlags(args, "station", "payload", "timeout-ms", "control-socket")
	if err != nil {
		return err
	}
	if len(f.positional) != 1 {
		return usagef("exactly one action is required")
	}
	action, err := actionOf(f.positional[0])
	if err != nil {
		return err
	}
	payload, err := payloadOf(f)
	if err != nil {
		return err
	}
	timeoutMs, err := f.number("timeout-ms", 10000, 1, 3600000)
	if err != nil {
		return err
	}
	var station *string
	if s, ok := f.given["station"]; ok {
		station = &s
	}
	return exitCode(callControl(f.get("control-socket", controlSocket), station, action, payload, timeoutMs))
}

func commandPrintFixture(args []string) error {
	f, err := parseFlags(args, "version")
	if err != nil {
		return err
	}
	dir, ok := versionDirs[f.get("version", "")]
	if !ok {
		return usagef("--version 1.6, 2.0.1 or 2.1 is required")
	}
	if len(f.positional) > 1 {
		return usagef("at most one fixture name")
	}
	name := "baseline"
	if len(f.positional) == 1 {
		name = f.positional[0]
	}
	if !fixtureName.MatchString(name) {
		return usagef("%q is not a fixture name", name)
	}
	data, err := os.ReadFile(fixturesDir + "/" + dir + "/" + name + "/fixture.json")
	if err != nil {
		fmt.Fprintf(os.Stderr, "print-fixture: no fixture %q for OCPP %s in this image\n", name, f.get("version", ""))
		return exitCode(1)
	}
	writeRaw(data)
	return nil
}

// capabilities is the print-capabilities document. Only what the self-tests
// exercise is declared (REQUIREMENTS.md R4.2).
func capabilities() *object {
	names := make([]string, 0, len(versions))
	for v := range versions {
		names = append(names, v)
	}
	sort.Strings(names)
	byVersion := newObject()
	for _, v := range names {
		byVersion.set(v, versionCapabilities(v))
	}
	return newObject().
		set("schemaVersion", schemaVersion).
		set("adapter", adapterName).
		set("adapterVersion", adapterVersion).
		set("contractVersion", contractVersion).
		set("upstream", newObject().
			set("name", "cB-Sigma/ocpp").
			set("repository", "https://github.com/cB-Sigma/ocpp").
			set("version", upstreamVersion).
			set("revision", upstreamRevision).
			set("license", "Apache-2.0").
			set("language", "Go").
			set("independentEngine", true)).
		set("versions", byVersion)
}

func versionCapabilities(version string) *object {
	stationSends, csmsSends := declaredSends(version)
	// An end handles what the other end sends.
	stationHandles, csmsHandles := csmsSends, stationSends
	notes := []string{
		"cB-Sigma/ocpp's csms.Server (server) and chargepoint.Client (client), one OCPP version per process. A handler " +
			"for every action of the version answers from the fixture; cB-Sigma checks every request and answer against " +
			"the OCA schemas it embeds, and refuses a request outside them before the handler runs (no call-received).",
		"An action of OCPP " + version + " the receiving role gets without a fixture answer is answered NotImplemented, " +
			"an action the role does not receive NotSupported. A callError answer is an ocpp.RPCError of the kind whose " +
			"code it is (ErrKind.Code).",
		"The server refuses an identity the fixture does not list, wrong Basic credentials and a client certificate of " +
			"another identity in csms.Config.Authenticate: cB-Sigma answers HTTP 401 for each, also for an unknown " +
			"identity (the contract asks for 404). The event has the right reason.",
		"Compression: the CSMS accepts permessage-deflate (csms.Config.AcceptOptions) but does not say whether it was " +
			"negotiated (connection-opened compression null when offered); chargepoint.Config cannot offer it, so " +
			"client --compression exits 5 and the feature compression is false.",
		"client --station \"\" exits 5: chargepoint appends the identity to the URL.",
		"Message ids of CALLs are the adapter's (ocpp.NewMessageID, given with ocpp.WithMessageID); cB-Sigma picks the " +
			"id of a SEND itself and does not say which (messageId null on send-sent and in its result document).",
		"No protocol-error events: cB-Sigma has no hook for a frame it cannot read.",
		"OCPP 2.1 SEND and CALLRESULTERROR (contract 0.6): SENDs are sent with Station.Send and Client.Send and reach " +
			"the handlers with ocpp.IsSend; an invalid CALLRESULT is answered with a CALLRESULTERROR by cB-Sigma " +
			"(Conn.CheckResult) and returned as an ocpp.ResultError; OnResultError reports one received. With a fixture " +
			"that has invalidAnswers for this end, cB-Sigma's schema checks are off (SkipValidation) so that it sends " +
			"them as they are: requests are then checked by the adapter (ocpp.ValidateRequest), and this end does not " +
			"answer an invalid CALLRESULT with a CALLRESULTERROR. The self-tests give that fixture to one end at a time.",
		"Duplicate identities: replace. cB-Sigma's csms.Server.ServeHTTP (csms/csms.go) registers a new connection " +
			"under its identity and closes the older one (\"replaced by a newer connection\", 1000); the older one's " +
			"end removes the registry entry only while it is still its own. call goes to the newest connection.",
		"Reconnect: client run --reconnect uses chargepoint.Client.Run (chargepoint/chargepoint.go), which re-dials " +
			"after a lost connection with its default chargepoint.Backoff: a wait of 1 s plus 0 to 1 s, doubled after " +
			"each failed dial, at most 5 times. Run does not report why a dial failed: a first connection not up " +
			"within --connect-timeout-ms is connection-failed without the cause. With --reconnect the adapter sets " +
			"chargepoint.Config.Ping to 10 s (cB-Sigma's default is none), so that a connection whose packets are " +
			"dropped is closed when a pong does not come.",
		"Large messages: cB-Sigma's ocpp.NewConn (rpc.go) sets coder/websocket's read limit to 1 MiB in both roles.",
	}
	return newObject().
		set("client", newObject().set("supported", true).set("sends", stationSends).set("handles", stationHandles).
			set("reconnect", true)).
		set("server", newObject().set("supported", true).set("sends", csmsSends).set("handles", csmsHandles).
			set("duplicateIdentity", "replace")).
		set("features", newObject().
			set("securityProfiles", []int{0, 1, 2, 3}).
			set("compression", false).
			set("send", version == "2.1").
			set("callResultError", version == "2.1").
			set("fixtureCallErrors", true).
			set("messageIds", true)).
		set("notes", notes)
}

// declaredSends is what the self-tests exercise in one version: every action
// of the version in the direction the specification gives it that cB-Sigma
// knows (ocpp.Known), the SEND actions of OCPP 2.1 included, less notSent.
func declaredSends(version string) (station, csms []string) {
	vi := versions[version]
	list := func(actions map[string]bool) []string {
		out := []string{}
		for a := range actions {
			if knows(version, a) && !notSent[version][a] {
				out = append(out, a)
			}
		}
		sort.Strings(out)
		return out
	}
	return list(vi.fromStation), list(vi.fromCSMS)
}

// notSent: actions of a version that cB-Sigma has but that the self-tests do
// not send, with the reason (README.md). None yet.
var notSent = map[string]map[string]bool{}
