#!/usr/bin/env bash
# Shared helpers for the self-test scripts. Source, do not execute.
#
# Servers and stations run as containers on a private Docker network and reach
# each other by container name, so no host port is published and parallel runs
# do not collide.

REGISTRY="${REGISTRY:-ghcr.io/otfabric}"
VERSION="${VERSION:-dev}"
RUN_ID="${RUN_ID:-$$}"
NETWORK="ocpp-interop-${RUN_ID}"
READY_FILE="/run/ocpp-interop/ready"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-60}"

PASS=0
FAIL=0
KNOWN=0
SKIPPED=0

log()  { echo "[$(basename "$0" .sh)] $*" >&2; }
ok()   { PASS=$((PASS + 1)); [[ -n "${VERBOSE:-}" ]] && log "ok: ${CHECK_PREFIX:-}$*"; return 0; }
fail() { FAIL=$((FAIL + 1)); log "FAIL: ${CHECK_PREFIX:-}$*"; return 0; }

# image_of <adapter>: ADAPTER_IMAGE_<adapter> names an image outside the release
# set, which this repository's scripts know nothing about.
image_of() {
    local override="ADAPTER_IMAGE_$1"
    if [[ -n "${!override:-}" ]]; then echo "${!override}"; else echo "${REGISTRY}/ocpp-interop-$1:${VERSION}"; fi
}

require_tools() {
    local t
    for t in docker jq; do
        command -v "$t" >/dev/null || { log "missing required tool: $t"; exit 2; }
    done
}

network_up() { docker network create "${NETWORK}" >/dev/null; }

cleanup() {
    docker ps -aq --filter "label=ocpp-interop.run=${RUN_ID}" | xargs -r docker rm -f >/dev/null 2>&1
    docker network rm "${NETWORK}" >/dev/null 2>&1
    return 0
}

# BASE_PROFILE: the security profile of the servers and stations whose
# command sets none. 0 (no authentication) unless the station of the pairing
# does not declare profile 0 in its client role (contract 0.7,
# client.securityProfiles): its pairings then run with HTTP Basic
# authentication, profile 1, at both ends.
BASE_PROFILE=0

# base_profile_args <command and args...>: the flag that sets BASE_PROFILE,
# for a server or client command that sets no profile of its own.
base_profile_args() {
    [[ "${BASE_PROFILE}" == 0 ]] && return 0
    [[ "$1" == server || "$1" == client ]] || return 0
    [[ " $* " == *" --security-profile "* ]] && return 0
    echo "--security-profile ${BASE_PROFILE}"
}

# start <name> <adapter> [docker run options --] <command and args...>
# Starts a detached container on the test network.
start() {
    local name="$1" adapter="$2"; shift 2
    local opts=() base
    if [[ " $* " == *" -- "* ]]; then
        while [[ "$1" != "--" ]]; do opts+=("$1"); shift; done
        shift
    fi
    base=$(base_profile_args "$@")
    docker rm -f "${name}" >/dev/null 2>&1
    # shellcheck disable=SC2086 # base is empty or one flag and its value
    docker run -d --name "${name}" --network "${NETWORK}" --label "ocpp-interop.run=${RUN_ID}" \
        ${opts[@]+"${opts[@]}"} "$(image_of "${adapter}")" "$@" ${base} >/dev/null
}

# wait_ready <container>: the ready file exists only once the server listens,
# or the station's connection is open. No fixed delays.
wait_ready() {
    local name="$1" waited=0 state
    while true; do
        state=$(docker inspect --format '{{.State.Status}}' "${name}" 2>/dev/null || echo absent)
        if [[ "${state}" != "running" ]]; then
            log "${name} is ${state}"; docker logs --tail 20 "${name}" >&2 2>&1; return 1
        fi
        docker exec "${name}" test -f "${READY_FILE}" 2>/dev/null && return 0
        if (( waited >= WAIT_TIMEOUT * 5 )); then
            log "${name} not ready after ${WAIT_TIMEOUT}s"; docker logs --tail 20 "${name}" >&2; return 1
        fi
        sleep 0.2; waited=$((waited + 1))
    done
}

stop_container() { docker rm -f "$1" >/dev/null 2>&1; return 0; }

# The scripts run with pipefail. A reader that stops early (head -1) makes
# the writer die of SIGPIPE when it is still writing, and pipefail then
# fails the whole pipeline although the reader got its line: take the first
# line with sed -n 1p, which reads to the end.

# events <container>: the JSON Lines a container wrote to stdout.
events() { docker logs "$1" 2>/dev/null; }

