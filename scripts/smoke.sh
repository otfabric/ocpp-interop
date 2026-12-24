#!/usr/bin/env bash
# Container-contract smoke test for one adapter image.
#
# Usage: smoke.sh <adapter>          e.g. smoke.sh mobilityhouse
#
# Checks the parts of docs/CONTAINER_CONTRACT.md that do not need a second
# adapter: the command surface, usage errors and exit codes, capabilities, the
# baked fixtures, fixture validation, readiness, the event stream, the control
# socket, timeouts and a clean stop on SIGTERM. The checks that run a server
# or a station, and the fixture checks, run for every OCPP version the image
# declares, and so do the transport checks: security profiles 2 and 3 (TLS,
# with CAs and certificates generated for the run) and compression. Where a check needs a peer, the image talks to itself;
# scripts/interop.sh pairs different adapters.
#
# An adapter without a server role (everest: libocpp is a station only) runs
# the station checks against the server of SMOKE_PEER, and an adapter without
# a client role (citrineos: a CSMS only) runs the server checks with the
# client of SMOKE_PEER.
#
# Environment: REGISTRY, VERSION (image tag, default dev), VERBOSE=1,
#              ADAPTER_IMAGE_<adapter>: an image outside the release set,
#              REPORT_DIR (keeps the capability document when set),
#              SMOKE_PEER (default mobilityhouse, which serves every version).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${SCRIPT_DIR}/lib.sh"

ADAPTER="${1:?usage: smoke.sh <adapter>}"
IMAGE="$(image_of "${ADAPTER}")"
PEER="${SMOKE_PEER:-mobilityhouse}"
FIXTURE="${ROOT}/fixtures/v16/baseline/fixture.json"
STATION=$(jq -r '.stations[0].id' "${FIXTURE}")
# Set per version by use_version, as in scripts/interop.sh.
V="1.6" VDIR="v16"
use_version() {
    V="$1"
    VDIR=$(jq -rn --arg v "$1" '{"1.6": "v16", "2.0.1": "v201", "2.1": "v21"}[$v]')
    FIXTURE="${ROOT}/fixtures/${VDIR}/baseline/fixture.json"
    STATION=$(jq -r '.stations[0].id' "${FIXTURE}")
}
require_tools
WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"; cleanup' EXIT
network_up
log "${IMAGE}"

expect_exit() {  # expect_exit <code> <label> <docker run args...>
    local want="$1" label="$2"; shift 2
    docker run --rm --network "${NETWORK}" --label "ocpp-interop.run=${RUN_ID}" "$@" >/dev/null 2>&1
    local got=$?
    if [[ "${got}" == "${want}" ]]; then ok "${label}: exit ${got}"; else fail "${label}: exit ${got}, want ${want}"; fi
}

# ---- capabilities ----
caps=$(docker run --rm "${IMAGE}" print-capabilities 2>/dev/null)
if [[ -n "${REPORT_DIR:-}" ]]; then
    mkdir -p "${REPORT_DIR}"
    printf '%s\n' "${caps}" > "${REPORT_DIR}/capabilities-${ADAPTER}.json"
fi
if jq -e --arg a "${ADAPTER}" '
        .schemaVersion == "1.0" and .adapter == $a and (.adapterVersion | type == "string")
        and (.contractVersion | test("^[0-9]+\\.[0-9]+$"))
        and (.upstream.revision | test("^[0-9a-f]{40}$")) and (.upstream.version | type == "string")
        and (.upstream.independentEngine | type == "boolean")
        and (.versions | length) > 0
        and ([.versions[] | (.client.supported | type == "boolean") and (.server.supported | type == "boolean")
              and ([.features | .securityProfiles, .compression, .send, .callResultError] | all(. != null))] | all)' \
        <<<"${caps}" >/dev/null 2>&1
then ok "print-capabilities"; else fail "print-capabilities is not a valid capability document: ${caps}"; fi
if [[ $(wc -l <<<"${caps}") -eq 1 ]]; then ok "print-capabilities is one line"; else fail "print-capabilities printed more than one line"; fi
# For the version that use_version set:
has_feature() { jq -e --arg v "${V}" --arg f "$1" '.versions[$v].features[$f] == true' <<<"${caps}" >/dev/null 2>&1; }
has_role() { jq -e --arg v "${V}" --arg r "$1" '.versions[$v][$r].supported == true' <<<"${caps}" >/dev/null 2>&1; }
has_profile() { jq -e --arg v "${V}" --argjson p "$1" '.versions[$v].features.securityProfiles | index($p) != null' <<<"${caps}" >/dev/null 2>&1; }
# has_client_profile <n>: the client role takes part in security profile n
# (contract 0.7: client.securityProfiles, else features.securityProfiles).
has_client_profile() {
    jq -e --arg v "$2" --argjson p "$1" '.versions[$v] | (.client.securityProfiles // .features.securityProfiles) | index($p) != null' \
        <<<"${caps}" >/dev/null 2>&1
}
# set_base_profile <version>: a client without profile 0 is tested with HTTP
# Basic authentication, profile 1, at both ends (BASE_PROFILE, scripts/lib.sh).
set_base_profile() {
    BASE_PROFILE=0
    if jq -e --arg v "$1" '.versions[$v].client.supported == true' <<<"${caps}" >/dev/null 2>&1 && ! has_client_profile 0 "$1"; then
        BASE_PROFILE=1
        log "OCPP $1: the client has no security profile 0; servers and stations without a profile of their own use profile 1"
    fi
}
DECLARED=$(jq -r '.versions | keys[]' <<<"${caps}" 2>/dev/null | tr '\n' ' ')
log "declared OCPP versions: ${DECLARED}"

# ---- the baked fixtures are the repository's ----
for v in 1.6 2.0.1 2.1; do
    dir=$(jq -rn --arg v "${v}" '{"1.6": "v16", "2.0.1": "v201", "2.1": "v21"}[$v]')
    if diff -q <(docker run --rm "${IMAGE}" print-fixture --version "${v}" baseline 2>/dev/null) "${ROOT}/fixtures/${dir}/baseline/fixture.json" >/dev/null
    then ok "print-fixture --version ${v} baseline"; else fail "print-fixture --version ${v} baseline differs from fixtures/${dir}/baseline/fixture.json"; fi
done
if diff -q <(docker run --rm "${IMAGE}" print-fixture --version 1.6 2>/dev/null) "${FIXTURE}" >/dev/null
then ok "print-fixture defaults to baseline"; else fail "print-fixture without a name is not the baseline fixture"; fi
expect_exit 1 "print-fixture of an unknown name" "${IMAGE}" print-fixture --version 1.6 no-such-fixture
expect_exit 2 "print-fixture without --version" "${IMAGE}" print-fixture baseline
expect_exit 0 "version" "${IMAGE}" version
if [[ $(docker run --rm "${IMAGE}" version 2>/dev/null | wc -l) -eq 1 ]]; then ok "version is one line"; else fail "version is not one line"; fi

# ---- usage errors and unsupported requests never touch the network ----
expect_exit 2 "no command" "${IMAGE}" ""
expect_exit 2 "unknown command" "${IMAGE}" frobnicate
expect_exit 2 "server without --version" "${IMAGE}" server
expect_exit 2 "server with an unknown flag" "${IMAGE}" server --version 1.6 --frobnicate 1
expect_exit 2 "server with --version twice" "${IMAGE}" server --version 1.6 --version 1.6
expect_exit 2 "server with an unknown version" "${IMAGE}" server --version 9.9
expect_exit 2 "server with a port that is not a number" "${IMAGE}" server --version 1.6 --port nine
expect_exit 2 "server with security profile 4" "${IMAGE}" server --version 1.6 --security-profile 4
expect_exit 2 "client without --url" "${IMAGE}" client Heartbeat --version 1.6
expect_exit 2 "client without --version" "${IMAGE}" client Heartbeat --url ws://nowhere:9000/ocpp
expect_exit 2 "client with a URL that is not ws://" "${IMAGE}" client Heartbeat --version 1.6 --url http://nowhere/ocpp
expect_exit 2 "client with a payload that is not JSON" "${IMAGE}" client Heartbeat --version 1.6 --url ws://nowhere:9000/ocpp --payload '{nope'
expect_exit 2 "client with a payload that is not an object" "${IMAGE}" client Heartbeat --version 1.6 --url ws://nowhere:9000/ocpp --payload '[1]'
expect_exit 2 "client with an action that is not an action name" "${IMAGE}" client heartbeat --version 1.6 --url ws://nowhere:9000/ocpp
expect_exit 2 "client run with --payload" "${IMAGE}" client run --version 1.6 --url ws://nowhere:9000/ocpp --payload '{}'
expect_exit 2 "call without an action" "${IMAGE}" call --payload '{}'
if jq -e '.versions["1.6"].server.supported == true' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--tls-dir with security profile 0" "${IMAGE}" server --version 1.6 --tls-dir /tmp
    expect_exit 2 "server with security profile 2 without --tls-dir" "${IMAGE}" server --version 1.6 --security-profile 2
    expect_exit 2 "server with a --tls-dir without the keys" "${IMAGE}" server --version 1.6 --security-profile 2 --tls-dir /no/such/dir
    expect_exit 2 "server with --compression (a client flag)" "${IMAGE}" server --version 1.6 --compression
fi
if jq -e '.versions["1.6"].client.supported == true' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "client with wss:// and security profile 0" "${IMAGE}" client Heartbeat --version 1.6 --url wss://nowhere:9000/ocpp
    expect_exit 2 "client with ws:// and security profile 3" "${IMAGE}" client Heartbeat --version 1.6 --url ws://nowhere:9000/ocpp --security-profile 3 --tls-dir /tmp
    expect_exit 2 "client with --compression twice" "${IMAGE}" client Heartbeat --version 1.6 --url ws://nowhere:9000/ocpp --compression --compression
    expect_exit 2 "client with a value after --compression" "${IMAGE}" client Heartbeat --version 1.6 --url ws://nowhere:9000/ocpp --compression yes
fi
for v in 1.6 2.0.1 2.1; do
    jq -e --arg v "${v}" '.versions[$v].server.supported == true' <<<"${caps}" >/dev/null 2>&1 \
        || expect_exit 5 "server --version ${v} (not declared)" "${IMAGE}" server --version "${v}"
    jq -e --arg v "${v}" '.versions[$v].client.supported == true' <<<"${caps}" >/dev/null 2>&1 \
        || expect_exit 5 "client run --version ${v} (not declared)" "${IMAGE}" client run --version "${v}" --url ws://nowhere:9000/ocpp
done
for p in 2 3; do
    has_profile "${p}" && continue
    expect_exit 5 "server with security profile ${p} (not declared)" "${IMAGE}" server --version 1.6 --security-profile "${p}" --tls-dir /tmp
done
if jq -e '.versions["1.6"].client.supported == true' <<<"${caps}" >/dev/null 2>&1 && ! has_client_profile 0 1.6; then
    expect_exit 5 "client with security profile 0 (not declared for the client)" "${IMAGE}" client Heartbeat --version 1.6 \
        --url ws://nowhere:9000/ocpp --security-profile 0
fi
set_base_profile 1.6
doc=$(run_client "${ADAPTER}" FrobnicateThing --version 1.6 --url ws://nowhere:9000/ocpp); code=$?
if [[ "${code}" == 5 ]] && jq -e '.ok == false and .error.code == "unsupported" and .operation == "FrobnicateThing"' <<<"${doc}" >/dev/null 2>&1
then ok "client with an action the upstream does not have: exit 5 and a result document"; else fail "unknown action: exit ${code}, ${doc}"; fi
expect_exit 3 "call without a running server or client run" "${IMAGE}" call Heartbeat
# local-controller (contract 0.8), for an adapter that declares one.
has_lc() { jq -e --arg v "$1" '.versions[$v].localController.supported == true' <<<"${caps}" >/dev/null 2>&1; }
if jq -e '[.versions[] | .localController.supported == true] | any' <<<"${caps}" >/dev/null 2>&1; then
    lcv=$(jq -r '[.versions | to_entries[] | select(.value.localController.supported == true) | .key][0]' <<<"${caps}")
    expect_exit 2 "local-controller without --upstream" "${IMAGE}" local-controller --version "${lcv}"
    expect_exit 2 "local-controller without --version" "${IMAGE}" local-controller --upstream ws://nowhere:9000/ocpp
    expect_exit 2 "local-controller with an upstream that is not ws://" "${IMAGE}" local-controller --version "${lcv}" --upstream http://nowhere/ocpp
    expect_exit 2 "local-controller with a wss:// upstream and security profile 0" "${IMAGE}" local-controller --version "${lcv}" --upstream wss://nowhere:9000/ocpp
    expect_exit 2 "local-controller with an unknown flag" "${IMAGE}" local-controller --version "${lcv}" --upstream ws://nowhere:9000/ocpp --frobnicate 1
    for v in 1.6 2.0.1 2.1; do
        has_lc "${v}" || expect_exit 5 "local-controller --version ${v} (not declared)" "${IMAGE}" local-controller --version "${v}" \
            --upstream ws://nowhere:9000/ocpp
    done
fi

# A Reset the fixture's station answers: Soft in 1.6, Immediate in 2.0.1.
reset_payload() { if [[ "${V}" == 1.6 ]]; then echo '{"type":"Soft"}'; else echo '{"type":"Immediate"}'; fi; }

# served: ready within the wait timeout, or the exit code it stopped with
served() {  # served <container>
    local i
    for i in $(seq 1 150); do
        grep -q '"event":"ready"' < <(events "$1") && { echo ready; return; }
        [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == "true" ]] || break
        sleep 0.2
    done
    echo "exit $(docker inspect -f '{{.State.ExitCode}}' "$1" 2>/dev/null)"
}
# version_checks: everything that depends on the OCPP version, for the
# version use_version set.
version_checks() {
    # ---- fixtures: an invalid one stops the process before it listens (exit 4) ----
    # Each invalid fixture sits at <dir>/${VDIR}/baseline/fixture.json, so that it
    # breaks exactly one rule and not also "name is the directory name".
    bad="${WORK}/fixtures"
    for case in good json name role token version derived callerror badcode untyped send; do mkdir -p "${bad}/${case}/${VDIR}/baseline"; done
    mkdir -p "${bad}/name/${VDIR}/other"
    cp "${FIXTURE}" "${bad}/good/${VDIR}/baseline/fixture.json"
    echo '{ not json' > "${bad}/json/${VDIR}/baseline/fixture.json"
    cp "${FIXTURE}" "${bad}/name/${VDIR}/other/fixture.json"
    jq '.answers.csms.Reset = {"payload": {"status": "Accepted"}}' "${FIXTURE}" > "${bad}/role/${VDIR}/baseline/fixture.json"
    # One character more than the version allows: 20 (1.6), 36 (2.0.1), 255 (2.1).
    case "${V}" in
        1.6) long="0123456789ABCDEF01234" other="2.0.1" ;;
        2.0.1) long="0123456789ABCDEF0123456789ABCDEF01234" other="1.6" ;;
        *) long=$(printf 'A%.0s' $(seq 1 256)) other="2.0.1" ;;
    esac
    jq --arg t "${long}" '.idTokens[0].idToken = $t' "${FIXTURE}" > "${bad}/token/${VDIR}/baseline/fixture.json"
    jq --arg v "${other}" '.ocppVersion = $v' "${FIXTURE}" > "${bad}/version/${VDIR}/baseline/fixture.json"
    jq 'del(.idTokens[0].type)' "${FIXTURE}" > "${bad}/untyped/${VDIR}/baseline/fixture.json"
    jq '.answers.station.Reset = {"derived": "idTokens"}' "${FIXTURE}" > "${bad}/derived/${VDIR}/baseline/fixture.json"
    # A SEND is never answered (OCPP 2.1: NotifyPeriodicEventStream).
    jq '.answers.csms.NotifyPeriodicEventStream = {"payload": {}}' "${FIXTURE}" > "${bad}/send/${VDIR}/baseline/fixture.json"
    jq '.answers.csms.Heartbeat = {"callError": {"code": "GenericError", "description": "fixture says no"}}' "${FIXTURE}" \
        > "${bad}/callerror/${VDIR}/baseline/fixture.json"
    jq '.answers.csms.Heartbeat = {"callError": {"code": "NoSuchErrorCode", "description": "not an OCPP-J error code"}}' "${FIXTURE}" \
        > "${bad}/badcode/${VDIR}/baseline/fixture.json"
    chmod -R a+rX "${WORK}"
    mount=(-v "${bad}:/bad:ro")
    # The fixture is checked before any network access: by the server, or by
    # client run in an adapter without one.
    if has_role server; then role="server" endpoint=(server --version "${V}")
    else role="client run" endpoint=(client run --version "${V}" --url "ws://nowhere-${RUN_ID}:9000/ocpp"); fi
    expect_exit 4 "${role} with a fixture that is not JSON" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/json/${VDIR}/baseline/fixture.json
    expect_exit 4 "${role} with a fixture whose name is not its directory" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/name/${VDIR}/other/fixture.json
    expect_exit 4 "${role} with a CSMS answer to an action the CSMS does not receive" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/role/${VDIR}/baseline/fixture.json
    expect_exit 4 "${role} with an id token longer than $((${#long} - 1)) characters" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/token/${VDIR}/baseline/fixture.json
    [[ "${V}" != 1.6 ]] && expect_exit 4 "${role} with an id token without a type" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/untyped/${VDIR}/baseline/fixture.json
    expect_exit 4 "${role} with a fixture of another OCPP version" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/version/${VDIR}/baseline/fixture.json
    expect_exit 4 "${role} with a derived answer that does not fit the action" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/derived/${VDIR}/baseline/fixture.json
    [[ "${V}" == 2.1 ]] && expect_exit 4 "${role} with an answer to a SEND" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/send/${VDIR}/baseline/fixture.json
    expect_exit 5 "${role} with a callError answer that is not an OCPP-J error code" "${mount[@]}" "${IMAGE}" "${endpoint[@]}" --fixture /bad/badcode/${VDIR}/baseline/fixture.json
    expect_exit 4 "${role} with a missing fixture" "${IMAGE}" "${endpoint[@]}" --fixture /no/such/fixture.json
    if has_role client; then
        expect_exit 4 "client with a missing fixture" "${IMAGE}" client Heartbeat --version "${V}" --url ws://nowhere:9000/ocpp --fixture /no/such/fixture.json
    else
        # The role is checked before the fixture (exit 5 before exit 4).
        expect_exit 5 "client of an adapter without a client role, with a missing fixture" "${IMAGE}" client Heartbeat --version "${V}" --url ws://nowhere:9000/ocpp --fixture /no/such/fixture.json
    fi

    if ! has_role server; then
        # client run needs a server to become ready.
        start "peer-${RUN_ID}" "${PEER}" -- server --version "${V}"
        wait_ready "peer-${RUN_ID}" || fail "${PEER} server did not become ready"
        endpoint=(client run --version "${V}" --url "ws://peer-${RUN_ID}:9000/ocpp")
    fi
    start "ctl-${RUN_ID}" "${ADAPTER}" "${mount[@]}" -- "${endpoint[@]}" --fixture /bad/good/${VDIR}/baseline/fixture.json
    got=$(served "ctl-${RUN_ID}"); stop_container "ctl-${RUN_ID}"
    if [[ "${got}" == ready ]]; then ok "${role} with a mounted valid fixture: ready"; else fail "${role} with a mounted valid fixture: ${got}"; fi
    start "cerr-${RUN_ID}" "${ADAPTER}" "${mount[@]}" -- "${endpoint[@]}" --fixture /bad/callerror/${VDIR}/baseline/fixture.json
    got=$(served "cerr-${RUN_ID}"); stop_container "cerr-${RUN_ID}"
    # Invalid answers (OCPP 2.1 CALLRESULTERROR): served only with callResultError.
    local inv=""
    if [[ "${V}" == 2.1 ]]; then
        start "inv-${RUN_ID}" "${ADAPTER}" -- "${endpoint[@]}" --fixture "/fixtures/${VDIR}/callresulterror/fixture.json"
        inv=$(served "inv-${RUN_ID}"); stop_container "inv-${RUN_ID}"
    fi
    stop_container "peer-${RUN_ID}"
    if [[ "${V}" == 2.1 ]]; then
        local want_inv="exit 5"
        has_feature callResultError && want_inv=ready
        if [[ "${inv}" == "${want_inv}" ]]; then ok "${role} with invalidAnswers (callresulterror fixture): ${want_inv}"
        else fail "${role} with invalidAnswers (callresulterror fixture): ${inv}, want ${want_inv}"; fi
    fi
    if has_feature fixtureCallErrors; then
        if [[ "${got}" == ready ]]; then ok "${role} with a callError answer: ready (fixtureCallErrors)"; else fail "${role} with a callError answer: ${got}"; fi
    else
        if [[ "${got}" == "exit 5" ]]; then ok "${role} with a callError answer: exit 5 (no fixtureCallErrors)"; else fail "${role} with a callError answer: ${got}, want exit 5"; fi
    fi

    # ---- SEND (OCPP 2.1): without the send feature it is never sent as a CALL ----
    if [[ "${V}" == 2.1 ]] && ! has_feature send && has_role client; then
        doc=$(run_client "${ADAPTER}" NotifyPeriodicEventStream --version "${V}" --url ws://nowhere:9000/ocpp \
            --payload "$(jq -c '.samples.notifyPeriodicEventStream.payload' "${FIXTURE}")"); code=$?
        if [[ "${code}" == 5 ]] && jq -e '.ok == false and .error.code == "unsupported"' <<<"${doc}" >/dev/null 2>&1
        then ok "a SEND action without the send feature: unsupported, exit 5"; else fail "SEND action without the send feature: exit ${code}, ${doc}"; fi
    fi

    # ---- SEND and CALLRESULTERROR (OCPP 2.1), between the adapter's own ends ----
    rpc21_checks

    # ---- a connection that cannot be made ----
    if has_role client; then
        doc=$(run_client "${ADAPTER}" Heartbeat --version "${V}" --url "ws://no-such-host-${RUN_ID}:9000/ocpp" --connect-timeout-ms 1500); code=$?
        if [[ "${code}" == 3 ]] && jq -e '.ok == false and .error.code == "connect-failed" and .response == null and .callError == null' <<<"${doc}" >/dev/null 2>&1
        then ok "connect failure: exit 3 and a result document"; else fail "connect failure: exit ${code}, ${doc}"; fi
    fi

    if ! has_role server; then
        has_role client && station_checks
        return 0
    fi

    # ---- server: readiness, events, identity, clean stop ----
    srv="srv-${RUN_ID}"
    start "${srv}" "${ADAPTER}" -- server --version "${V}"
    if wait_ready "${srv}"; then ok "server becomes ready"; else fail "server did not become ready"; return 0; fi
    first=$(events "${srv}" | sed -n 1p)
    if jq -e --arg a "${ADAPTER}" --arg v "${V}" '.event == "ready" and .adapter == $a and .version == $v and .port == 9000 and .fixture == "baseline" and (.time | type == "string")' <<<"${first}" >/dev/null 2>&1
    then ok "ready event"; else fail "first stdout line is not the ready event: ${first}"; fi
    health=$(docker inspect --format '{{if .State.Health}}yes{{else}}no{{end}}' "${srv}")
    if [[ "${health}" == yes ]]; then ok "image has a health check"; else fail "image has no health check"; fi
    user=$(docker exec "${srv}" id -u 2>/dev/null)
    if [[ "${user}" == 10001 ]]; then ok "runs as uid 10001"; else fail "runs as uid ${user}, want 10001"; fi
    if docker exec "${srv}" sh -c 'test -s /licenses/ocpp-interop/LICENSE && test -s /licenses/THIRD_PARTY_NOTICES.md' 2>/dev/null
    then ok "/licenses has this repository's licence and the notices"; else fail "/licenses is incomplete"; fi
    labels=$(docker image inspect --format '{{json .Config.Labels}}' "${IMAGE}")
    if jq -e '.["org.opencontainers.image.source"] and .["org.opencontainers.image.licenses"] and .["org.opencontainers.image.title"]' <<<"${labels}" >/dev/null 2>&1
    then ok "OCI labels"; else fail "OCI labels missing: ${labels}"; fi

    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" 2>/dev/null); code=$?
    if [[ "${code}" == 1 ]] && jq -e '.ok == false and .error.code == "not-connected"' <<<"${doc}" >/dev/null 2>&1
    then ok "call to a station that is not connected: not-connected, exit 1"; else fail "call to a station that is not connected: exit ${code}, ${doc}"; fi

    # The station: the image itself, or the client of ${PEER} for an adapter
    # without a client role.
    local client="${ADAPTER}"
    has_role client || client="${PEER}"
    {
        doc=$(run_client "${client}" Heartbeat --version "${V}" --url "ws://${srv}:9000/ocpp"); code=$?
        if [[ "${code}" == 0 ]] && jq -e --arg a "${client}" --arg v "${V}" "${JQ_LIB}"'
                .schemaVersion == "1.0" and .adapter == $a and .version == $v and .operation == "Heartbeat"
                and .ok == true and .error == null and .callError == null and .request == {}
                and (.response.currentTime | isdate) and (.elapsedMs | type == "number")' <<<"${doc}" >/dev/null 2>&1
        then ok "client result document, \${now} is a date-time"; else fail "Heartbeat: exit ${code}, ${doc}"; fi
        if [[ $(wc -l <<<"${doc}") -eq 1 ]]; then ok "client result is one line"; else fail "client printed more than one line on stdout"; fi
        if has_feature messageIds; then
            id=$(jq -r '.messageId // empty' <<<"${doc}")
            if [[ -n "${id}" ]] && wait_event "${srv}" '.event == "call-received" and .messageId == $id' --arg id "${id}" >/dev/null
            then ok "messageIds: the result's messageId is the one the server received"; else fail "messageIds: ${doc}"; fi
        elif jq -e 'has("messageId")' <<<"${doc}" >/dev/null 2>&1; then
            fail "messageIds is not declared, but the result has a messageId"
        else
            ok "no messageId, as declared"
        fi
        for want in \
            '.event == "connection-opened" and .station == $s' \
            '.event == "call-received" and .station == $s and .action == "Heartbeat" and .payload == {}' \
            '.event == "call-answered" and .station == $s and .action == "Heartbeat" and (.payload.currentTime | type == "string")' \
            '.event == "connection-closed" and .station == $s'
        do
            if wait_event "${srv}" "${want}" --arg s "${STATION}" >/dev/null; then ok "server event: ${want}"; else fail "no server event with ${want}"; fi
        done
        doc=$(run_client "${client}" Heartbeat --version "${V}" --url "ws://${srv}:9000/ocpp" --station NOT-IN-THE-FIXTURE); code=$?
        if [[ "${code}" == 3 ]] && jq -e '.error.code == "connect-failed"' <<<"${doc}" >/dev/null 2>&1
        then ok "unknown station identity: connect-failed, exit 3"; else fail "unknown station identity: exit ${code}, ${doc}"; fi
        if wait_event "${srv}" '.event == "connection-rejected" and .station == "NOT-IN-THE-FIXTURE" and .reason == "unknown-station"' >/dev/null
        then ok "server event: connection-rejected unknown-station"; else fail "no connection-rejected event for an unknown station"; fi
    }
    if grep -q . < <(events "${srv}" | grep -v '^{'); then fail "server stdout has lines that are not JSON"; else ok "server stdout is JSON Lines only"; fi

    # A second server in the same container: the port is taken.
    docker exec "${srv}" ocpp-interop server --version "${V}" --ready-file /tmp/second --control-socket /tmp/second.sock >/dev/null 2>&1
    code=$?
    if [[ "${code}" != 0 ]]; then ok "second server on a busy port fails (exit ${code})"; else fail "second server on a busy port exited 0"; fi

    docker stop -t 15 "${srv}" >/dev/null
    code=$(docker inspect --format '{{.State.ExitCode}}' "${srv}")
    exited "${srv}"
    last=$(events "${srv}" | tail -1)
    if [[ "${code}" == 0 ]]; then ok "SIGTERM: exit 0"; else fail "SIGTERM: exit ${code}"; fi
    if jq -e '.event == "stopped"' <<<"${last}" >/dev/null 2>&1; then ok "stopped event"; else fail "last stdout line is not the stopped event: ${last}"; fi
    stop_container "${srv}"

    if has_role client; then client_run_checks "${ADAPTER}"; else server_call_checks; fi
}

# rpc21_checks: an adapter with both roles that declares send or
# callResultError in OCPP 2.1, against itself (docs/CONTAINER_CONTRACT.md,
# OCPP 2.1: SEND and CALLRESULTERROR). The callresulterror fixture goes to one
# end at a time: first the CSMS answers Heartbeat with a payload that breaks
# the schema, then the station answers GetTransactionStatus with one.
rpc21_checks() {
    [[ "${V}" == 2.1 ]] && has_role server && has_role client || return 0
    has_feature send || has_feature callResultError || return 0
    local srv="rpc-${RUN_ID}" sta="rpcsta-${RUN_ID}" fx="/fixtures/${VDIR}/callresulterror/fixture.json" doc code payload
    start "${srv}" "${ADAPTER}" -- server --version "${V}" --fixture "${fx}"
    wait_ready "${srv}" || { fail "rpc: the server did not become ready"; stop_container "${srv}"; return 0; }
    start "${sta}" "${ADAPTER}" -- client run --version "${V}" --url "ws://${srv}:9000/ocpp"
    wait_ready "${sta}" || { fail "rpc: client run did not connect"; stop_container "${sta}"; stop_container "${srv}"; return 0; }
    if has_feature send; then
        payload=$(jq -c '.samples.notifyPeriodicEventStream.payload' "${FIXTURE}")
        doc=$(docker exec "${sta}" ocpp-interop call NotifyPeriodicEventStream --payload "${payload}" 2>/dev/null); code=$?
        if [[ "${code}" == 0 ]] && jq -e '.ok == true and .response == null and .callError == null and .error == null' <<<"${doc}" >/dev/null 2>&1
        then ok "send: a SEND from client run, ok with no response"; else fail "send: exit ${code}, ${doc}"; fi
        if wait_event "${srv}" "${JQ_LIB}"'.event == "send-received" and .station == $s and .action == "NotifyPeriodicEventStream" and within($p; .payload)' \
            --arg s "${STATION}" --argjson p "${payload}" >/dev/null
        then ok "send: the server reports send-received"; else fail "send: no send-received event"; fi
        if wait_event "${sta}" '.event == "send-sent" and .action == "NotifyPeriodicEventStream"' >/dev/null
        then ok "send: client run reports send-sent"; else fail "send: no send-sent event"; fi
        sleep 1
        if events "${srv}" | jq -e 'select(.event == "call-answered" and .action == "NotifyPeriodicEventStream")' >/dev/null 2>&1 \
            || events "${sta}" | jq -e 'select(.event == "call-result" and .action == "NotifyPeriodicEventStream")' >/dev/null 2>&1
        then fail "send: the SEND was answered"; else ok "send: the SEND is not answered"; fi
    fi
    if has_feature callResultError; then
        doc=$(docker exec "${sta}" ocpp-interop call Heartbeat 2>/dev/null); code=$?
        if [[ "${code}" == 1 ]] && jq -e '.ok == false and .error.code == "invalid-response" and (.callResultError.code | type == "string")' <<<"${doc}" >/dev/null 2>&1
        then ok "callResultError: client run answers an invalid Heartbeat result with a CALLRESULTERROR"; else fail "callResultError (station): exit ${code}, ${doc}"; fi
        if wait_event "${srv}" '.event == "call-result-error" and .station == $s and (.error.code | type == "string") and (.action == null or .action == "Heartbeat")' --arg s "${STATION}" >/dev/null
        then ok "callResultError: the server reports call-result-error"; else fail "callResultError: no call-result-error event at the server"; fi
    fi
    stop_container "${sta}"; stop_container "${srv}"
    has_feature callResultError || return 0
    start "${srv}" "${ADAPTER}" -- server --version "${V}"
    wait_ready "${srv}" || { fail "rpc: the server did not become ready"; stop_container "${srv}"; return 0; }
    start "${sta}" "${ADAPTER}" -- client run --version "${V}" --url "ws://${srv}:9000/ocpp" --fixture "${fx}"
    wait_ready "${sta}" || { fail "rpc: client run did not connect"; stop_container "${sta}"; stop_container "${srv}"; return 0; }
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" GetTransactionStatus --payload '{}' 2>/dev/null); code=$?
    if [[ "${code}" == 1 ]] && jq -e '.ok == false and .error.code == "invalid-response" and (.callResultError.code | type == "string")' <<<"${doc}" >/dev/null 2>&1
    then ok "callResultError: the server answers an invalid GetTransactionStatus result with a CALLRESULTERROR"; else fail "callResultError (CSMS): exit ${code}, ${doc}"; fi
    if wait_event "${sta}" '.event == "call-result-error" and (.error.code | type == "string") and (.action == null or .action == "GetTransactionStatus")' >/dev/null
    then ok "callResultError: client run reports call-result-error"; else fail "callResultError: no call-result-error event at client run"; fi
    stop_container "${sta}"; stop_container "${srv}"
}