# wait_event <container> <jq condition> [args for jq...]: prints the first
# event that satisfies the condition, waiting up to 5 s for it.
wait_event() {
    local name="$1" condition="$2"; shift 2
    local i found
    for i in $(seq 1 50); do
        found=$(events "${name}" | jq -c "$@" "select(${condition})" 2>/dev/null | sed -n 1p)
        [[ -n "${found}" ]] && { echo "${found}"; return 0; }
        (( i < 50 )) && sleep 0.1
    done
    return 1
}

# exited <container>: waits (up to 5 s) until the stopped event, the last
# line an adapter writes, has reached the container's log. Docker can report
# a container as exited before its log copier has written the last lines, so
# reading the log right after the exit may miss them.
exited() { wait_event "$1" '.event == "stopped"' >/dev/null || true; }

# run_client <adapter> [docker run options --] <client args...>: prints the
# result document of a one-shot client and returns the adapter's exit code.
run_client() {
    local adapter="$1"; shift
    local opts=()
    if [[ " $* " == *" -- "* ]]; then
        while [[ "$1" != "--" ]]; do opts+=("$1"); shift; done
        shift
    fi
    local base
    base=$(base_profile_args client "$@")
    # shellcheck disable=SC2086 # base is empty or one flag and its value
    docker run --rm --network "${NETWORK}" --label "ocpp-interop.run=${RUN_ID}" \
        ${opts[@]+"${opts[@]}"} "$(image_of "${adapter}")" client "$@" ${base} 2>/dev/null
}

# JSON helpers for jq, shared by the tests:
#   norm   date-times without trailing zeros in the fraction of a second, so
#          that 10:00:00.000Z equals 10:00:00Z and 10:00:00.500Z equals
#          10:00:00.5Z (CONTAINER_CONTRACT.md: an adapter may write
#          milliseconds); +00:00 is written Z
#   within(want; got)  every field of want is in got with an equal value
#          (numbers compare by value); "${now}" in want stands for any RFC 3339
#          UTC date-time. Arrays must have the same length.
# shellcheck disable=SC2016,SC2034
JQ_LIB='
def isdate: type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$");
def norm: if isdate then sub("\\+00:00$"; "Z") | sub("(?<f>\\.[0-9]*[1-9])0+(?=Z$)"; "\(.f)") | sub("\\.0+(?=Z$)"; "") else . end;
def within($want; $got):
  if ($want | type) == "object" then
    ($got | type) == "object" and ([$want | to_entries[] | . as $e | ($got | has($e.key)) and within($e.value; $got[$e.key])] | all)
  elif ($want | type) == "array" then
    ($got | type) == "array" and ($want | length) == ($got | length)
    and ([range(0; $want | length) as $i | within($want[$i]; $got[$i])] | all)
  elif $want == "${now}" then ($got | isdate)
  elif ($want | type) == "string" then ($got | type) == "string" and ($want | norm) == ($got | norm)
  else $want == $got end;
'

# ---- transport security: a throwaway PKI, generated at test time ----
# Nothing of it is committed or baked into an image (REQUIREMENTS.md R7.3).

# new_key <file> <rsa|ec>: an unencrypted PKCS #8 PEM key, RSA 2048 or ECDSA P-256.
new_key() {
    if [[ "$2" == ec ]]; then
        openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$1" 2>/dev/null
    else
        openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$1" 2>/dev/null
    fi
}

# new_ca <dir> <rsa|ec> <name>: <dir>/ca.key and the self-signed <dir>/ca.crt.
new_ca() {
    local dir="$1"
    mkdir -p "${dir}"
    new_key "${dir}/ca.key" "$2" || return 1
    cat > "${dir}/ca.cnf" <<CNF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ca
[dn]
CN = $3
[ca]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
CNF
    openssl req -x509 -new -key "${dir}/ca.key" -config "${dir}/ca.cnf" -days 2 -sha256 -out "${dir}/ca.crt" 2>/dev/null
}

# new_intermediate <ca dir> <dir> <rsa|ec> <name>: <dir>/ca.key and
# <dir>/ca.crt, an intermediate CA (path length 0) signed by the CA of <ca dir>.
new_intermediate() {
    local ca="$1" dir="$2"
    mkdir -p "${dir}"
    new_key "${dir}/ca.key" "$3" || return 1
    openssl req -new -key "${dir}/ca.key" -subj "/CN=$4" -out "${dir}/ca.csr" 2>/dev/null || return 1
    printf '%s\n' "basicConstraints = critical, CA:TRUE, pathlen:0" "keyUsage = critical, keyCertSign, cRLSign" \
        "subjectKeyIdentifier = hash" "authorityKeyIdentifier = keyid" > "${dir}/ca.ext"
    openssl x509 -req -in "${dir}/ca.csr" -CA "${ca}/ca.crt" -CAkey "${ca}/ca.key" -CAcreateserial \
        -days 2 -sha256 -extfile "${dir}/ca.ext" -out "${dir}/ca.crt" 2>/dev/null || return 1
    rm -f "${dir}/ca.csr" "${dir}/ca.ext"
}