# server_call_checks: the CALLs of the server of an adapter without a client
# role, to a client run of ${PEER}.
server_call_checks() {
    start "${srv}" "${ADAPTER}" -- server --version "${V}"
    wait_ready "${srv}" || { fail "server did not become ready"; return 0; }
    sta="sta-${RUN_ID}"
    start "${sta}" "${PEER}" -- client run --version "${V}" --url "ws://${srv}:9000/ocpp"
    if wait_ready "${sta}"; then ok "${PEER} client run connects"; else fail "${PEER} client run did not connect"; fi
    doc=$(docker exec "${sta}" ocpp-interop call BootNotification --payload "$(jq -c '.samples.boot.payload' "${FIXTURE}")" 2>/dev/null); code=$?
    if [[ "${code}" == 0 ]] && jq -e '.ok and .response.status == "Accepted" and .response.interval == 300' <<<"${doc}" >/dev/null 2>&1
    then ok "BootNotification from ${PEER}: the fixture's status and interval"; else fail "BootNotification from ${PEER}: exit ${code}, ${doc}"; fi
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" 2>/dev/null); code=$?
    if [[ "${code}" == 0 ]] && jq -e "${JQ_LIB}"'.ok and within({"status":"Accepted"}; .response)' <<<"${doc}" >/dev/null 2>&1
    then ok "call from the server to the connected station"; else fail "call from the server: exit ${code}, ${doc}"; fi
    if has_feature messageIds; then
        id=$(jq -r '.messageId // empty' <<<"${doc}")
        if [[ -n "${id}" ]] && wait_event "${srv}" '.event == "call-sent" and .messageId == $id and .action == "Reset"' --arg id "${id}" >/dev/null
        then ok "messageIds: the result's messageId is the one of the call-sent event"; else fail "messageIds: ${doc}"; fi
    fi
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload '{"type":"Sideways"}' 2>/dev/null); code=$?
    if [[ "${code}" == 1 ]] && jq -e '.ok == false and .error.code == "invalid-request"' <<<"${doc}" >/dev/null 2>&1
    then ok "a request the upstream refuses: invalid-request, exit 1"; else fail "invalid request: exit ${code}, ${doc}"; fi
    docker pause "${sta}" >/dev/null
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" --timeout-ms 1000 2>/dev/null); code=$?
    docker unpause "${sta}" >/dev/null
    if [[ "${code}" == 1 ]] && jq -e '.ok == false and .error.code == "timeout"' <<<"${doc}" >/dev/null 2>&1
    then ok "silent station: timeout, exit 1"; else fail "silent station: exit ${code}, ${doc}"; fi
    docker stop -t 15 "${sta}" >/dev/null
    if wait_event "${srv}" '.event == "connection-closed" and .station == $s' --arg s "${STATION}" >/dev/null
    then ok "server sees the station close"; else fail "no connection-closed event when the station closes"; fi
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" 2>/dev/null); code=$?
    if [[ "${code}" == 1 ]] && jq -e '.error.code == "not-connected"' <<<"${doc}" >/dev/null 2>&1
    then ok "call after the station closed: not-connected"; else fail "call after the station closed: exit ${code}, ${doc}"; fi
    stop_container "${sta}"; stop_container "${srv}"
}

# station_checks: the station checks of an adapter without a server, against
# the server of ${PEER}; the checks of the image itself run on its client run.
station_checks() {
    srv="srv-${RUN_ID}"
    start "${srv}" "${PEER}" -- server --version "${V}"
    wait_ready "${srv}" || { fail "${PEER} server did not become ready"; return 0; }
    doc=$(run_client "${ADAPTER}" Heartbeat --version "${V}" --url "ws://${srv}:9000/ocpp"); code=$?
    if [[ "${code}" == 0 ]] && jq -e --arg a "${ADAPTER}" --arg v "${V}" "${JQ_LIB}"'
            .schemaVersion == "1.0" and .adapter == $a and .version == $v and .operation == "Heartbeat"
            and .ok == true and .error == null and .callError == null and .request == {}
            and (.response.currentTime | isdate) and (.elapsedMs | type == "number")' <<<"${doc}" >/dev/null 2>&1
    then ok "client result document, \${now} is a date-time"; else fail "Heartbeat: exit ${code}, ${doc}"; fi
    if [[ $(wc -l <<<"${doc}") -eq 1 ]]; then ok "client result is one line"; else fail "client printed more than one line on stdout"; fi
    if has_feature messageIds; then
        id=$(jq -r '.messageId // empty' <<<"${doc}")
        if [[ -n "${id}" ]] && wait_event "${srv}" '.event == "call-received" and .messageId == $id' --arg id "${id}" >/dev/null
        then ok "messageIds: the result's messageId is the one the server received"; else fail "messageIds: ${doc}"; fi
    elif jq -e 'has("messageId")' <<<"${doc}" >/dev/null 2>&1; then
        fail "messageIds is not declared, but the result has a messageId"
    else
        ok "no messageId, as declared"
    fi
    doc=$(run_client "${ADAPTER}" Heartbeat --version "${V}" --url "ws://${srv}:9000/ocpp" --station NOT-IN-THE-FIXTURE); code=$?
    if [[ "${code}" == 3 ]] && jq -e '.error.code == "connect-failed"' <<<"${doc}" >/dev/null 2>&1
    then ok "unknown station identity: connect-failed, exit 3"; else fail "unknown station identity: exit ${code}, ${doc}"; fi

    sta="sta-${RUN_ID}"
    start "${sta}" "${ADAPTER}" -- client run --version "${V}" --url "ws://${srv}:9000/ocpp"
    if wait_ready "${sta}"; then ok "client run becomes ready"; else fail "client run did not become ready"; fi
    health=$(docker inspect --format '{{if .State.Health}}yes{{else}}no{{end}}' "${sta}")
    if [[ "${health}" == yes ]]; then ok "image has a health check"; else fail "image has no health check"; fi
    user=$(docker exec "${sta}" id -u 2>/dev/null)
    if [[ "${user}" == 10001 ]]; then ok "runs as uid 10001"; else fail "runs as uid ${user}, want 10001"; fi
    if docker exec "${sta}" sh -c 'test -s /licenses/ocpp-interop/LICENSE && test -s /licenses/THIRD_PARTY_NOTICES.md' 2>/dev/null
    then ok "/licenses has this repository's licence and the notices"; else fail "/licenses is incomplete"; fi
    labels=$(docker image inspect --format '{{json .Config.Labels}}' "${IMAGE}")
    if jq -e '.["org.opencontainers.image.source"] and .["org.opencontainers.image.licenses"] and .["org.opencontainers.image.title"]' <<<"${labels}" >/dev/null 2>&1
    then ok "OCI labels"; else fail "OCI labels missing: ${labels}"; fi
    stop_container "${sta}"; stop_container "${srv}"
    client_run_checks "${PEER}"
}

# client_run_checks <server adapter>: client run of ${ADAPTER} against a
# server of <server adapter>.
client_run_checks() {
    local server_adapter="$1"
    # ---- client run: hold, control socket, lost connection, timeouts ----
    start "${srv}" "${server_adapter}" -- server --version "${V}"
    wait_ready "${srv}" || { fail "server did not become ready"; return 0; }
    sta="sta-${RUN_ID}"
    start "${sta}" "${ADAPTER}" -- client run --version "${V}" --url "ws://${srv}:9000/ocpp"
    if wait_ready "${sta}"; then ok "client run becomes ready"; else fail "client run did not become ready"; fi
    if wait_event "${sta}" '.event == "ready" and .station == $s and (.url | endswith("/ocpp/" + $s))' --arg s "${STATION}" >/dev/null
    then ok "client run: ready event"; else fail "client run: no ready event"; fi
    doc=$(docker exec "${sta}" ocpp-interop call BootNotification --payload "$(jq -c '.samples.boot.payload' "${FIXTURE}")" 2>/dev/null); code=$?
    if [[ "${code}" == 0 ]] && jq -e '.ok and .response.status == "Accepted" and .response.interval == 300' <<<"${doc}" >/dev/null 2>&1
    then ok "call from client run"; else fail "call from client run: exit ${code}, ${doc}"; fi
    doc=$(docker exec "${sta}" ocpp-interop call --station SOMEONE-ELSE Heartbeat 2>/dev/null); code=$?
    if [[ "${code}" == 1 ]] && jq -e '.error.code == "not-connected"' <<<"${doc}" >/dev/null 2>&1
    then ok "call from client run for another station: not-connected"; else fail "call for another station: exit ${code}, ${doc}"; fi
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" 2>/dev/null); code=$?
    # The fixture's answer, as scripts/interop.sh compares it (every field of
    # the answer, with an equal value).
    if [[ "${code}" == 0 ]] && jq -e "${JQ_LIB}"'.ok and within({"status":"Accepted"}; .response)' <<<"${doc}" >/dev/null 2>&1
    then ok "call from the server to the connected station"; else fail "call from the server: exit ${code}, ${doc}"; fi
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload '{"type":"Sideways"}' 2>/dev/null); code=$?
    if [[ "${code}" == 1 ]] && jq -e '.ok == false and .error.code == "invalid-request"' <<<"${doc}" >/dev/null 2>&1
    then ok "a request the upstream refuses: invalid-request, exit 1"; else fail "invalid request: exit ${code}, ${doc}"; fi

    # A station that does not answer: the CSMS's call times out.
    docker pause "${sta}" >/dev/null
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" --timeout-ms 1000 2>/dev/null); code=$?
    docker unpause "${sta}" >/dev/null
    if [[ "${code}" == 1 ]] && jq -e '.ok == false and .error.code == "timeout"' <<<"${doc}" >/dev/null 2>&1
    then ok "silent station: timeout, exit 1"; else fail "silent station: exit ${code}, ${doc}"; fi

    # A CSMS that does not answer: the station's call times out.
    docker pause "${srv}" >/dev/null
    doc=$(docker exec "${sta}" ocpp-interop call Heartbeat --timeout-ms 1000 2>/dev/null); code=$?
    docker unpause "${srv}" >/dev/null
    if [[ "${code}" == 1 ]] && jq -e '.ok == false and .error.code == "timeout"' <<<"${doc}" >/dev/null 2>&1
    then ok "silent CSMS: timeout, exit 1"; else fail "silent CSMS: exit ${code}, ${doc}"; fi

    # The CSMS goes away: client run reports it and exits 1.
    docker stop -t 15 "${srv}" >/dev/null
    for _ in $(seq 1 100); do [[ "$(docker inspect -f '{{.State.Running}}' "${sta}")" == "true" ]] || break; sleep 0.2; done
    code=$(docker inspect --format '{{.State.ExitCode}}' "${sta}")
    exited "${sta}"
    if [[ "${code}" == 1 ]]; then ok "client run: lost connection, exit 1"; else fail "client run after the server stopped: exit ${code} (running: $(docker inspect -f '{{.State.Running}}' "${sta}"))"; fi
    if events "${sta}" | tail -2 | jq -s -e '.[0].event == "connection-closed" and .[1].event == "stopped"' >/dev/null 2>&1
    then ok "client run: connection-closed and stopped events"; else fail "client run: last events are $(events "${sta}" | tail -2 | tr '\n' ' ')"; fi
    stop_container "${sta}"; stop_container "${srv}"

    # --hold-ms: disconnect and exit 0.
    start "${srv}" "${server_adapter}" -- server --version "${V}"
    wait_ready "${srv}" || { fail "server did not become ready"; return 0; }
    start "${sta}" "${ADAPTER}" -- client run --version "${V}" --url "ws://${srv}:9000/ocpp" --hold-ms 1500
    for _ in $(seq 1 100); do [[ "$(docker inspect -f '{{.State.Running}}' "${sta}")" == "true" ]] || break; sleep 0.2; done
    code=$(docker inspect --format '{{.State.ExitCode}}' "${sta}")
    exited "${sta}"
    if [[ "${code}" == 0 ]] && events "${sta}" | tail -1 | jq -e '.event == "stopped"' >/dev/null 2>&1
    then ok "client run --hold-ms: stopped, exit 0"; else fail "client run --hold-ms: exit ${code}"; fi
    if wait_event "${srv}" '.event == "connection-closed" and .station == $s' --arg s "${STATION}" >/dev/null
    then ok "server sees the held connection close"; else fail "server did not report the close of the held connection"; fi
    stop_container "${sta}"

    # SIGTERM to client run: exit 0.
    start "${sta}" "${ADAPTER}" -- client run --version "${V}" --url "ws://${srv}:9000/ocpp"
    wait_ready "${sta}" || fail "client run did not become ready"
    docker stop -t 15 "${sta}" >/dev/null
    code=$(docker inspect --format '{{.State.ExitCode}}' "${sta}")
    exited "${sta}"
    if [[ "${code}" == 0 ]] && events "${sta}" | tail -1 | jq -e '.event == "stopped"' >/dev/null 2>&1
    then ok "client run SIGTERM: stopped, exit 0"; else fail "client run SIGTERM: exit ${code}"; fi
    if grep -q . < <(events "${sta}" | grep -v '^{'); then fail "client run stdout has lines that are not JSON"; else ok "client run stdout is JSON Lines only"; fi
    stop_container "${sta}"; stop_container "${srv}"

    # client run that cannot connect: exit 3.
    start "${sta}" "${ADAPTER}" -- client run --version "${V}" --url "ws://no-such-host-${RUN_ID}:9000/ocpp" --connect-timeout-ms 1500
    for _ in $(seq 1 100); do [[ "$(docker inspect -f '{{.State.Running}}' "${sta}")" == "true" ]] || break; sleep 0.2; done
    code=$(docker inspect --format '{{.State.ExitCode}}' "${sta}")
    exited "${sta}"
    if [[ "${code}" == 3 ]] && events "${sta}" | sed -n 1p | jq -e '.event == "connection-failed"' >/dev/null 2>&1
    then ok "client run that cannot connect: connection-failed, exit 3"; else fail "client run that cannot connect: exit ${code}, events: $(events "${sta}" | tr '\n' ' ')"; fi
    stop_container "${sta}"
}

# ---- transport: security profiles 2 and 3, compression ----

# known_bug <test id>: the evidence of a known upstream bug of this adapter
# (tests/known-bugs.tsv) that explains a failure of that test when the
# adapter is its own peer, as scripts/interop.sh reports it (KNOWN_ISSUE).
known_bug() {
    local who version regex evidence _ adapter peer upstream
    upstream=$(jq -r '.upstream.version' <<<"${caps}")
    while IFS=$'\t' read -r who version regex evidence _; do
        [[ -z "${who}" || "${who}" == \#* ]] && continue
        adapter="${who%%[:@]*}"; peer=""
        [[ "${who}" == *@* ]] && peer="${who#*@}"
        if [[ "${adapter}" == "${ADAPTER}" && "${version}" == "${upstream}" && ( -z "${peer}" || "${peer}" == "${STA_ADAPTER}" ) \
              && "$1" =~ ${regex} ]]; then
            echo "${evidence}"; return 0
        fi
    done < "${ROOT}/tests/known-bugs.tsv"
    return 1
}

# verdict <test id> <label> <problem>: ok, fail, or a known upstream bug. A
# known bug that does not show any more fails, so that the list cannot go stale.
verdict() {
    local evidence
    if evidence=$(known_bug "$1"); then
        if [[ -n "$3" ]]; then KNOWN=$((KNOWN + 1)); log "known upstream bug: ${CHECK_PREFIX}$2: $3 (${evidence})"
        else fail "$2: passes, but tests/known-bugs.tsv lists a bug for $1 (${evidence}): remove the entry"; fi
    elif [[ -n "$3" ]]; then fail "$2: $3"
    else ok "$2"; fi
}

# tls_client <want: ok|connect-failed> <label> [client flags...]: a one-shot
# Heartbeat with the run's TLS material mounted at /tls.
tls_client() {
    local want="$1" label="$2"; shift 2
    local doc code
    doc=$(run_client "${STA_ADAPTER}" -v "${WORK}/tls:/tls:ro" -v "${WORK}/wrong:/wrong:ro" \
        --add-host host.docker.internal:host-gateway -- Heartbeat --version "${V}" \
        --connect-timeout-ms 5000 "$@"); code=$?
    if [[ "${want}" == ok ]]; then
        if [[ "${code}" == 0 ]] && jq -e '.ok == true' <<<"${doc}" >/dev/null 2>&1; then ok "${label}"; else fail "${label}: exit ${code}, ${doc}"; fi
    elif [[ "${code}" == 3 ]] && jq -e '.ok == false and .error.code == "connect-failed"' <<<"${doc}" >/dev/null 2>&1; then
        ok "${label}: connect-failed"
    else
        fail "${label}: exit ${code}, want 3 connect-failed: ${doc}"
    fi
}

# rejected <server> <n>: the server reported at least n connection-rejected
# events with reason authentication for the station.
rejected() {
    local i
    for i in $(seq 1 50); do
        [[ $(events "$1" | jq -c --arg s "${STATION}" 'select(.event == "connection-rejected" and .station == $s and .reason == "authentication")' 2>/dev/null | wc -l) -ge "$2" ]] && return 0
        sleep 0.1
    done
    return 1
}

# A station that stays connected over the transport the flags set up: two
# CALLs from the station, two from the CSMS (the second message in each
# direction is the one a broken compression context fails on). Prints the
# problems, nothing when every CALL is answered.
session_problems() {  # session_problems <server container> <station container>
    local srv="$1" sta="$2" doc
    doc=$(docker exec "${sta}" ocpp-interop call BootNotification --payload "$(jq -c '.samples.boot.payload' "${FIXTURE}")" --timeout-ms 5000 2>/dev/null)
    jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || echo "BootNotification: ${doc:0:200}"
    doc=$(docker exec "${sta}" ocpp-interop call Heartbeat --timeout-ms 5000 2>/dev/null)
    jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || echo "Heartbeat: ${doc:0:200}"
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" ChangeAvailability \
        --payload "$(jq -c '.samples.changeAvailability.payload' "${FIXTURE}")" --timeout-ms 5000 2>/dev/null)
    jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || echo "ChangeAvailability from the CSMS: ${doc:0:200}"
    doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" ClearCache --payload '{}' --timeout-ms 5000 2>/dev/null)
    jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || echo "ClearCache from the CSMS: ${doc:0:200}"
}

# ---- TLS versions and cipher suites (2.0.1 and 2.1 Part 2 A00, as the OCA
# Security Operations Guide v1.0, January 2026, appendix A §10.1, reproduces
# them in its policy OCPP-TLS12-2020) ----
#
# A00.FR.313-315: TLS 1.2 or later only, at both ends.
# A00.FR.318: the CSMS supports TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,
#   TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, TLS_RSA_WITH_AES_128_GCM_SHA256
#   and TLS_RSA_WITH_AES_256_GCM_SHA384 (the ECDSA suites with an ECDSA
#   server certificate, the RSA ones with an RSA certificate).
# A00.FR.319: the station supports both ECDSA suites, or both RSA suites.
# The guide's "[New]" ECDHE_RSA suites are SHOULDs of that policy: recorded,
# not judged. The guide does not reproduce the 1.6 Security Whitepaper's
# suites: in 1.6 every suite is recorded, not judged.
# A probe is evidence only beside a control: the same endpoint, port and
# material complete a TLS 1.2 handshake first; a timeout, an unreachable
# port or a closed TCP connection before CONNECTED is never a refusal.
SUITES_RSA_REQUIRED="AES128-GCM-SHA256 AES256-GCM-SHA384"            # TLS_RSA_WITH_AES_{128_GCM_SHA256,256_GCM_SHA384}
SUITES_ECDSA_REQUIRED="ECDHE-ECDSA-AES128-GCM-SHA256 ECDHE-ECDSA-AES256-GCM-SHA384"
SUITES_RSA_RECOMMENDED="ECDHE-RSA-AES128-GCM-SHA256 ECDHE-RSA-AES256-GCM-SHA384"

# tls_handshake <port> [s_client flags...]: one handshake from the host's
# openssl with the server's published port. Prints one of
#   ok <protocol> <cipher>   the handshake completed
#   alert <description>      the server refused it with a TLS alert
#   closed                   TCP connected, the handshake ended without one
#   unreachable | timeout    no evidence either way
tls_handshake() {
    local port="$1" out code; shift
    out=$(timeout 15 openssl s_client -connect "127.0.0.1:${port}" -servername localhost "$@" </dev/null 2>&1); code=$?
    if [[ "${code}" == 124 ]]; then echo timeout
    elif ! grep -q '^CONNECTED(' <<<"${out}"; then echo unreachable
    elif grep -Eq '^New, .*Cipher is [^(]' <<<"${out}"; then
        echo "ok $(sed -n 's/^ *Protocol *: //p' <<<"${out}" | tail -1) $(sed -n 's/^ *Cipher *: //p' <<<"${out}" | tail -1)"
    elif grep -q 'alert' <<<"${out}"; then echo "alert $(grep -o 'alert [a-z_ ]*' <<<"${out}" | head -1)"
    else echo closed; fi
}

# old_tls_ok: the host's openssl can still complete TLS 1.0 and 1.1 (at
# security level 0) with an openssl s_server of its own, so that a refusal
# says something about the adapter. Checked once.
OLD_TLS=""
old_tls_ok() {
    if [[ -z "${OLD_TLS}" ]]; then
        local port=$((20000 + RANDOM % 20000)) pki="${WORK}/tls/${VDIR}/rsa/server" pid v
        OLD_TLS=yes
        for v in 1 1_1; do
            openssl s_server -accept "${port}" "-tls${v}" -cipher 'DEFAULT:@SECLEVEL=0' -cert "${pki}/server.crt" -key "${pki}/server.key" \
                -naccept 1 >/dev/null 2>&1 & pid=$!
            sleep 0.5
            [[ "$(tls_handshake "${port}" "-tls${v}" -cipher 'DEFAULT:@SECLEVEL=0')" == ok* ]] || OLD_TLS=no
            kill "${pid}" 2>/dev/null; wait "${pid}" 2>/dev/null
        done
    fi
    [[ "${OLD_TLS}" == yes ]]
}

# tls_control <server container> <profile> <type> <s_client cert flags...>:
# sets TLS_PORT to the server's published port once a TLS 1.2 handshake with
# it succeeded; fails otherwise.
tls_control() {
    local srv="$1" p="$2" type="$3" r; shift 3
    TLS_PORT=$(docker port "${srv}" 9000/tcp 2>/dev/null | sed -n '1s/.*://p')
    r=$(tls_handshake "${TLS_PORT}" -tls1_2 "$@")
    if [[ "${r}" != "ok TLSv1.2 "* ]]; then
        fail "profile ${p} (${type}): control: no TLS 1.2 handshake with the server through its published port (${r}); TLS versions and suites not checked"
        return 1
    fi
}

# tls_versions <server container> <profile> <host dir of the TLS material>:
# the server refuses TLS 1.0 and 1.1 (A00.FR.313-315).
tls_versions() {
    local srv="$1" p="$2" tls="$3" port r v certs=()
    [[ "${p}" == 3 ]] && certs=(-cert "${tls}/station/client.crt" -key "${tls}/station/client.key")
    tls_control "${srv}" "${p}" rsa ${certs[@]+"${certs[@]}"} || return 0
    port="${TLS_PORT}"
    for v in 1 1_1; do
        r=$(tls_handshake "${port}" "-tls${v}" -cipher 'DEFAULT:@SECLEVEL=0' ${certs[@]+"${certs[@]}"})
        case "${r}" in
            ok*) verdict "${VDIR}.tls.csms-refuses-tls${v}" "profile ${p}: the server refuses TLS ${v/_/.}" "it completes the handshake (${r})" ;;
            alert*|closed) ok "profile ${p}: the server refuses TLS ${v/_/.} (${r}; TLS 1.2 control completed)" ;;
            *) fail "profile ${p}: TLS ${v/_/.}: no evidence (${r}), although the TLS 1.2 control completed" ;;
        esac
    done
}

# tls_suites <server container> <profile> <rsa|ec> <host dir of the TLS
# material>: each suite of A00.FR.318 for the certificate's type, offered
# alone with TLS 1.2 (so that TLS 1.3 cannot hide it), must be negotiated.
tls_suites() {
    local srv="$1" p="$2" type="$3" tls="$4" port r suite certs=() required recommended=""
    [[ "${p}" == 3 ]] && certs=(-cert "${tls}/station/client.crt" -key "${tls}/station/client.key")
    tls_control "${srv}" "${p}" "${type}" ${certs[@]+"${certs[@]}"} || return 0
    port="${TLS_PORT}"
    if [[ "${type}" == rsa ]]; then required="${SUITES_RSA_REQUIRED}"; recommended="${SUITES_RSA_RECOMMENDED}"; else required="${SUITES_ECDSA_REQUIRED}"; fi
    for suite in ${required} ${recommended}; do
        r=$(tls_handshake "${port}" -tls1_2 -cipher "${suite}" ${certs[@]+"${certs[@]}"})
        local label="profile ${p} (${type}): the server negotiates ${suite} with TLS 1.2"
        case "${r}" in
            "ok TLSv1.2 ${suite}")
                ok "${label}" ;;
            ok*|alert*|closed)
                if [[ "${V}" == 1.6 || " ${recommended} " == *" ${suite} "* ]]; then
                    log "${CHECK_PREFIX}recorded: ${label}: no (${r})$([[ "${V}" == 1.6 ]] && echo "; not judged in 1.6" || echo "; a SHOULD of OCPP-TLS12-2020")"
                else
                    verdict "${VDIR}.tls.csms-suite.${suite}" "${label} (A00.FR.318)" "not negotiated (${r})"
                fi ;;
            *) fail "${label}: no evidence (${r}), although the TLS 1.2 control completed" ;;
        esac
    done
}

# station_handshake <port> <s_server flags...> -- <client flags...>: an openssl
# s_server on the host, and a one-shot station connecting to it through
# host.docker.internal. Prints "finished" (the station sent its Finished:
# it completed the handshake), "refused" (a ClientHello, no Finished) or
# "unreached" (no ClientHello: no evidence).
station_handshake() {
    local port="$1" sflags=() log pid; shift
    while [[ "$1" != "--" ]]; do sflags+=("$1"); shift; done; shift
    log="${WORK}/s_server-${RUN_ID}-${port}.log"
    openssl s_server -accept "${port}" "${sflags[@]}" -msg -naccept 1 >"${log}" 2>&1 & pid=$!
    sleep 0.5
    run_client "${STA_ADAPTER}" -v "${WORK}/tls:/tls:ro" --add-host host.docker.internal:host-gateway -- Heartbeat --version "${V}" \
        --connect-timeout-ms 5000 --url "wss://host.docker.internal:${port}/ocpp" "$@" >/dev/null 2>&1
    kill "${pid}" 2>/dev/null; wait "${pid}" 2>/dev/null
    if ! grep -q 'ClientHello' "${log}"; then echo unreached
    elif grep -Eq '^<<< TLS 1\.[0-3], Handshake .*Finished' "${log}"; then echo finished
    else echo refused; fi
}