# new_leaf <ca dir> <out prefix> <rsa|ec> <server|client> <common name> [<subject alternative names>...]
# writes <out prefix>.crt and <out prefix>.key, signed by the CA of <ca dir>.
# With LEAF_START and LEAF_END (YYYYMMDDHHMMSSZ) set, the certificate is
# valid in that period only (openssl ca: openssl x509 sets no start date
# before OpenSSL 3.4).
new_leaf() {
    local ca="$1" out="$2" type="$3" role="$4" cn="$5"; shift 5
    local usage="digitalSignature" san="" name
    [[ "${type}" == rsa ]] && usage="digitalSignature, keyEncipherment"
    for name in "$@"; do
        if [[ "${name}" =~ ^[0-9.]+$ ]]; then san="${san:+${san}, }IP:${name}"; else san="${san:+${san}, }DNS:${name}"; fi
    done
    new_key "${out}.key" "${type}" || return 1
    openssl req -new -key "${out}.key" -subj "/CN=${cn}" -out "${out}.csr" 2>/dev/null || return 1
    {
        echo "basicConstraints = critical, CA:FALSE"
        echo "keyUsage = critical, ${usage}"
        echo "extendedKeyUsage = $([[ "${role}" == server ]] && echo serverAuth || echo clientAuth)"
        echo "subjectKeyIdentifier = hash"
        echo "authorityKeyIdentifier = keyid"
        [[ -n "${san}" ]] && echo "subjectAltName = ${san}"
    } > "${out}.ext"
    local status=0
    if [[ -n "${LEAF_START:-}" ]]; then
        mkdir -p "${out}.db"; : > "${out}.db/index.txt"; echo 1000 > "${out}.db/serial"
        printf '%s\n' "[ca]" "default_ca = d" "[d]" "database = ${out}.db/index.txt" "new_certs_dir = ${out}.db" \
            "serial = ${out}.db/serial" "default_md = sha256" "policy = p" "unique_subject = no" "[p]" "commonName = supplied" > "${out}.db/ca.cnf"
        openssl ca -batch -notext -config "${out}.db/ca.cnf" -cert "${ca}/ca.crt" -keyfile "${ca}/ca.key" -in "${out}.csr" \
            -startdate "${LEAF_START}" -enddate "${LEAF_END}" -extfile "${out}.ext" -out "${out}.crt" 2>"${out}.err" || status=$?
        rm -rf "${out}.db"
    else
        openssl x509 -req -in "${out}.csr" -CA "${ca}/ca.crt" -CAkey "${ca}/ca.key" -CAcreateserial \
            -days 2 -sha256 -extfile "${out}.ext" -out "${out}.crt" 2>"${out}.err" || status=$?
    fi
    [[ "${status}" == 0 ]] || { log "openssl: $(cat "${out}.err")"; }
    rm -f "${out}.csr" "${out}.ext" "${out}.err"
    return "${status}"
}