# station_tls <profile> <host dir of the TLS material>: the station refuses
# TLS 1.0 and 1.1 (A00.FR.313-315), and supports both suites of one pair of
# A00.FR.319, each offered alone by a TLS 1.2 server on the host. A control
# first: the station completes a TLS 1.2 handshake with the same server.
station_tls() {
    local p="$1" tls="$2" v r suite type port pairs="" detail="" ctl
    ctl=$(station_handshake $((20000 + RANDOM % 20000)) -tls1_2 -cert "${tls}/rsa/server/server.crt" -key "${tls}/rsa/server/server.key" -- \
        --security-profile "${p}" --tls-dir "/tls/${VDIR}/rsa/station")
    if [[ "${ctl}" != finished ]]; then
        fail "profile ${p}: control: the station completed no TLS 1.2 handshake with a server on the host (${ctl}); its TLS versions and suites not checked"
        return 0
    fi
    for v in 1 1_1; do
        r=$(station_handshake $((20000 + RANDOM % 20000)) "-tls${v}" -cipher 'DEFAULT:@SECLEVEL=0' \
            -cert "${tls}/rsa/server/server.crt" -key "${tls}/rsa/server/server.key" -- --security-profile "${p}" --tls-dir "/tls/${VDIR}/rsa/station")
        case "${r}" in
            refused) ok "profile ${p}: the station refuses TLS ${v/_/.} (TLS 1.2 control completed)" ;;
            finished) verdict "${VDIR}.tls.station-refuses-tls${v}" "profile ${p}: the station refuses TLS ${v/_/.}" "it completes the handshake" ;;
            *) fail "profile ${p}: TLS ${v/_/.}: the station did not reach the server, although the control did" ;;
        esac
    done
    for type in rsa ec; do
        local all=yes
        local list="${SUITES_ECDSA_REQUIRED}"
        [[ "${type}" == rsa ]] && list="${SUITES_RSA_REQUIRED} ${SUITES_RSA_RECOMMENDED}"
        for suite in ${list}; do
            port=$((20000 + RANDOM % 20000))
            r=$(station_handshake "${port}" -tls1_2 -cipher "${suite}" -cert "${tls}/${type}/server/server.crt" -key "${tls}/${type}/server/server.key" -- \
                --security-profile "${p}" --tls-dir "/tls/${VDIR}/${type}/station")
            [[ "${r}" == unreached ]] && { fail "profile ${p}: ${suite}: the station did not reach the server, although the control did"; all=no; continue; }
            detail+="${suite}=$([[ "${r}" == finished ]] && echo yes || echo no) "
            [[ " ${SUITES_RSA_RECOMMENDED} " == *" ${suite} "* ]] && continue
            [[ "${r}" == finished ]] || all=no
        done
        [[ "${all}" == yes ]] && pairs+="${type} "
    done
    if [[ "${V}" == 1.6 ]]; then
        log "${CHECK_PREFIX}recorded: profile ${p}: station TLS 1.2 suites: ${detail}(not judged in 1.6)"
    elif [[ -n "${pairs}" ]]; then
        ok "profile ${p}: the station supports a pair of A00.FR.319 (${pairs% }): ${detail% }"
    else
        verdict "${VDIR}.tls.station-suites" "profile ${p}: the station supports both ECDSA or both RSA suites (A00.FR.319)" "${detail% }"
    fi
}

tls_checks() {
    has_role server || return 0
    local srv="tls-${RUN_ID}" sta="tlssta-${RUN_ID}" alias="unlisted-${RUN_ID}" p type dir problems
    local url="wss://tls-${RUN_ID}:9000/ocpp"
    dir="${WORK}/tls/${VDIR}"
    if [[ ! -d "${dir}" ]]; then
        { make_pki "${dir}/rsa" rsa "${STATION}" "${srv}" localhost 127.0.0.1 host.docker.internal \
            && make_pki "${dir}/ec" ec "${STATION}" "${srv}" localhost 127.0.0.1 host.docker.internal; } || { fail "cannot generate the TLS material"; return 0; }
        mkdir -p "${WORK}/wrong/${VDIR}/baseline"
        jq '.stations[0].password = "NotThePassword000001"' "${FIXTURE}" > "${WORK}/wrong/${VDIR}/baseline/fixture.json"
        chmod -R a+rX "${WORK}/wrong"
    fi
    local first_tls=""
    has_profile 3 && first_tls=3
    has_profile 2 && first_tls=2
    for p in 2 3; do
        has_profile "${p}" || continue
        for type in rsa ec; do
            local tls="/tls/${VDIR}/${type}"
            start "${srv}" "${ADAPTER}" -v "${WORK}/tls:/tls:ro" --network-alias "${alias}" -p 127.0.0.1::9000 -- \
                server --version "${V}" --security-profile "${p}" --tls-dir "${tls}/server"
            if ! wait_ready "${srv}"; then fail "profile ${p} (${type}): the server did not become ready"; stop_container "${srv}"; continue; fi
            if wait_event "${srv}" '.event == "ready" and .securityProfile == $p' --argjson p "${p}" >/dev/null
            then ok "profile ${p} (${type}): ready event"; else fail "profile ${p} (${type}): no ready event with securityProfile ${p}"; fi
            tls_client ok "profile ${p} (${type}): accepted" --url "${url}" --security-profile "${p}" --tls-dir "${tls}/station"
            if wait_event "${srv}" '.event == "connection-opened" and .station == $s' --arg s "${STATION}" >/dev/null
            then ok "profile ${p} (${type}): connection-opened"; else fail "profile ${p} (${type}): no connection-opened event"; fi
            # The cipher suites of the CSMS for this certificate type (A00.FR.318).
            [[ "${p}" == "${first_tls}" ]] && tls_suites "${srv}" "${p}" "${type}" "${dir}/${type}"
            if [[ "${type}" == rsa ]]; then
                # What must not connect.
                tls_client connect-failed "profile ${p}: plain ws:// to the TLS server" --url "ws://${srv}:9000/ocpp"
                tls_client connect-failed "profile ${p}: a server certificate from another CA" \
                    --url "${url}" --security-profile "${p}" --tls-dir "${tls}/untrusted"
                tls_client connect-failed "profile ${p}: a host name the server certificate does not name" \
                    --url "wss://${alias}:9000/ocpp" --security-profile "${p}" --tls-dir "${tls}/station"
                if [[ "${p}" == 2 ]]; then
                    tls_client connect-failed "profile 2: wrong password" --url "${url}" --security-profile 2 \
                        --tls-dir "${tls}/station" --fixture "/wrong/${VDIR}/baseline/fixture.json"
                    if rejected "${srv}" 1; then ok "profile 2: connection-rejected authentication"; else fail "profile 2: no connection-rejected event for a wrong password"; fi
                else
                    tls_client connect-failed "profile 3: a client certificate of another identity" \
                        --url "${url}" --security-profile 3 --tls-dir "${tls}/other-cn"
                    if rejected "${srv}" 1; then ok "profile 3: connection-rejected authentication"; else fail "profile 3: no connection-rejected event for a certificate of another identity"; fi
                    tls_client connect-failed "profile 3: a client certificate from another CA" \
                        --url "${url}" --security-profile 3 --tls-dir "${tls}/other-ca"
                    tls_client connect-failed "profile 3: no client certificate" \
                        --url "${url}" --security-profile 2 --tls-dir "${tls}/station"
                    tls_client connect-failed "profile 3: an expired client certificate" \
                        --url "${url}" --security-profile 3 --tls-dir "${tls}/station-expired"
                    tls_client ok "profile 3: a client certificate from an intermediate CA, sent with the intermediate" \
                        --url "${url}" --security-profile 3 --tls-dir "${tls}/station-chain"
                    tls_client ok "profile 3: a renewed client certificate (a new key, the same identity and CA)" \
                        --url "${url}" --security-profile 3 --tls-dir "${tls}/station-renewed"
                fi
                # TLS versions, from both ends, at the first TLS profile the
                # adapter has: the profile does not change them.
                if [[ "${p}" == "${first_tls}" ]]; then
                    if old_tls_ok; then
                        tls_versions "${srv}" "${p}" "${dir}/rsa"
                    else
                        log "profile ${p}: TLS 1.0 and 1.1 not offered to the server: the host's openssl cannot complete them"
                    fi
                    if has_role client; then
                        if old_tls_ok; then station_tls "${p}" "${dir}"; else log "profile ${p}: the station's TLS versions and suites not checked: the host's openssl cannot complete TLS 1.0 and 1.1"; fi
                    fi
                fi
                # A station that stays connected, CALLs from both ends.
                start "${sta}" "${STA_ADAPTER}" -v "${WORK}/tls:/tls:ro" -- client run --version "${V}" --url "${url}" \
                    --security-profile "${p}" --tls-dir "${tls}/station"
                if wait_ready "${sta}"; then
                    problems=$(session_problems "${srv}" "${sta}")
                    if [[ -z "${problems}" ]]; then ok "profile ${p}: client run, CALLs from both ends"; else fail "profile ${p}: client run: ${problems}"; fi
                else
                    fail "profile ${p}: client run did not connect"
                fi
                stop_container "${sta}"
            fi
            stop_container "${srv}"
        done
        server_certificates "${p}"
        [[ "${p}" == 3 ]] && client_ca_rollover
    done
}

# client_ca_rollover: a CSMS whose ca.crt holds the old and a new station CA
# (a CA rollover) accepts client certificates of both (RFC 5280 §6: any
# trusted root anchors a path).
client_ca_rollover() {
    local srv="tls-${RUN_ID}" url="wss://tls-${RUN_ID}:9000/ocpp" tls="/tls/${VDIR}/rsa"
    start "${srv}" "${ADAPTER}" -v "${WORK}/tls:/tls:ro" -- \
        server --version "${V}" --security-profile 3 --tls-dir "${tls}/server-rollover"
    if wait_ready "${srv}"; then
        tls_client ok "profile 3, CA rollover: a client certificate of the old CA" --url "${url}" --security-profile 3 --tls-dir "${tls}/station"
        tls_client ok "profile 3, CA rollover: a client certificate of the new CA" --url "${url}" --security-profile 3 --tls-dir "${tls}/station-next"
    else
        fail "profile 3, CA rollover: the server did not become ready with two CA certificates in ca.crt"
    fi
    stop_container "${srv}"
}

# ---- certificate rotation and security events (contract 0.9), the station
# against scripts/ws-probe.py tls-csms on the host. One station process with
# --reconnect meets, attempt after attempt, the CSMS certificate, an expired
# one, one of an untrusted CA, TLS 1.1 at most, a renewed certificate and one
# of a new CA it trusts beside the old (its ca.crt holds both). Run once per
# adapter, in the newest version its station has: this is transport. ----
# ---- offline: CALLs in flight when a connection is lost, CALLs while away ----
#
# Queues and retries are the stack's (or the application's): the probe and
# these steps record them. Judged: a call returns within its --timeout-ms and
# never reports an answer the peer did not give; with no connection a
# server's call answers not-connected (contract); a CALLERROR comes back as
# call-error with its code; CALL IDs (in ws-probe); the station reconnects.
ms_now() { python3 -c 'import time; print(int(time.time() * 1000))'; }
# answered_step <probe output> <step> <result document>: the probe answered
# a CALL of the step, and the result carries that answer (its data).
answered_step() {
    grep -F '"event": "answered"' "$1" | jq -e --arg s "$2" 'select(.step == $s)' >/dev/null 2>&1 \
        && jq -e --arg d "$2-answer" '.response.data == $d' <<<"$3" >/dev/null 2>&1
}
# result_doc <result>: a result document of call (ok true or false).
result_doc() { jq -e '.ok | type == "boolean"' <<<"$1" >/dev/null 2>&1; }
# wait_conn <probe output> <n> [seconds, default 60]: connection n reached the
# probe within the time; with 0, whether it has now (one check).
wait_conn() {
    local i n=$(( ${3:-60} * 5 ))
    for i in $(seq 0 "${n}"); do
        jq -e --argjson n "$2" 'select(.event == "connected" and .n == $n)' "$1" >/dev/null 2>&1 && return 0
        [[ "${i}" -lt "${n}" ]] && sleep 0.2
    done
    return 1
}
# offline_call <label> <id> <probe output> <container> <step> <timeout ms> [call flags...]: one
# call, judged on its time and on agreeing with the wire; prints its result.
offline_call() {
    local label="$1" id="$2" o="$3" c="$4" step="$5" ms="$6" t0 r t; shift 6
    t0=$(ms_now); r=$(dt_call "${c}" "${step}" "${ms}" "$@"); t=$(( $(ms_now) - t0 ))
    if [[ "${t}" -gt $((ms + 3000)) ]]; then
        verdict "${id}" "${label}: returns within its timeout" "${t} ms for a timeout of ${ms} ms: ${r:0:200}"
    elif ! result_doc "${r}"; then
        verdict "${id}" "${label}: returns a result document" "no result document after ${t} ms: ${r:0:200}"
    elif jq -e '.ok == true' <<<"${r}" >/dev/null 2>&1 && ! answered_step "${o}" "${step}" "${r}"; then
        verdict "${id}" "${label}: reports only answers the peer gave" "ok, but the peer never answered ${step} with it: ${r:0:200}"
    else
        ok "${label}: $(jq -r 'if .ok then "answered" else "error " + (.error.code // "?") end' <<<"${r}" 2>/dev/null) after ${t} ms"
    fi
    LAST_CALL="${r}"
}
offline_checks() {
    local sub out port pid sta srv oauth=() q f
    sub=$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')
    if has_role client && jq -e --arg v "${V}" '.versions[$v].client.reconnect == true and (.versions[$v].client.sends | index("DataTransfer"))' <<<"${caps}" >/dev/null 2>&1; then
        out="${WORK}/offline-${VDIR}-station.jsonl"; sta="offsta-${RUN_ID}"; f="${WORK}/offline-$$"
        port=0
        python3 "${ROOT}/scripts/ws-probe.py" offline-csms --port "${port}" --subprotocol "${sub}" --version "${V}" --total 200 >"${out}" 2>&1 & pid=$!
        port=$(probe_port "${out}" "${pid}")
        start "${sta}" "${ADAPTER}" --add-host host.docker.internal:host-gateway -- client run --version "${V}" \
            --url "ws://host.docker.internal:${port}/ocpp" --reconnect
        if wait_ready "${sta}" && wait_conn "${out}" 1; then
            offline_call "offline (station): the connection is lost with the CALL in flight" "${VDIR}.offline.station.inflight" \
                "${out}" "${sta}" inflight-1 15000
            log "${CHECK_PREFIX}recorded: offline (station): lost in flight: $(jq -c '{ok, error: .error.code}' <<<"${LAST_CALL}" 2>/dev/null)"
            if wait_line "${out}" 'select(.event == "dropped")' && ! wait_conn "${out}" 2 0; then
                offline_call "offline (station): a CALL while there is no connection" "${VDIR}.offline.station.no-connection" \
                    "${out}" "${sta}" offline-1 3000
                log "${CHECK_PREFIX}recorded: offline (station): no connection: $(jq -c '{ok, error: .error.code}' <<<"${LAST_CALL}" 2>/dev/null)"
                # Three CALLs while away, 0.3 s apart, each with a minute to be answered.
                local qp=()
                for q in 1 2 3; do dt_call "${sta}" "queued-${q}" 60000 > "${f}.${q}" & qp+=($!); sleep 0.3; done
                wait_conn "${out}" 2 120 || verdict "${VDIR}.offline.station.reconnect" "offline (station): the station reconnects" \
                    "client run --reconnect did not connect again within 120 s"
                wait "${qp[@]}"
                for q in 1 2 3; do
                    if ! result_doc "$(cat "${f}.${q}")"; then
                        verdict "${VDIR}.offline.station.queued" "offline (station): returns a result document" "queued-${q}: $(head -c 200 "${f}.${q}")"
                    elif jq -e '.ok == true' "${f}.${q}" >/dev/null 2>&1 && ! answered_step "${out}" "queued-${q}" "$(cat "${f}.${q}")"; then
                        verdict "${VDIR}.offline.station.queued" "offline (station): reports only answers the peer gave" "queued-${q}: ok, but the peer never answered it with that"
                    fi
                    log "${CHECK_PREFIX}recorded: offline (station): queued-${q}: $(jq -c '{ok, error: .error.code, ms: .elapsedMs}' "${f}.${q}" 2>/dev/null)"
                done
                rm -f "${f}".?
            fi
            if wait_conn "${out}" 2 0; then
                # The adapter may take a moment to use the new connection.
                for q in $(seq 1 15); do
                    jq -e '.error.code == "not-connected"' <<<"$(dt_call "${sta}" "now-${q}" 3000)" >/dev/null 2>&1 || break
                    sleep 1
                done
                q=$(dt_call "${sta}" err-1 10000)
                if jq -e '.ok == false and .error.code == "call-error" and .callError.code == "InternalError"' <<<"${q}" >/dev/null 2>&1; then
                    ok "offline (station): a CALLERROR comes back as call-error with its code"
                else
                    verdict "${VDIR}.offline.station.call-error" "offline (station): a CALLERROR comes back as call-error with its code" "${q:0:200}"
                fi
                dt_call "${sta}" "done" 10000 >/dev/null
            fi
        else
            fail "offline (station): client run did not connect to the probe"
        fi
        wait "${pid}"
        probe_verdicts "${VDIR}.offline.station" "offline (station):" < <(grep '"check"' "${out}")
        stop_container "${sta}"
    fi
    if has_role server && jq -e --arg v "${V}" '.versions[$v].server.sends | index("DataTransfer")' <<<"${caps}" >/dev/null 2>&1; then
        out="${WORK}/offline-${VDIR}-csms.jsonl"; srv="offsrv-${RUN_ID}"
        [[ "${BASE_PROFILE}" == 1 ]] && oauth=(--user "${STATION}" --password "$(jq -r --arg s "${STATION}" '.stations[] | select(.id == $s) | .password' "${FIXTURE}")")
        start "${srv}" "${ADAPTER}" -p 127.0.0.1::9000 -- server --version "${V}"
        if wait_ready "${srv}"; then
            port=$(docker port "${srv}" 9000/tcp | sed -n '1s/.*://p')
            python3 "${ROOT}/scripts/ws-probe.py" offline-station --url "ws://127.0.0.1:${port}/ocpp/${STATION}" --subprotocol "${sub}" \
                --boot "$(jq -c '.samples.boot.payload' "${FIXTURE}")" ${oauth[@]+"${oauth[@]}"} >"${out}" 2>&1 & pid=$!
            if wait_conn "${out}" 1; then
                INFLIGHT_T0=$(ms_now)
                offline_call "offline (CSMS): the connection is lost with the CALL in flight" "${VDIR}.offline.csms.inflight" \
                    "${out}" "${srv}" inflight-1 15000 --station "${STATION}"
                log "${CHECK_PREFIX}recorded: offline (CSMS): lost in flight: $(jq -c '{ok, error: .error.code}' <<<"${LAST_CALL}" 2>/dev/null)"
                if wait_line "${out}" 'select(.event == "dropped")' && ! wait_conn "${out}" 2 0; then
                    sleep 1
                    q=$(dt_call "${srv}" offline-1 3000 --station "${STATION}")
                    if jq -e '.error.code == "not-connected"' <<<"${q}" >/dev/null 2>&1; then
                        ok "offline (CSMS): a CALL to a station that is away answers not-connected"
                    else
                        verdict "${VDIR}.offline.csms.not-connected" "offline (CSMS): a CALL to a station that is away answers not-connected" "${q:0:200}"
                    fi
                fi
                if wait_conn "${out}" 2 30; then
                    settle_call server "${INFLIGHT_T0}"
                    q=$(dt_call "${srv}" now-1 10000 --station "${STATION}")
                    if answered "${q}" now-1; then ok "offline (CSMS): CALLs go to the station's new connection"
                    else verdict "${VDIR}.offline.csms.new-connection" "offline (CSMS): CALLs go to the station's new connection" "${q:0:200}"; fi
                    dt_call "${srv}" "done" 10000 --station "${STATION}" >/dev/null
                else
                    fail "offline (CSMS): the probe did not connect again"
                fi
            else
                fail "offline (CSMS): the probe did not connect: $(head -c 300 "${out}")"
            fi
            wait "${pid}"
            probe_verdicts "${VDIR}.offline.csms" "offline (CSMS):" < <(grep '"check"' "${out}")
        else
            fail "offline (CSMS): the server did not become ready"
        fi
        stop_container "${srv}"
    fi
}

# ---- errors: CALLERRORs through call, and malformed frames (ws-probe) ----
error_steps() {
    local label="$1" c="$2" id="$3" code r want; shift 3
    local desc='ocpp-interop: an error on purpose, with ünïcöde' details='{"otfabric":{"nested":[1,"two",null,true,2.5]}}'
    local codes=(FormatViolation GenericError InternalError MessageTypeNotSupported NotImplemented NotSupported OccurrenceConstraintViolation
                 PropertyConstraintViolation ProtocolError RpcFrameworkError SecurityError TypeConstraintViolation)
    [[ "${V}" == 1.6 ]] && codes=(NotImplemented NotSupported InternalError ProtocolError SecurityError FormationViolation
                                  PropertyConstraintViolation OccurenceConstraintViolation TypeConstraintViolation GenericError)
    local bad=()
    for code in "${codes[@]}"; do
        r=$(dt_call "${c}" "callerror-${code}" 10000 "$@")
        jq -e --arg c "${code}" --arg d "${desc}" --argjson x "${details}" \
            '.ok == false and .error.code == "call-error" and .callError.code == $c and .callError.description == $d and .callError.details == $x' <<<"${r}" >/dev/null 2>&1 \
            || bad+=("${code}: $(jq -c '{error: .error.code, callError}' <<<"${r}" 2>/dev/null | head -c 240)")
    done
    if [[ ${#bad[@]} -eq 0 ]]; then ok "${label}: every CALLERROR code of ${V} comes back with its description and details"
    else verdict "${id}.callerror-passthrough" "${label}: every CALLERROR code of ${V} comes back with its description and details" "$(IFS='; '; echo "${bad[*]}")"; fi
    r=$(dt_call "${c}" "callerror-empty" 10000 "$@")
    if jq -e '.error.code == "call-error" and .callError.code == "GenericError" and .callError.description == "" and (.callError.details == {} or .callError.details == null)' <<<"${r}" >/dev/null 2>&1
    then ok "${label}: a CALLERROR with an empty description and details"
    else verdict "${id}.callerror-empty" "${label}: a CALLERROR with an empty description and details" "${r:0:240}"; fi
    r=$(dt_call "${c}" "callerror-OTFabricUnknownCode" 10000 "$@")
    log "${CHECK_PREFIX}recorded: ${label}: a CALLERROR code ${V} does not define: $(jq -c '{ok, error: .error.code, code: .callError.code}' <<<"${r}" 2>/dev/null)"
    local role=server t0; [[ "${label}" == *station* ]] && role=client
    t0=$(ms_now); r=$(dt_call "${c}" "badresult-1" 5000 "$@"); want=$(( $(ms_now) - t0 ))
    if [[ "${want}" -le 8000 ]]; then
        log "${CHECK_PREFIX}recorded: ${label}: a CALLRESULT whose payload is an array: $(jq -c '{ok, error: .error.code, response}' <<<"${r}" 2>/dev/null | head -c 200)"
    else
        verdict "${id}.bad-result" "${label}: a CALLRESULT whose payload is an array: call returns within its timeout" "${want} ms"
    fi
    # Where that CALL timed out, the next one waits as after any timeout.
    jq -e '.error.code == "timeout"' <<<"${r}" >/dev/null 2>&1 && settle_call "${role}" "${t0}"
    dt_call "${c}" "done" 10000 "$@" >/dev/null
}
error_checks() {
    local srv="err-${RUN_ID}" sta="errsta-${RUN_ID}" port out pid eauth=() sub
    sub=$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')
    if has_role server && jq -e --arg v "${V}" '.versions[$v].server.sends | index("DataTransfer")' <<<"${caps}" >/dev/null 2>&1; then
        out="${WORK}/errors-${VDIR}-csms.jsonl"
        [[ "${BASE_PROFILE}" == 1 ]] && eauth=(--user "${STATION}" --password "$(jq -r --arg s "${STATION}" '.stations[] | select(.id == $s) | .password' "${FIXTURE}")")
        start "${srv}" "${ADAPTER}" -p 127.0.0.1::9000 -- server --version "${V}"
        if wait_ready "${srv}"; then
            port=$(docker port "${srv}" 9000/tcp | sed -n '1s/.*://p')
            python3 "${ROOT}/scripts/ws-probe.py" csms --url "ws://127.0.0.1:${port}/ocpp/${STATION}" --subprotocol "${sub}" \
                --boot "$(jq -c '.samples.boot.payload' "${FIXTURE}")" --checks errors --version "${V}" ${eauth[@]+"${eauth[@]}"} >"${out}" 2>&1 & pid=$!
            if wait_line "${out}" 'select(.event == "connected")'; then
                error_steps "errors (CSMS)" "${srv}" "${VDIR}.errors.csms" --station "${STATION}"
            else
                fail "errors (CSMS): the probe did not connect: $(head -c 300 "${out}")"
            fi
            wait "${pid}"
            probe_verdicts "${VDIR}.errors.csms" "errors (CSMS):" < <(grep '"check"' "${out}")
        else
            fail "errors (CSMS): the server did not become ready"
        fi
        stop_container "${srv}"
    fi
    if has_role client && jq -e --arg v "${V}" '.versions[$v].client.sends | index("DataTransfer")' <<<"${caps}" >/dev/null 2>&1; then
        out="${WORK}/errors-${VDIR}-station.jsonl"
        port=0
        # A station that re-dials lets the probe go on with the next case on
        # a new connection after one that closed; without it the cases left
        # are reported as not run.
        local recon=() rwait=0
        if jq -e --arg v "${V}" '.versions[$v].client.reconnect == true' <<<"${caps}" >/dev/null 2>&1; then recon=(--reconnect); rwait=150; fi
        python3 "${ROOT}/scripts/ws-probe.py" station --port "${port}" --mode errors --version "${V}" --accept-timeout 30 \
            --reconnect-wait "${rwait}" --subprotocol "${sub}" >"${out}" 2>&1 & pid=$!
        port=$(probe_port "${out}" "${pid}")
        start "${sta}" "${ADAPTER}" --add-host host.docker.internal:host-gateway -- client run --version "${V}" \
            --url "ws://host.docker.internal:${port}/ocpp" ${recon[@]+"${recon[@]}"}
        if wait_ready "${sta}" && wait_line "${out}" 'select(.event == "connected")'; then
            error_steps "errors (station)" "${sta}" "${VDIR}.errors.station"
        else
            fail "errors (station): client run did not connect to the probe"
            kill "${pid}" 2>/dev/null
        fi
        wait "${pid}"
        probe_verdicts "${VDIR}.errors.station" "errors (station):" < <(grep '"check"' "${out}")
        stop_container "${sta}"
    fi
}

# ---- auth: HTTP Basic authentication edges (profiles 1 and 2) ----
auth_station_case() {  # auth_station_case <label> <id> <respond> <want: jq on the handshake line> <client flags...>
    local label="$1" id="$2" respond="$3" want="$4" port out pid doc code; shift 4
    out="${WORK}/auth-${VDIR}-$$.jsonl"; port=0
    python3 "${ROOT}/scripts/ws-probe.py" auth-station --port "${port}" --version "${V}" --respond "${respond}" --accept-timeout 20 \
        --subprotocol "$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')" \
        ${AUTH_PASSWORD:+--password "${AUTH_PASSWORD}"} >"${out}" 2>&1 & pid=$!
    port=$(probe_port "${out}" "${pid}")
    doc=$(run_client "${ADAPTER}" --add-host host.docker.internal:host-gateway -- Heartbeat --version "${V}" \
        --url "ws://host.docker.internal:${port}/ocpp" --connect-timeout-ms 5000 "$@"); code=$?
    wait "${pid}"
    if [[ "${respond}" == 401 ]]; then
        if [[ "${code}" == 3 ]] && jq -e '.error.code == "connect-failed"' <<<"${doc}" >/dev/null 2>&1; then ok "${label}"
        else verdict "${id}" "${label}" "exit ${code}, ${doc:0:200}"; fi
    elif grep -F '"handshake"' "${out}" | head -1 | jq -e "${want}" >/dev/null 2>&1; then
        ok "${label}"
    else
        verdict "${id}" "${label}" "$(grep -F '"handshake' "${out}" | head -1 | head -c 300)"
    fi
    rm -f "${out}"
}
auth_checks() {
    local p srv="auth-${RUN_ID}" url ca targs=() dir sub pw1 sid3 pw3 want
    sub=$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')
    pw1=$(jq -r '.stations[0].password' "${FIXTURE}")
    if has_role server; then
        for p in 1 2; do
            has_profile "${p}" || continue
            ca=""; url="ws://127.0.0.1"; targs=(-- server --version "${V}" --security-profile 1)
            if [[ "${p}" == 2 ]]; then
                dir="${WORK}/tls/${VDIR}"
                [[ -d "${dir}" ]] || { log "auth (CSMS): profile 2 not tested: no TLS material"; continue; }
                targs=(-v "${WORK}/tls:/tls:ro" -- server --version "${V}" --security-profile 2 --tls-dir "/tls/${VDIR}/rsa/server")
                url="wss://127.0.0.1"; ca="${dir}/rsa/station/ca.crt"
            fi
            start "${srv}" "${ADAPTER}" -p 127.0.0.1::9000 "${targs[@]}"
            if wait_ready "${srv}"; then
                local port out="${WORK}/auth-${VDIR}-csms-p${p}.jsonl"
                port=$(docker port "${srv}" 9000/tcp | sed -n '1s/.*://p')
                python3 "${ROOT}/scripts/ws-probe.py" auth-csms --url "${url}:${port}/ocpp/${STATION}" --subprotocol "${sub}" \
                    --user "${STATION}" --password "${pw1}" ${ca:+--ca "${ca}"} \
                    --other-user "$(jq -r '.stations[1].id' "${FIXTURE}")" --other-password "$(jq -r '.stations[1].password' "${FIXTURE}")" >"${out}" 2>&1
                probe_verdicts "${VDIR}.auth.csms.p${p}" "auth (CSMS, profile ${p}):" < <(grep '"check"' "${out}")
            else
                fail "auth (CSMS, profile ${p}): the server did not become ready"
            fi
            stop_container "${srv}"
        done
    fi
    if has_role client; then
        if has_client_profile 0 "${V}"; then
            AUTH_PASSWORD="" auth_station_case "auth (station, profile 0): no Authorization header" "${VDIR}.auth.station.p0-no-header" 101 \
                '.authorization == 0'
        fi
        if has_client_profile 1 "${V}"; then
            want=".authorization == 1 and (.scheme | ascii_downcase) == \"basic\" and .user == $(jq -cn --arg s "${STATION}" '$s') and .passwordOk == true"
            AUTH_PASSWORD="${pw1}" auth_station_case "auth (station, profile 1): Basic, the identity and the fixture's password" \
                "${VDIR}.auth.station.p1-credentials" 101 "${want}" --security-profile 1
            sid3=$(jq -r '.stations[2].id' "${FIXTURE}"); pw3=$(jq -r '.stations[2].password' "${FIXTURE}")
            want=".user == $(jq -cn --arg s "${sid3}" '$s') and .passwordOk == true and (.path | test(\"%7C\"; \"i\"))"
            AUTH_PASSWORD="${pw3}" auth_station_case "auth (station, profile 1): an identity with every special character, a password of 16 characters" \
                "${VDIR}.auth.station.p1-special-identity" 101 "${want}" --security-profile 1 --station "${sid3}"
            AUTH_PASSWORD="" auth_station_case "auth (station, profile 1): HTTP 401 is connect-failed, exit 3" "${VDIR}.auth.station.p1-401" 401 true \
                --security-profile 1
        fi
    fi
}

# ---- handshake: RFC 6455 opening handshake and subprotocol selection ----
handshake_checks() {
    local srv="hs-${RUN_ID}" sub port out hauth=() r doc code pid sflags=()
    sub=$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')
    if has_role server; then
        [[ "${BASE_PROFILE}" == 1 ]] && hauth=(--user "${STATION}" --password "$(jq -r '.stations[0].password' "${FIXTURE}")")
        start "${srv}" "${ADAPTER}" -p 127.0.0.1::9000 -- server --version "${V}" --security-profile "${BASE_PROFILE}"
        if wait_ready "${srv}"; then
            port=$(docker port "${srv}" 9000/tcp | sed -n '1s/.*://p'); out="${WORK}/handshake-${VDIR}-csms.jsonl"
            python3 "${ROOT}/scripts/ws-probe.py" handshake-csms --url "ws://127.0.0.1:${port}/ocpp/${STATION}" --subprotocol "${sub}" \
                ${hauth[@]+"${hauth[@]}"} >"${out}" 2>&1
            probe_verdicts "${VDIR}.handshake.csms" "handshake (CSMS):" < <(grep '"check"' "${out}")
        else
            fail "handshake (CSMS): the server did not become ready"
        fi
        stop_container "${srv}"
    fi
    has_role client || return 0
    [[ "${BASE_PROFILE}" == 1 ]] && sflags=(--security-profile 1)
    # Framing and the close handshake, from the probe as the CSMS: one
    # client Heartbeat per case, at the newest client version only.
    if [[ "${V}" == "$(jq -r '[.versions | to_entries[] | select(.value.client.supported) | .key] | last // ""' <<<"${caps}")" ]]; then
        port=0; out="${WORK}/framing-${VDIR}-station.jsonl"
        python3 "${ROOT}/scripts/ws-probe.py" framing-station --port "${port}" --subprotocol "${sub}" >"${out}" 2>&1 & pid=$!
        port=$(probe_port "${out}" "${pid}")
        local n
        for n in $(seq 1 16); do
            run_client "${ADAPTER}" --add-host host.docker.internal:host-gateway -- Heartbeat --version "${V}" \
                --url "ws://host.docker.internal:${port}/ocpp" --connect-timeout-ms 5000 --timeout-ms 8000 ${sflags[@]+"${sflags[@]}"} >/dev/null
            kill -0 "${pid}" 2>/dev/null || break
        done
        wait "${pid}"
        probe_verdicts "${VDIR}.framing.station" "framing (station):" < <(grep '"check"' "${out}")
    fi
    for r in ok wrong-accept no-upgrade other-subprotocol status-200 no-subprotocol status-302; do
        port=0; out="${WORK}/handshake-${VDIR}-station-${r}.jsonl"
        python3 "${ROOT}/scripts/ws-probe.py" handshake-station --port "${port}" --subprotocol "${sub}" --version "${V}" \
            --identity "${STATION}" --respond "${r}" >"${out}" 2>&1 & pid=$!
        port=$(probe_port "${out}" "${pid}")
        doc=$(run_client "${ADAPTER}" --add-host host.docker.internal:host-gateway -- Heartbeat --version "${V}" \
            --url "ws://host.docker.internal:${port}/ocpp" --connect-timeout-ms 5000 ${sflags[@]+"${sflags[@]}"}); code=$?
        wait "${pid}"
        case "${r}" in
            ok)
                probe_verdicts "${VDIR}.handshake.station" "handshake (station):" < <(grep '"check"' "${out}")
                if [[ "${code}" == 0 ]]; then ok "handshake (station): a valid 101 connects"
                else verdict "${VDIR}.handshake.station.connects" "handshake (station): a valid 101 connects" "exit ${code}, ${doc:0:200}"; fi ;;
            no-subprotocol|status-302)
                log "${CHECK_PREFIX}recorded: handshake (station): ${r}: exit ${code}, $(jq -c '{ok, error: .error.code}' <<<"${doc}" 2>/dev/null)" ;;
            *)
                if [[ "${code}" == 3 ]] && jq -e '.error.code == "connect-failed"' <<<"${doc}" >/dev/null 2>&1
                then ok "handshake (station): ${r} fails the connection (RFC 6455 §4.1)"
                else verdict "${VDIR}.handshake.station.${r}" "handshake (station): ${r} fails the connection (RFC 6455 §4.1)" "exit ${code}, ${doc:0:200}"; fi ;;
        esac
    done
}