# make_pki <dir> <rsa|ec> <station> <server host names...>: the --tls-dir
# directories of docs/CONTAINER_CONTRACT.md (Transport security), from a CA
# made for this run:
#   server/      server.crt (for every host name given), server.key, ca.crt
#   station/     ca.crt, client.crt and client.key with CN = <station>
#   other-cn/    as station/, with a client certificate for another identity
#   other-ca/    as station/, with a client certificate from another CA
#   untrusted/   ca.crt of another CA (the server's certificate does not
#                verify), and the station's client certificate
#   chain/       as server/, with a certificate from an intermediate CA:
#                server.crt is it, then the intermediate
#   chain-leaf/  as chain/, without the intermediate (no path to ca.crt)
#   expired/     as server/, with a certificate that expired in 2020
#   not-yet-valid/   as server/, with a certificate valid from 2099
#   station-chain/   as station/, with a client certificate from the
#                intermediate CA, then the intermediate
#   station-expired/ as station/, with a client certificate that expired
make_pki() {
    local dir="$1" type="$2" station="$3"; shift 3
    local d
    command -v openssl >/dev/null || { log "missing required tool: openssl"; return 1; }
    mkdir -p "${dir}"
    new_ca "${dir}/.ca" "${type}" "ocpp-interop test CA ${RUN_ID}" || return 1
    new_ca "${dir}/.rogue" "${type}" "ocpp-interop other CA ${RUN_ID}" || return 1
    for d in server station other-cn other-ca untrusted; do mkdir -p "${dir}/${d}"; done
    new_leaf "${dir}/.ca" "${dir}/server/server" "${type}" server "$1" "$@" || return 1
    new_leaf "${dir}/.ca" "${dir}/station/client" "${type}" client "${station}" || return 1
    new_leaf "${dir}/.ca" "${dir}/other-cn/client" "${type}" client "NOT-${station}" || return 1
    new_leaf "${dir}/.rogue" "${dir}/other-ca/client" "${type}" client "${station}" || return 1
    for d in server station other-cn other-ca; do cp "${dir}/.ca/ca.crt" "${dir}/${d}/ca.crt"; done
    cp "${dir}/.rogue/ca.crt" "${dir}/untrusted/ca.crt"
    cp "${dir}/station/client.crt" "${dir}/station/client.key" "${dir}/untrusted/"
    # Certificate paths and validity periods (RFC 5280 §6).
    for d in chain chain-leaf expired not-yet-valid station-chain station-expired; do mkdir -p "${dir}/${d}"; done
    new_intermediate "${dir}/.ca" "${dir}/.mid" "${type}" "ocpp-interop intermediate CA ${RUN_ID}" || return 1
    new_leaf "${dir}/.mid" "${dir}/chain/server" "${type}" server "$1" "$@" || return 1
    cp "${dir}/chain/server.crt" "${dir}/chain/server.key" "${dir}/chain-leaf/"
    cat "${dir}/.mid/ca.crt" >> "${dir}/chain/server.crt"
    LEAF_START=20200101000000Z LEAF_END=20200102000000Z new_leaf "${dir}/.ca" "${dir}/expired/server" "${type}" server "$1" "$@" || return 1
    LEAF_START=20990101000000Z LEAF_END=20991231000000Z new_leaf "${dir}/.ca" "${dir}/not-yet-valid/server" "${type}" server "$1" "$@" || return 1
    new_leaf "${dir}/.mid" "${dir}/station-chain/client" "${type}" client "${station}" || return 1
    cat "${dir}/.mid/ca.crt" >> "${dir}/station-chain/client.crt"
    LEAF_START=20200101000000Z LEAF_END=20200102000000Z new_leaf "${dir}/.ca" "${dir}/station-expired/client" "${type}" client "${station}" || return 1
    for d in chain chain-leaf expired not-yet-valid station-chain station-expired; do cp "${dir}/.ca/ca.crt" "${dir}/${d}/ca.crt"; done
    # Rotation: a renewed leaf (new key, same CA and names), a leaf of a CA
    # the peer does not trust, and a CA rollover (a new root, trusted beside
    # the old one: ca.crt holds both).
    new_ca "${dir}/.next" "${type}" "ocpp-interop next CA ${RUN_ID}" || return 1
    for d in rotated rogue-server rollover station-rollover station-renewed station-next server-rollover; do mkdir -p "${dir}/${d}"; done
    new_leaf "${dir}/.ca" "${dir}/rotated/server" "${type}" server "$1" "$@" || return 1
    new_leaf "${dir}/.rogue" "${dir}/rogue-server/server" "${type}" server "$1" "$@" || return 1
    new_leaf "${dir}/.next" "${dir}/rollover/server" "${type}" server "$1" "$@" || return 1
    new_leaf "${dir}/.ca" "${dir}/station-renewed/client" "${type}" client "${station}" || return 1
    new_leaf "${dir}/.next" "${dir}/station-next/client" "${type}" client "${station}" || return 1
    for d in rotated rogue-server rollover station-renewed station-next; do cp "${dir}/.ca/ca.crt" "${dir}/${d}/ca.crt"; done
    cat "${dir}/.ca/ca.crt" "${dir}/.next/ca.crt" > "${dir}/station-rollover/ca.crt"
    cp "${dir}/station/client.crt" "${dir}/station/client.key" "${dir}/station-rollover/"
    cat "${dir}/.ca/ca.crt" "${dir}/.next/ca.crt" > "${dir}/server-rollover/ca.crt"
    cp "${dir}/server/server.crt" "${dir}/server/server.key" "${dir}/server-rollover/"
    rm -rf "${dir}/.ca" "${dir}/.rogue" "${dir}/.mid" "${dir}/.next"
    # The containers run as uid 10001 and mount the directories read-only.
    chmod -R a+rX "${dir}"
}

finish() {
    echo "" >&2
    local extra=""
    [[ "${KNOWN}" -gt 0 ]] && extra="${extra}, ${KNOWN} known upstream bugs"
    [[ "${SKIPPED}" -gt 0 ]] && extra="${extra}, ${SKIPPED} skipped (capability not declared)"
    log "${PASS} passed, ${FAIL} failed${extra}"
    [[ "${FAIL}" -eq 0 ]]
}