rotation_checks() {
    has_role client || return 0
    local newest
    newest=$(jq -r '[.versions | to_entries[] | select(.value.client) | .key] | last // ""' <<<"${caps}")
    [[ "${V}" == "${newest}" ]] || return 0
    if ! jq -e --arg v "${V}" '.versions[$v].client.reconnect == true' <<<"${caps}" >/dev/null; then
        log "rotation: the station does not declare client.reconnect: certificate rotation and security events not tested"
        return 0
    fi
    if ! jq -e --arg v "${V}" '(.versions[$v].client.securityProfiles // .versions[$v].features.securityProfiles // []) | index(2)' <<<"${caps}" >/dev/null; then
        log "rotation: the station has no security profile 2: not tested"
        return 0
    fi
    local dir="${WORK}/tls/${VDIR}" sta="rotsta-${RUN_ID}" port out pid
    if [[ ! -d "${dir}" ]]; then
        { make_pki "${dir}/rsa" rsa "${STATION}" "tls-${RUN_ID}" localhost 127.0.0.1 host.docker.internal \
            && make_pki "${dir}/ec" ec "${STATION}" "tls-${RUN_ID}" localhost 127.0.0.1 host.docker.internal; } || { fail "rotation: cannot generate the TLS material"; return 0; }
    fi
    out="${WORK}/rotation-${VDIR}.jsonl"
    port=0
    python3 "${ROOT}/scripts/ws-probe.py" tls-csms --port "${port}" --version "${V}" \
        --subprotocol "$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')" \
        --phase "initial:${dir}/rsa/server:ok" --phase "expired:${dir}/rsa/expired:refused" \
        --phase "untrusted:${dir}/rsa/rogue-server:refused" --phase "tls11:${dir}/rsa/server:refused:tls11" \
        --phase "rotated:${dir}/rsa/rotated:ok" --phase "rollover:${dir}/rsa/rollover:ok" >"${out}" 2>&1 & pid=$!
    port=$(probe_port "${out}" "${pid}")
    start "${sta}" "${ADAPTER}" -v "${WORK}/tls:/tls:ro" --add-host host.docker.internal:host-gateway -- client run --version "${V}" \
        --url "wss://host.docker.internal:${port}/ocpp" --security-profile 2 --tls-dir "/tls/${VDIR}/rsa/station-rollover" --reconnect
    wait "${pid}"
    stop_container "${sta}"
    probe_verdicts "${VDIR}.rotation.station" "rotation (station):" < <(grep '"check"' "${out}")
}

# server_certificates <profile>: the station verifies the path of the server
# certificate and its validity period (RFC 5280 §6), each on a server of its
# own: from an intermediate CA, sent with the intermediate (accepted) and
# without it (no path to the trusted CA), expired, not yet valid. A server
# that does not start with an expired or not yet valid certificate refuses
# it as well.
server_certificates() {
    local p="$1" srv="tls-${RUN_ID}" url="wss://tls-${RUN_ID}:9000/ocpp" tls="/tls/${VDIR}/rsa" d want what
    for d in chain chain-leaf expired not-yet-valid; do
        case "${d}" in
            chain) want=ok; what="a server certificate from an intermediate CA, sent with the intermediate" ;;
            chain-leaf) want=connect-failed; what="a server certificate from an intermediate CA, sent without it" ;;
            expired) want=connect-failed; what="an expired server certificate" ;;
            not-yet-valid) want=connect-failed; what="a server certificate not yet valid" ;;
        esac
        start "${srv}" "${ADAPTER}" -v "${WORK}/tls:/tls:ro" -- \
            server --version "${V}" --security-profile "${p}" --tls-dir "${tls}/${d}"
        if wait_ready "${srv}" 2>/dev/null; then
            tls_client "${want}" "profile ${p}: ${what}" --url "${url}" --security-profile "${p}" --tls-dir "${tls}/station"
        elif [[ "${want}" == connect-failed && "${d}" != chain-leaf ]]; then
            ok "profile ${p}: ${what}: the server does not start with it"
        else
            fail "profile ${p}: ${what}: the server did not become ready"
        fi
        stop_container "${srv}"
    done
}

# The handshake response of the server to a request that offers
# permessage-deflate, read with bash inside the server's own container. With
# BASE_PROFILE 1 the request has the station's Basic credentials.
offer_deflate() {  # offer_deflate <server container>
    local auth=""
    if [[ "${BASE_PROFILE}" == 1 ]]; then
        auth="Authorization: Basic $(jq -j --arg s "${STATION}" '.stations[] | select(.id == $s) | "\($s):\(.password)"' "${FIXTURE}" | base64 | tr -d '\n')\r\n"
    fi
    docker exec "$1" bash -c 'exec 3<>/dev/tcp/127.0.0.1/9000 || exit 1
        printf "GET /ocpp/%s HTTP/1.1\r\nHost: localhost:9000\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: %s\r\n%bSec-WebSocket-Extensions: permessage-deflate; client_max_window_bits\r\n\r\n" "$1" "$2" "$3" >&3
        timeout 2 cat <&3; exit 0' _ "${STATION}" "$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')" "${auth}" 2>/dev/null | tr -d '\r'
}

compression_checks() {
    has_role server || return 0
    local srv="cmp-${RUN_ID}" sta="cmpsta-${RUN_ID}" url problems doc code
    url="ws://cmp-${RUN_ID}:9000/ocpp"
    start "${srv}" "${ADAPTER}" -- server --version "${V}"
    if ! wait_ready "${srv}"; then fail "compression: the server did not become ready"; stop_container "${srv}"; return 0; fi
    if ! has_feature compression; then
        doc=$(run_client "${STA_ADAPTER}" Heartbeat --version "${V}" --url "${url}" --compression); code=$?
        if [[ "${code}" == 5 ]]; then
            ok "compression not declared: client --compression exits 5"
        elif [[ "${code}" == 0 ]] && ! events "${srv}" | jq -e 'select(.event == "connection-opened" and .compression == true)' >/dev/null 2>&1; then
            ok "compression not declared: client --compression connects, not negotiated"
        else
            fail "compression not declared: client --compression: exit ${code}, ${doc}"
        fi
        stop_container "${srv}"; return 0
    fi
    # The CSMS accepts permessage-deflate whenever it is offered.
    if grep -qi '^sec-websocket-extensions:.*permessage-deflate' < <(offer_deflate "${srv}")
    then ok "compression: the CSMS accepts permessage-deflate"; else fail "compression: the CSMS does not accept permessage-deflate: $(offer_deflate "${srv}" | head -12 | tr '\n' '|')"; fi
    stop_container "${srv}"

    # Without --compression the station does not offer it.
    start "${srv}" "${ADAPTER}" -- server --version "${V}"
    wait_ready "${srv}" || { fail "compression: the server did not become ready"; stop_container "${srv}"; return 0; }
    start "${sta}" "${STA_ADAPTER}" -- client run --version "${V}" --url "${url}"
    if wait_ready "${sta}" && wait_event "${sta}" '.event == "connection-opened" and .compression == false' >/dev/null \
        && wait_event "${srv}" '.event == "connection-opened" and .compression != true' >/dev/null
    then ok "compression: not offered without --compression"; else fail "compression: without --compression: $(events "${sta}" | sed -n 1p) $(events "${srv}" | jq -c 'select(.event == "connection-opened")')"; fi
    stop_container "${sta}"; stop_container "${srv}"

    # With --compression: offered, negotiated, and every message is read.
    start "${srv}" "${ADAPTER}" -- server --version "${V}"
    wait_ready "${srv}" || { fail "compression: the server did not become ready"; stop_container "${srv}"; return 0; }
    start "${sta}" "${STA_ADAPTER}" -- client run --version "${V}" --url "${url}" --compression
    if wait_ready "${sta}"; then
        problems=$(session_problems "${srv}" "${sta}" | tr '\n' ' ')
        events "${sta}" | jq -e 'select(.event == "connection-opened") | .compression == false' >/dev/null 2>&1 \
            && problems+="the station reports compression false; "
        events "${srv}" | jq -e 'select(.event == "connection-opened") | .compression == false' >/dev/null 2>&1 \
            && problems+="the CSMS reports compression false; "
    else
        problems="client run --compression did not connect"
    fi
    verdict "${VDIR}.compression" "compression: client run --compression, CALLs from both ends" "${problems}"
    stop_container "${sta}"; stop_container "${srv}"
}

# ---- WebSocket edges (contract 0.9): ping/pong, fragmentation, masking,
# permessage-deflate negotiation and the 128 KiB message, with raw frames
# from scripts/ws-probe.py on the host ----

# probe_port <probe output> <probe pid>: the port the probe listens on
# (started with --port 0, it binds a free one and reports it); 0 if it did
# not start, with its output logged.
probe_port() {
    local i p
    for i in $(seq 1 100); do
        p=$(jq -r 'select(.event == "listening") | .port' "$1" 2>/dev/null | sed -n 1p)
        [[ -n "${p}" ]] && { echo "${p}"; return 0; }
        kill -0 "$2" 2>/dev/null || break
        sleep 0.1
    done
    log "the probe did not start: $(head -c 400 "$1" | tr '\n' ' ')"
    echo 0
}

# probe_verdicts <id prefix> <label prefix>: the probe's JSON lines on stdin
# as checks; "ok": null is recorded, not judged.
probe_verdicts() {
    local line check okv detail n=0
    while IFS= read -r line; do
        check=$(jq -r '.check // empty' <<<"${line}" 2>/dev/null) || continue
        [[ -z "${check}" ]] && continue
        okv=$(jq -r '.ok' <<<"${line}"); detail=$(jq -r '.detail' <<<"${line}")
        n=$((n + 1))
        case "${okv}" in
            # Through verdict: a listed known bug that passes is stale.
            true) verdict "$1.${check}" "$2 ${check}${detail:+ (${detail})}" "" ;;
            false) verdict "$1.${check}" "$2 ${check}" "${detail:-failed}" ;;
            *) log "${CHECK_PREFIX}recorded: $2 ${check}: ${detail}" ;;
        esac
    done
    [[ "${n}" -gt 0 ]] || fail "$2: the probe reported nothing"
}

ws_checks() {
    local srv="wsp-${RUN_ID}" sta="wspsta-${RUN_ID}" sub port flags=() mode cflags pid out
    sub=$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')
    jq -e --arg v "${V}" '.versions[$v].features.largeMessages == false' <<<"${caps}" >/dev/null 2>&1 || flags+=(--large-messages)
    if has_role server; then
        local auth=() checks="ping,size"
        has_feature compression && checks+=",compression"
        [[ "${BASE_PROFILE}" == 1 ]] && auth=(--user "${STATION}" --password "$(jq -r --arg s "${STATION}" '.stations[] | select(.id == $s) | .password' "${FIXTURE}")")
        start "${srv}" "${ADAPTER}" -p 127.0.0.1::9000 -- server --version "${V}"
        if wait_ready "${srv}"; then
            port=$(docker port "${srv}" 9000/tcp | sed -n '1s/.*://p')
            probe_verdicts "${VDIR}.ws.csms" "websocket (CSMS):" < <(python3 "${ROOT}/scripts/ws-probe.py" csms \
                --url "ws://127.0.0.1:${port}/ocpp/${STATION}" --subprotocol "${sub}" --boot "$(jq -c '.samples.boot.payload' "${FIXTURE}")" \
                --checks "${checks}" ${auth[@]+"${auth[@]}"} ${flags[@]+"${flags[@]}"})
        else
            fail "websocket (CSMS): the server did not become ready"
        fi
        stop_container "${srv}"
    fi
    has_role client || return 0
    for mode in ping ext-unoffered ext-unknown no-context-takeover; do
        cflags=()
        case "${mode}" in
            ext-unknown|no-context-takeover) has_feature compression || continue; cflags=(--compression) ;;
        esac
        port=0; out="${WORK}/ws-probe-${VDIR}-${mode}.jsonl"
        python3 "${ROOT}/scripts/ws-probe.py" station --port "${port}" --subprotocol "${sub}" --mode "${mode}" --accept-timeout 30 \
            ${flags[@]+"${flags[@]}"} >"${out}" 2>&1 & pid=$!
        port=$(probe_port "${out}" "${pid}")
        if [[ "${mode}" == ping || "${mode}" == no-context-takeover ]]; then
            start "${sta}" "${ADAPTER}" --add-host host.docker.internal:host-gateway -- client run --version "${V}" \
                --url "ws://host.docker.internal:${port}/ocpp" ${cflags[@]+"${cflags[@]}"}
            wait "${pid}"
            stop_container "${sta}"
        else
            run_client "${ADAPTER}" --add-host host.docker.internal:host-gateway -- Heartbeat --version "${V}" \
                --connect-timeout-ms 5000 --url "ws://host.docker.internal:${port}/ocpp" ${cflags[@]+"${cflags[@]}"} >/dev/null 2>&1
            wait "${pid}"
        fi
        probe_verdicts "${VDIR}.ws.station" "websocket (station, ${mode}):" < "${out}"
    done
}

# ---- CALL ordering and timeouts (contract 0.9), against the scripted
# responder of scripts/ws-probe.py. The adapter sends DataTransfer CALLs
# through `call`; their messageId tells the probe how to answer. ----

# dt_call <container> <step> <timeout ms> [call flags...]: a DataTransfer
# CALL of the step; prints its result document.
dt_call() {
    local c="$1" step="$2" ms="$3"; shift 3
    docker exec "${c}" ocpp-interop call "$@" DataTransfer --timeout-ms "${ms}" \
        --payload "$(jq -cn --arg m "${step}" '{vendorId: "OTFabric", messageId: $m}')" 2>/dev/null
}

# settle_call <role> <ms_now at the CALL>: a role that declares
# callTimeoutSeconds (its upstream gives up a CALL only after its own fixed
# timeout, contract 0.9) sends no next CALL before; wait until then.
settle_call() {
    local s
    s=$(jq -r --arg v "${V}" --arg r "$1" '.versions[$v][$r].callTimeoutSeconds // 0' <<<"${caps}" 2>/dev/null)
    [[ "${s:-0}" -gt 0 ]] || return 0
    local left=$(( $2 + s * 1000 + 500 - $(ms_now) ))
    [[ "${left}" -gt 0 ]] && sleep "$(awk -v m="${left}" 'BEGIN { printf "%.1f", m / 1000 }')"
    return 0
}

# answered <doc> <step>: the result is the probe's answer to this step.
answered() { jq -e --arg d "$2-answer" '.ok == true and .response.data == $d' <<<"$1" >/dev/null 2>&1; }

# ordering_steps <role label> <container> <probe output> [call flags...]
ordering_steps() {
    local label="$1" c="$2" a b; shift 3
    local f="${WORK}/ordering-$$"
    # Two CALLs at once: the first is held 2 s; each gets its own answer.
    dt_call "${c}" hold-1 10000 "$@" > "${f}.a" & local pa=$!
    sleep 0.3
    dt_call "${c}" now-1 10000 "$@" > "${f}.b" & local pb=$!
    wait "${pa}" "${pb}"; a=$(cat "${f}.a"); b=$(cat "${f}.b"); rm -f "${f}.a" "${f}.b"
    if answered "${a}" hold-1 && answered "${b}" now-1; then ok "${label}: two CALLs at once, each with its own answer"
    else verdict "${VDIR}.ordering.${label// /-}.concurrent" "${label}: two CALLs at once, each with its own answer" "held: ${a:0:200}; second: ${b:0:200}"; fi
    # A CALL never answered times out; the next CALL is sent and answered.
    local role=server t0; [[ "${label}" == station ]] && role=client
    t0=$(ms_now); a=$(dt_call "${c}" never-1 2000 "$@")
    settle_call "${role}" "${t0}"
    b=$(dt_call "${c}" now-2 5000 "$@")
    if jq -e '.error.code == "timeout"' <<<"${a}" >/dev/null 2>&1 && answered "${b}" now-2; then ok "${label}: after a timeout the next CALL is sent and answered"
    else verdict "${VDIR}.ordering.${label// /-}.after-timeout" "${label}: after a timeout the next CALL is sent and answered" "unanswered: ${a:0:200}; next: ${b:0:200}"; fi
    # A late answer (after the timeout) does not answer the next CALL.
    a=$(dt_call "${c}" late-1 2000 "$@")
    sleep 3
    b=$(dt_call "${c}" now-3 5000 "$@")
    if jq -e '.error.code == "timeout"' <<<"${a}" >/dev/null 2>&1 && answered "${b}" now-3; then ok "${label}: a late answer is not taken for the next CALL's"
    else verdict "${VDIR}.ordering.${label// /-}.late-answer" "${label}: a late answer is not taken for the next CALL's" "late: ${a:0:200}; next: ${b:0:200}"; fi
    # A CALLRESULT for an id never sent is ignored.
    a=$(dt_call "${c}" unknown-1 5000 "$@")
    if answered "${a}" unknown-1; then ok "${label}: a CALLRESULT for an id never sent is ignored"
    else verdict "${VDIR}.ordering.${label// /-}.unknown-id" "${label}: a CALLRESULT for an id never sent is ignored" "${a:0:200}"; fi
    # Crossing CALLs: the probe answers only once the adapter answered its CALL.
    a=$(dt_call "${c}" cross-1 10000 "$@")
    if jq -e '.ok == true and .response.data == "cross-answer"' <<<"${a}" >/dev/null 2>&1; then ok "${label}: crossing CALLs, both answered"
    else verdict "${VDIR}.ordering.${label// /-}.crossing-result" "${label}: crossing CALLs, both answered" "${a:0:200}"; fi
    dt_call "${c}" "done" 10000 "$@" >/dev/null
}

# wait_line <file> <jq filter>: wait (up to 60 s) for a JSON line in the file.
wait_line() {
    local i
    for i in $(seq 1 300); do jq -e "$2" "$1" >/dev/null 2>&1 && return 0; sleep 0.2; done
    return 1
}

ordering_checks() {
    local srv="ord-${RUN_ID}" sta="ordsta-${RUN_ID}" port out pid auth=()
    if has_role server && jq -e --arg v "${V}" '.versions[$v].server.sends | index("DataTransfer")' <<<"${caps}" >/dev/null 2>&1; then
        out="${WORK}/ordering-${VDIR}-csms.jsonl"
        [[ "${BASE_PROFILE}" == 1 ]] && auth=(--user "${STATION}" --password "$(jq -r --arg s "${STATION}" '.stations[] | select(.id == $s) | .password' "${FIXTURE}")")
        start "${srv}" "${ADAPTER}" -p 127.0.0.1::9000 -- server --version "${V}"
        if wait_ready "${srv}"; then
            port=$(docker port "${srv}" 9000/tcp | sed -n '1s/.*://p')
            python3 "${ROOT}/scripts/ws-probe.py" csms --url "ws://127.0.0.1:${port}/ocpp/${STATION}" \
                --subprotocol "$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')" \
                --boot "$(jq -c '.samples.boot.payload' "${FIXTURE}")" --checks ordering --version "${V}" ${auth[@]+"${auth[@]}"} >"${out}" 2>&1 & pid=$!
            if wait_line "${out}" 'select(.event == "connected")'; then
                ordering_steps "csms" "${srv}" "${out}" --station "${STATION}"
            else
                fail "ordering (CSMS): the probe did not connect: $(head -c 300 "${out}")"
            fi
            wait "${pid}"
            probe_verdicts "${VDIR}.ordering.csms" "ordering (CSMS):" < <(grep '"check"' "${out}")
        else
            fail "ordering (CSMS): the server did not become ready"
        fi
        stop_container "${srv}"
    fi
    if has_role client && jq -e --arg v "${V}" '.versions[$v].client.sends | index("DataTransfer")' <<<"${caps}" >/dev/null 2>&1; then
        out="${WORK}/ordering-${VDIR}-station.jsonl"
        port=0
        python3 "${ROOT}/scripts/ws-probe.py" station --port "${port}" --mode ordering --version "${V}" --accept-timeout 30 \
            --subprotocol "$(jq -rn --arg v "${V}" '{"1.6": "ocpp1.6", "2.0.1": "ocpp2.0.1", "2.1": "ocpp2.1"}[$v]')" >"${out}" 2>&1 & pid=$!
        port=$(probe_port "${out}" "${pid}")
        start "${sta}" "${ADAPTER}" --add-host host.docker.internal:host-gateway -- client run --version "${V}" \
            --url "ws://host.docker.internal:${port}/ocpp"
        if wait_ready "${sta}" && wait_line "${out}" 'select(.event == "connected")'; then
            ordering_steps "station" "${sta}" "${out}"
        else
            fail "ordering (station): client run did not connect to the probe"
            kill "${pid}" 2>/dev/null
        fi
        wait "${pid}"
        probe_verdicts "${VDIR}.ordering.station" "ordering (station):" < <(grep '"check"' "${out}")
        stop_container "${sta}"
    fi
}

# ---- local-controller (contract 0.8): station -> controller -> CSMS ----
lc_checks() {
    has_lc "${V}" || return 0
    local srv="lc-csms-${RUN_ID}" rel="lc-${RUN_ID}" sta="lc-station-${RUN_ID}" problems="" doc
    start "${srv}" "${SRV_ADAPTER}" -- server --version "${V}"
    wait_ready "${srv}" || { fail "local-controller: the server did not become ready"; stop_container "${srv}"; return 0; }
    start "${rel}" "${ADAPTER}" -- local-controller --version "${V}" --upstream "ws://${srv}:9000/ocpp"
    wait_ready "${rel}" || { fail "local-controller did not become ready"; stop_container "${rel}"; stop_container "${srv}"; return 0; }
    start "${sta}" "${STA_ADAPTER}" -- client run --version "${V}" --url "ws://${rel}:9000/ocpp"
    if wait_ready "${sta}"; then
        doc=$(docker exec "${sta}" ocpp-interop call Heartbeat --timeout-ms 5000 2>/dev/null)
        jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || problems+="Heartbeat through the controller: ${doc:0:200}; "
        doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" --timeout-ms 5000 2>/dev/null)
        jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || problems+="Reset from the CSMS through the controller: ${doc:0:200}; "
        wait_event "${srv}" '.event == "connection-opened" and .station == $s' --arg s "${STATION}" >/dev/null \
            || problems+="the CSMS reported no connection-opened for the station; "
        wait_event "${rel}" '.event == "relayed" and .station == $s and .direction == "northbound" and .messageType == "CALL" and .action == "Heartbeat"' \
            --arg s "${STATION}" >/dev/null || problems+="no relayed northbound Heartbeat; "
        wait_event "${rel}" '.event == "relayed" and .station == $s and .direction == "southbound" and .messageType == "CALL" and .action == "Reset"' \
            --arg s "${STATION}" >/dev/null || problems+="no relayed southbound Reset; "
        docker stop -t 15 "${sta}" >/dev/null 2>&1
        wait_event "${srv}" '.event == "connection-closed" and .station == $s' --arg s "${STATION}" >/dev/null \
            || problems+="the station closed, but the CSMS reported no connection-closed; "
    else
        problems+="client run through the controller did not connect; "
    fi
    grep -q . < <(events "${rel}" | grep -v '^{') && problems+="local-controller stdout has lines that are not JSON; "
    verdict "${VDIR}.local-controller" "local-controller: CALLs from both ends relayed, the close propagated" "${problems}"
    stop_container "${sta}"; stop_container "${rel}"; stop_container "${srv}"
}

# lc_tls_checks: security profiles 2 (RSA, Basic authentication passed
# through) and 3 (ECDSA; the controller presents the station's certificate
# upstream) on both legs, where the controller declares them.
lc_tls_checks() {
    has_lc "${V}" || return 0
    local srv="lc-csms-${RUN_ID}" rel="lc-${RUN_ID}" sta="lc-station-${RUN_ID}" dir="${WORK}/lctls/${VDIR}" p type t problems doc
    { make_pki "${dir}/rsa" rsa "${STATION}" "${srv}" "${rel}" \
        && make_pki "${dir}/ec" ec "${STATION}" "${srv}" "${rel}"; } || { fail "local-controller: cannot generate the TLS material"; return 0; }
    for p in 2 3; do
        jq -e --arg v "${V}" --argjson p "${p}" '.versions[$v].localController.securityProfiles // [] | index($p) != null' \
            <<<"${caps}" >/dev/null 2>&1 || continue
        type=rsa; [[ "${p}" == 3 ]] && type=ec
        t="/lctls/${VDIR}/${type}"; problems=""
        start "${srv}" "${SRV_ADAPTER}" -v "${WORK}/lctls:/lctls:ro" -- server --version "${V}" --security-profile "${p}" --tls-dir "${t}/server"
        wait_ready "${srv}" || { fail "local-controller profile ${p}: the server did not become ready"; stop_container "${srv}"; continue; }
        start "${rel}" "${ADAPTER}" -v "${WORK}/lctls:/lctls:ro" -- local-controller --version "${V}" --security-profile "${p}" \
            --tls-dir "${t}/server" --upstream "wss://${srv}:9000/ocpp" --upstream-tls-dir "${t}/station"
        wait_ready "${rel}" || { fail "local-controller profile ${p} did not become ready"; stop_container "${rel}"; stop_container "${srv}"; continue; }
        start "${sta}" "${STA_ADAPTER}" -v "${WORK}/lctls:/lctls:ro" -- client run --version "${V}" --url "wss://${rel}:9000/ocpp" \
            --security-profile "${p}" --tls-dir "${t}/station"
        if wait_ready "${sta}"; then
            doc=$(docker exec "${sta}" ocpp-interop call Heartbeat --timeout-ms 5000 2>/dev/null)
            jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || problems+="Heartbeat: ${doc:0:200}; "
            doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" --timeout-ms 5000 2>/dev/null)
            jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || problems+="Reset from the CSMS: ${doc:0:200}; "
        else
            problems+="client run did not connect to the controller: $(events "${sta}" | jq -r 'select(.event == "connection-failed") | .detail' 2>/dev/null | sed -n 1p); "
        fi
        verdict "${VDIR}.local-controller.profile${p}" "local-controller, security profile ${p} on both legs" "${problems}"
        stop_container "${sta}"; stop_container "${rel}"; stop_container "${srv}"
    done
}

for v in ${DECLARED}; do
    use_version "${v}"
    set_base_profile "${v}"
    # The station of the transport checks: the image itself, or the client of
    # ${PEER} for an adapter without a client role.
    STA_ADAPTER="${ADAPTER}"
    has_role client || STA_ADAPTER="${PEER}"
    SRV_ADAPTER="${ADAPTER}"
    has_role server || SRV_ADAPTER="${PEER}"
    log "OCPP ${V}"; CHECK_PREFIX="[${V}] "
    version_checks
    tls_checks
    compression_checks
    ws_checks
    ordering_checks
    offline_checks
    error_checks
    auth_checks
    handshake_checks
    rotation_checks
    lc_checks
    lc_tls_checks
done

finish
