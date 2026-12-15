#!/usr/bin/env bash
# Reference-stack self-test: every client adapter against every server adapter,
# with CALLs from both ends of the connection.
#
# Usage: interop.sh <adapter> [<adapter> ...]      e.g. interop.sh mobilityhouse chargetime lorenzodonini
#
# For each OCPP version both adapters declare (1.6, 2.0.1, 2.1), and each pairing
# of a station (`client run`, or a one-shot `client <Action>`) and a CSMS
# (`server`), on a private Docker network:
#
#   from-station   every station sample of the fixture is sent by the station
#                  (`docker exec <station> ocpp-interop call ...`); the result
#                  must be the CSMS answer the fixture defines (docs/FIXTURES.md),
#                  and the CSMS must report the CALL it received;
#   from-csms      every CSMS sample is sent by the CSMS to the connected station
#                  (`docker exec <csms> ocpp-interop call --station ...`), with
#                  the station's fixture answer;
#   derived        answers the fixture derives: an unknown id token, unknown
#                  configuration keys (1.6) or device model variables (2.x);
#   send, rpc      OCPP 2.1 SEND samples and CALLRESULTERROR: run only where
#                  both ends declare the features send and callResultError;
#   connectivity   one-shot client, an unknown identity, the close of a session,
#                  reconnection after a close and after a lost connection,
#                  and by a station that re-dials itself (CSMS restart,
#                  network partition);
#   robustness     a second connection under the identity, as the server's
#                  declared policy has it, also half-open; a wrong password
#                  under it does not evict the station;
#                  identities of 48 characters and with "*-_=+|@." (also
#                  as Basic authentication user names);
#   ordering       CALLs crossing: both ends send one at the same moment;
#   size           DataTransfer of 60, 66 and 120 KiB from both ends (16-bit
#                  and 64-bit WebSocket payload lengths);
#   profile 1      Basic authentication: accepted, no credentials, wrong password;
#   tls, compression  a station that stays connected over security profile 2
#                  (TLS with RSA keys, Basic authentication), security profile 3
#                  (mutual TLS with ECDSA keys) or permessage-deflate, with CALLs
#                  from both ends; the CA and the certificates are generated for
#                  the run. They run where both ends declare the profile or
#                  compression;
#   full, enums-<r>  every sample of the full fixture (every optional field
#                  of the OCA schemas, strings at their maximum length) and
#                  of the enums fixtures (together, every value of every
#                  enumeration), each fixture on a session of its own;
#   errors         NotImplemented for an action without an answer (from both
#                  ends, with a copy of the fixture that leaves one action of
#                  each side unanswered: the baseline answers every action), the
#                  fixture's own CALLERROR answers.
#
# When an adapter declares upstream.independentEngine false (OT Fabric's own
# stack, own/), only the pairings with it run: the own stack against the
# references, not the references again.
#
# Every result is a report result (schemas/report.schema.json) with the
# status PASS, FAIL, SKIP_UNSUPPORTED (a capability one side does not declare),
# KNOWN_ISSUE (a failure that tests/known-bugs.tsv explains) or INFRA_ERROR.
# Known bugs that no longer reproduce fail the run.
#
# This tests the reference adapters against each other. It says nothing about
# any library that consumes the images.
#
# Environment: REGISTRY, VERSION (image tag, default dev), VERBOSE=1,
#              ADAPTER_IMAGE_<adapter>: an image outside the release set,
#              REPORT_DIR (keeps every result document and the report),
#              OCPP_VERSIONS (default "1.6 2.0.1 2.1"),
#              INTEROP_PAIRS: run only the pairings whose CSMS and version
#              are listed, as "<server>@<version>" separated by spaces or
#              commas (default: every one). Every adapter is still a station
#              of each pairing. CI runs one shard per CSMS and version and
#              merges the reports (scripts/merge-reports.py).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${SCRIPT_DIR}/lib.sh"

[[ $# -ge 1 ]] || { echo "usage: interop.sh <adapter> [<adapter> ...]" >&2; exit 2; }
ADAPTERS=("$@")
# The OCPP versions to test, in order; OCPP_VERSIONS="2.0.1" limits a run.
read -r -a VERSIONS <<<"${OCPP_VERSIONS:-1.6 2.0.1 2.1}"
INTEROP_PAIRS="${INTEROP_PAIRS:-}"
read -r -a PAIRS <<<"${INTEROP_PAIRS//,/ }"
for pair in ${PAIRS[@]+"${PAIRS[@]}"}; do
    [[ " ${ADAPTERS[*]} " == *" ${pair%@*} "* && " ${VERSIONS[*]} " == *" ${pair#*@} "* ]] \
        || { echo "INTEROP_PAIRS: ${pair} is not <adapter>@<version> of the adapters and versions of this run" >&2; exit 2; }
done
# A shard cannot tell a stale known bug by itself (it may reproduce in another
# shard): it writes what it saw to ${REPORT_DIR}/known-bugs-seen.tsv, and
# scripts/merge-reports.py decides over every shard.
if [[ ${#PAIRS[@]} -gt 0 && -z "${REPORT_DIR:-}" ]]; then
    echo "INTEROP_PAIRS needs REPORT_DIR: scripts/merge-reports.py checks the known bugs of the shards" >&2; exit 2
fi
# selected <server> <version>: the pairings of this CSMS and version run.
selected() { [[ ${#PAIRS[@]} -eq 0 || " ${PAIRS[*]} " == *" $1@$2 "* ]]; }
# Actions that a version sends as a SEND (message type 6), never answered:
# OCPP 2.1 Part 2, 1.54; scripts/validate-fixtures.py SEND_ACTIONS.
SEND_ACTIONS='{"1.6": [], "2.0.1": [], "2.1": ["NotifyPeriodicEventStream"]}'
is_send() { jq -e --arg v "${OCPP}" --arg a "$1" '.[$v] | index($a) != null' <<<"${SEND_ACTIONS}" >/dev/null; }
# The action each end sends in the NotImplemented tests, and that the other
# end's fixture copy leaves unanswered. Not a Core profile action in 1.6:
# Java-OCA-OCPP always registers the Core profile, and fails an unanswered
# Core action with InternalError (docs/CONTAINER_CONTRACT.md).
UNANSWERED='{"1.6": {"station": "DiagnosticsStatusNotification", "csms": "ClearChargingProfile"},
 "2.0.1": {"station": "LogStatusNotification", "csms": "ClearChargingProfile"},
 "2.1": {"station": "LogStatusNotification", "csms": "ClearChargingProfile"}}'
unanswered() { jq -r --arg v "${OCPP}" --arg r "$1" '.[$v][$r]' <<<"${UNANSWERED}"; }
KNOWN_BUGS="${ROOT}/tests/known-bugs.tsv"
# Set per version by use_version: the version, its fixture directory name
# (also the prefix of the test ids), the baseline fixture and its station.
OCPP="" VDIR="" FIXTURE="" STATION=""
use_version() {
    OCPP="$1"
    VDIR=$(jq -rn --arg v "$1" '{"1.6": "v16", "2.0.1": "v201", "2.1": "v21"}[$v]')
    FIXTURE="${ROOT}/fixtures/${VDIR}/baseline/fixture.json"
    STATION=$(jq -r '.stations[0].id' "${FIXTURE}")
}
require_tools
WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"; cleanup' EXIT
network_up
STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
: > "${WORK}/results.jsonl"

now_ms() {
    if [[ -n "${EPOCHREALTIME:-}" ]]; then local t="${EPOCHREALTIME/[.,]/}"; echo $((t / 1000)); else echo $(($(date +%s) * 1000)); fi
}

# ---- capabilities, upstream versions and the known bugs that apply ----
# ${WORK}/active: "<adapter>\t<role>\t<test id regex>\t<evidence>\t<summary>"
: > "${WORK}/active"
: > "${WORK}/reproduced"
for adapter in "${ADAPTERS[@]}"; do
    docker run --rm "$(image_of "${adapter}")" print-capabilities > "${WORK}/caps-${adapter}.json" 2>/dev/null \
        || { log "${adapter}: print-capabilities failed"; exit 1; }
    upstream=$(jq -r '.upstream.version' "${WORK}/caps-${adapter}.json")
    log "${adapter}: upstream ${upstream}"
    while IFS=$'\t' read -r bug_adapter bug_version bug_regex bug_evidence bug_text; do
        [[ -z "${bug_adapter}" || "${bug_adapter}" == \#* ]] && continue
        # adapter[:role][@peer]: the role of the adapter the bug is in, and the
        # adapter at the other end that it shows with (for example only with a
        # peer that offers an optional feature).
        bug_peer=""
        [[ "${bug_adapter}" == *@* ]] && { bug_peer="${bug_adapter#*@}"; bug_adapter="${bug_adapter%%@*}"; }
        bug_role="any"
        [[ "${bug_adapter}" == *:* ]] && { bug_role="${bug_adapter#*:}"; bug_adapter="${bug_adapter%%:*}"; }
        bug_role="${bug_role}${bug_peer:+@${bug_peer}}"
        if [[ "${bug_adapter}" == "${adapter}" && "${bug_version}" == "${upstream}" ]]; then
            printf '%s\t%s\t%s\t%s\t%s\n' "${bug_adapter}" "${bug_role}" "${bug_regex}" "${bug_evidence}" "${bug_text}" >> "${WORK}/active"
            log "known bug in ${adapter} ${upstream} (${bug_role}): ${bug_text}"
        fi
    done < "${KNOWN_BUGS}"
done

caps() { cat "${WORK}/caps-$1.json"; }
# FOCUS: the adapters that are not independent implementations. When there
# are any, a pairing runs only with one of them at one end at least.
FOCUS=""
for adapter in "${ADAPTERS[@]}"; do
    jq -e '.upstream.independentEngine == false' "${WORK}/caps-${adapter}.json" >/dev/null 2>&1 && FOCUS="${FOCUS} ${adapter}"
done
in_scope() {  # in_scope <client> <server>
    [[ -z "${FOCUS}" || " ${FOCUS} " == *" $1 "* || " ${FOCUS} " == *" $2 "* ]]
}
upstream_of() { jq -r '.upstream.version' "${WORK}/caps-$1.json"; }
# declares <adapter> <jq condition on .versions[OCPP]>
declares() { jq -e --arg v "${OCPP}" ".versions[\$v] // {} | $2" "${WORK}/caps-$1.json" >/dev/null 2>&1; }
sends() { declares "$1" ".$2.sends // [] | index(\"$3\") != null"; }
handles() { declares "$1" ".$2.handles // [] | index(\"$3\") != null"; }
feature() { declares "$1" ".features.$2 == true"; }
# profile <adapter> <role> <n>: the role takes part in security profile n
# (contract 0.7: <role>.securityProfiles, else features.securityProfiles).
profile() { declares "$1" "(.$2.securityProfiles // .features.securityProfiles // []) | index($3) != null"; }

# known_bug <client> <server> <test id>: "<evidence>\t<summary>" of a known
# bug that explains a failure of this test in this pairing, if there is one.
known_bug() {
    local bug_adapter bug_role bug_regex bug_evidence bug_text role peer
    while IFS=$'\t' read -r bug_adapter bug_role bug_regex bug_evidence bug_text; do
        role="${bug_role%%@*}"; peer=""
        [[ "${bug_role}" == *@* ]] && peer="${bug_role#*@}"
        if { [[ "${role}" != server && "${bug_adapter}" == "$1" && ( -z "${peer}" || "${peer}" == "$2" ) ]] \
             || [[ "${role}" != client && "${bug_adapter}" == "$2" && ( -z "${peer}" || "${peer}" == "$1" ) ]]; } \
            && [[ "$3" =~ ${bug_regex} ]]; then
            printf '%s\t%s\n' "${bug_evidence}" "${bug_text}"
            return 0
        fi
    done < "${WORK}/active"
    return 1
}

FEATURE_OF='{
 "1.6": {
  "BootNotification":"provisioning","Heartbeat":"provisioning","StatusNotification":"provisioning",
  "Authorize":"authorization","StartTransaction":"transactions","StopTransaction":"transactions",
  "MeterValues":"meter-values","DataTransfer":"data-transfer",
  "DiagnosticsStatusNotification":"firmware-diagnostics","FirmwareStatusNotification":"firmware-diagnostics",
  "UpdateFirmware":"firmware-diagnostics","GetDiagnostics":"firmware-diagnostics",
  "RemoteStartTransaction":"remote-commands","RemoteStopTransaction":"remote-commands","Reset":"remote-commands",
  "UnlockConnector":"remote-commands","ChangeAvailability":"remote-commands","TriggerMessage":"remote-commands",
  "ClearCache":"remote-commands","GetConfiguration":"configuration","ChangeConfiguration":"configuration",
  "SetChargingProfile":"smart-charging","ClearChargingProfile":"smart-charging","GetCompositeSchedule":"smart-charging",
  "ReserveNow":"reservation","CancelReservation":"reservation",
  "GetLocalListVersion":"local-auth-list","SendLocalList":"local-auth-list",
  "SecurityEventNotification":"security-extensions","ExtendedTriggerMessage":"security-extensions",
  "LogStatusNotification":"security-extensions","GetLog":"security-extensions",
  "SignCertificate":"security-extensions","CertificateSigned":"security-extensions",
  "InstallCertificate":"security-extensions","DeleteCertificate":"security-extensions",
  "GetInstalledCertificateIds":"security-extensions","SignedUpdateFirmware":"security-extensions",
  "SignedFirmwareStatusNotification":"security-extensions"
 },
 "2.0.1": {
  "BootNotification":"provisioning","Heartbeat":"provisioning","StatusNotification":"provisioning",
  "Authorize":"authorization","TransactionEvent":"transactions","MeterValues":"meter-values",
  "DataTransfer":"data-transfer","FirmwareStatusNotification":"firmware-diagnostics",
  "LogStatusNotification":"firmware-diagnostics","SecurityEventNotification":"security",
  "NotifyReport":"device-model","NotifyEvent":"device-model","GetBaseReport":"device-model",
  "GetVariables":"device-model","SetVariables":"device-model",
  "RequestStartTransaction":"remote-commands","RequestStopTransaction":"remote-commands","Reset":"remote-commands",
  "UnlockConnector":"remote-commands","ChangeAvailability":"remote-commands","TriggerMessage":"remote-commands",
  "ClearCache":"remote-commands","SetChargingProfile":"smart-charging","ClearChargingProfile":"smart-charging",
  "CancelReservation":"reservation","ReservationStatusUpdate":"reservation","GetLocalListVersion":"local-auth-list",
  "ClearedChargingLimit":"smart-charging","NotifyChargingLimit":"smart-charging","NotifyEVChargingNeeds":"smart-charging",
  "NotifyEVChargingSchedule":"smart-charging","ReportChargingProfiles":"smart-charging","GetChargingProfiles":"smart-charging",
  "GetCompositeSchedule":"smart-charging","ReserveNow":"reservation","SendLocalList":"local-auth-list",
  "GetReport":"device-model","SetNetworkProfile":"device-model","GetTransactionStatus":"transactions","CostUpdated":"tariff-cost",
  "NotifyMonitoringReport":"monitoring","GetMonitoringReport":"monitoring","SetMonitoringBase":"monitoring",
  "SetMonitoringLevel":"monitoring","SetVariableMonitoring":"monitoring","ClearVariableMonitoring":"monitoring",
  "NotifyCustomerInformation":"diagnostics","CustomerInformation":"diagnostics","GetLog":"firmware-diagnostics",
  "NotifyDisplayMessages":"display","SetDisplayMessage":"display","GetDisplayMessages":"display","ClearDisplayMessage":"display",
  "UpdateFirmware":"firmware-diagnostics","PublishFirmware":"firmware-diagnostics","UnpublishFirmware":"firmware-diagnostics",
  "PublishFirmwareStatusNotification":"firmware-diagnostics",
  "SignCertificate":"security","CertificateSigned":"security","InstallCertificate":"security","DeleteCertificate":"security",
  "GetInstalledCertificateIds":"security","Get15118EVCertificate":"iso15118","GetCertificateStatus":"iso15118"
 },
 "2.1": {
  "BootNotification":"provisioning","Heartbeat":"provisioning","StatusNotification":"provisioning",
  "Authorize":"authorization","TransactionEvent":"transactions","MeterValues":"meter-values",
  "DataTransfer":"data-transfer","FirmwareStatusNotification":"firmware-diagnostics",
  "LogStatusNotification":"firmware-diagnostics","SecurityEventNotification":"security",
  "NotifyReport":"device-model","NotifyEvent":"device-model","GetBaseReport":"device-model",
  "GetVariables":"device-model","SetVariables":"device-model",
  "RequestStartTransaction":"remote-commands","RequestStopTransaction":"remote-commands","Reset":"remote-commands",
  "UnlockConnector":"remote-commands","ChangeAvailability":"remote-commands","TriggerMessage":"remote-commands",
  "ClearCache":"remote-commands","SetChargingProfile":"smart-charging","ClearChargingProfile":"smart-charging",
  "CancelReservation":"reservation","ReservationStatusUpdate":"reservation","GetLocalListVersion":"local-auth-list",
  "ClearedChargingLimit":"smart-charging","NotifyChargingLimit":"smart-charging","NotifyEVChargingNeeds":"smart-charging",
  "NotifyEVChargingSchedule":"smart-charging","ReportChargingProfiles":"smart-charging","GetChargingProfiles":"smart-charging",
  "GetCompositeSchedule":"smart-charging","ReserveNow":"reservation","SendLocalList":"local-auth-list",
  "GetReport":"device-model","SetNetworkProfile":"device-model","GetTransactionStatus":"transactions","CostUpdated":"tariff-cost",
  "NotifyMonitoringReport":"monitoring","GetMonitoringReport":"monitoring","SetMonitoringBase":"monitoring",
  "SetMonitoringLevel":"monitoring","SetVariableMonitoring":"monitoring","ClearVariableMonitoring":"monitoring",
  "NotifyCustomerInformation":"diagnostics","CustomerInformation":"diagnostics","GetLog":"firmware-diagnostics",
  "NotifyDisplayMessages":"display","SetDisplayMessage":"display","GetDisplayMessages":"display","ClearDisplayMessage":"display",
  "UpdateFirmware":"firmware-diagnostics","PublishFirmware":"firmware-diagnostics","UnpublishFirmware":"firmware-diagnostics",
  "PublishFirmwareStatusNotification":"firmware-diagnostics",
  "SignCertificate":"security","CertificateSigned":"security","InstallCertificate":"security","DeleteCertificate":"security",
  "GetInstalledCertificateIds":"security","Get15118EVCertificate":"iso15118","GetCertificateStatus":"iso15118",
  "GetCertificateChainStatus":"security","ChangeTransactionTariff":"tariff-cost","NotifySettlement":"payment",
  "VatNumberValidation":"payment","NotifyWebPaymentStarted":"payment","AFRRSignal":"afrr",
  "NotifyAllowedEnergyTransfer":"smart-charging","NotifyPriorityCharging":"smart-charging","UsePriorityCharging":"smart-charging",
  "PullDynamicScheduleUpdate":"smart-charging","UpdateDynamicSchedule":"smart-charging",
  "SetDefaultTariff":"tariff-cost","GetTariffs":"tariff-cost","ClearTariffs":"tariff-cost",
  "SetDERControl":"der-control","GetDERControl":"der-control","ClearDERControl":"der-control",
  "NotifyDERAlarm":"der-control","NotifyDERStartStop":"der-control","ReportDERControl":"der-control",
  "OpenPeriodicEventStream":"periodic-event-streams","ClosePeriodicEventStream":"periodic-event-streams",
  "GetPeriodicEventStream":"periodic-event-streams","AdjustPeriodicEventStream":"periodic-event-streams",
  "NotifyPeriodicEventStream":"periodic-event-streams",
  "BatterySwap":"battery-swap","RequestBatterySwap":"battery-swap"
 }
}'

impl() {  # impl <adapter>: the implementation object of a report result, with what the image says of itself
    jq -cn --arg n "$1" --arg v "$(upstream_of "$1")" --arg i "$(image_of "$1")" \
        --arg id "$(docker image inspect --format '{{.Id}}' "$(image_of "$1")" 2>/dev/null)" \
        --argjson ind "$(jq '.upstream.independentEngine // true' "${WORK}/caps-$1.json")" \
        '{name: $n, version: $v, image: $i, imageId: $id, independent: $ind}'
}

keep() {  # keep <label> <document>
    [[ -n "${REPORT_DIR:-}" && -n "$2" ]] || return 0
    mkdir -p "${REPORT_DIR}"
    jq -e 'type == "object"' <<<"$2" >/dev/null 2>&1 || return 0
    printf '%s\n' "$2" > "${REPORT_DIR}/result-$(echo "$1" | tr -c 'A-Za-z0-9._\n-' '_').json"
}

# record <test id> <client> <server> <initiator> <feature> <action> <status> <duration ms> [<error or evidence>]
# A FAIL that a known bug explains becomes KNOWN_ISSUE.
record() {
    local id="$1" client="$2" server="$3" initiator="$4" feat="$5" action="$6" status="$7" ms="$8" note="${9:-}"
    local bug evidence=""
    # A relayed test (v<version>.lc.*) matches an entry for its own id, or
    # for the same test without the controller.
    if [[ "${status}" == FAIL ]] && { bug=$(known_bug "${client}" "${server}" "${id}") \
        || bug=$(known_bug "${client}" "${server}" "${id/.lc./.}"); }; then
        status=KNOWN_ISSUE; evidence="${bug%%$'\t'*}"
        echo "${bug#*$'\t'}" >> "${WORK}/reproduced"
        KNOWN=$((KNOWN + 1))
        [[ -n "${VERBOSE:-}" ]] && log "known bug: ${client}->${server}: ${id}"
    fi
    case "${status}" in
        PASS) ok "${client}->${server}: ${id}" ;;
        FAIL|INFRA_ERROR) fail "${client}->${server}: ${id}: ${note}" ;;
        SKIP_UNSUPPORTED) SKIPPED=$((SKIPPED + 1)); evidence="${note}"; note="" ;;
    esac
    jq -cn --arg id "${id}" --arg v "${OCPP}" --argjson c "$(impl "${client}")" --argjson s "$(impl "${server}")" \
        --arg i "${initiator}" --arg f "${feat}" --arg a "${action}" --arg st "${status}" --argjson ms "${ms}" \
        --arg err "${note}" --arg ev "${evidence}" --argjson rel "$([[ -n "${RELAY:-}" ]] && impl "${RELAY}" || echo null)" '
        {testId: $id, version: $v, client: $c, server: $s, initiator: $i, feature: $f, status: $st, durationMs: $ms}
        + (if $rel != null then {relay: $rel} else {} end)
        + (if $a != "" then {action: $a} else {} end)
        + (if ($st == "FAIL" or $st == "INFRA_ERROR" or $st == "KNOWN_ISSUE") and $err != "" then {error: $err} else {} end)
        + (if $ev != "" then {evidence: $ev} else {} end)' >> "${WORK}/results.jsonl"
}

kebab() { sed -E 's/([a-z0-9])([A-Z])/\1-\2/g' <<<"$1" | tr '[:upper:]' '[:lower:]'; }

# expected <answering role> <action> <request JSON>: what the fixture says the
# answer is, as {"response": {...}} or {"callError": "<code>"}. Derived
# answers as docs/FIXTURES.md defines them. GetVariables reports the values of
# the fixture: the tests get a variable before any test sets it.
expected() {
    jq -cn --slurpfile fx "${FIXTURE}" --arg role "$1" --arg action "$2" --argjson req "$3" '
        def same($a; $b): (($a // "") | ascii_downcase) == (($b // "") | ascii_downcase);
        def lookup($f; $item):
          [$f.variables[] | select(same(.component.name; $item.component.name) and same(.component.instance; $item.component.instance))] as $c
          | if $c == [] then {status: "UnknownComponent"}
            else (first($c[] | select(same(.variable.name; $item.variable.name) and same(.variable.instance; $item.variable.instance))) // null) as $e
              | if $e == null then {status: "UnknownVariable"} else {entry: $e} end
            end;
        def attribute($item; $status):
          {component: $item.component, variable: $item.variable}
          + (if $item | has("attributeType") then {attributeType: $item.attributeType} else {} end)
          + {attributeStatus: $status};
        $fx[0] as $f | $f.answers[$role][$action] as $a
        | if $a == null then {callError: "NotImplemented"}
          elif $a.callError then {callError: $a.callError.code}
          elif $a.derived == "idTokens" and $f.ocppVersion == "1.6" then
            {response: ({idTagInfo: {status: (first($f.idTokens[] | select(.idToken == $req.idTag) | .status) // "Invalid")}}
                        + ($a.payload // {}))}
          elif $a.derived == "idTokens" then
            {response: ({idTokenInfo: {status: (first($f.idTokens[] | select(.idToken == $req.idToken.idToken and .type == $req.idToken.type) | .status) // "Invalid")}}
                        + ($a.payload // {}))}
          elif $a.derived == "configuration" then
            (if ($req.key // []) == [] then [$f.configuration[].key] else $req.key end) as $keys
            | [$keys[] as $k | first($f.configuration[] | select((.key | ascii_downcase) == ($k | ascii_downcase)))
                | {key, readonly, value}] as $known
            | [$keys[] as $k | select([$f.configuration[] | select((.key | ascii_downcase) == ($k | ascii_downcase))] | length == 0) | $k] as $unknown
            | {response: ({configurationKey: $known} + (if $unknown == [] then {} else {unknownKey: $unknown} end))}
          elif $a.derived == "variables" and $action == "GetVariables" then
            {response: {getVariableResult: [$req.getVariableData[] as $item | lookup($f; $item) as $l
              | (if $l.status then $l.status
                 elif ($item.attributeType // "Actual") != "Actual" then "NotSupportedAttributeType"
                 elif $l.entry.mutability == "WriteOnly" then "Rejected" else null end) as $status
              | attribute($item; $status // "Accepted")
                + (if $status == null then {attributeValue: $l.entry.value} else {} end)]}}
          elif $a.derived == "variables" and $action == "SetVariables" then
            {response: {setVariableResult: [$req.setVariableData[] as $item | lookup($f; $item) as $l
              | (if $l.status then $l.status
                 elif ($item.attributeType // "Actual") != "Actual" then "NotSupportedAttributeType"
                 elif $l.entry.mutability == "ReadOnly" then "Rejected" else "Accepted" end) as $status
              | attribute($item; $status)]}}
          else {response: $a.payload} end'
}

# exchange <id> <client> <server> <initiator> <sender container> <receiver container> <action> <payload> [call flags...]
# One CALL through the control socket of the sender, checked against the
# fixture and against the events of both ends.
exchange() {
    local id="$1" client="$2" server="$3" initiator="$4" sender="$5" receiver="$6" action="$7" payload="$8"; shift 8
    local answering sender_adapter receiver_adapter feat want doc code t0 ms problems=()
    if [[ "${initiator}" == client ]]; then
        answering=csms; sender_adapter="${client}"; receiver_adapter="${server}"
    else
        answering=station; sender_adapter="${server}"; receiver_adapter="${client}"
    fi
    feat=$(jq -r --arg v "${OCPP}" --arg a "${action}" '.[$v][$a] // "other"' <<<"${FEATURE_OF}")
    want=$(expected "${answering}" "${action}" "${payload}")
    local sender_role receiver_role
    sender_role=$([[ "${initiator}" == client ]] && echo client || echo server)
    receiver_role=$([[ "${initiator}" == client ]] && echo server || echo client)
    if ! sends "${sender_adapter}" "${sender_role}" "${action}"; then
        record "${id}" "${client}" "${server}" "${initiator}" "${feat}" "${action}" SKIP_UNSUPPORTED 0 \
            "${sender_adapter} does not declare that its ${sender_role} sends ${action} in OCPP ${OCPP}"
        return
    fi
    if jq -e '.response' <<<"${want}" >/dev/null && ! handles "${receiver_adapter}" "${receiver_role}" "${action}"; then
        record "${id}" "${client}" "${server}" "${initiator}" "${feat}" "${action}" SKIP_UNSUPPORTED 0 \
            "${receiver_adapter} does not declare that its ${receiver_role} handles ${action} in OCPP ${OCPP}"
        return
    fi
    t0=$(now_ms)
    doc=$(docker exec "${sender}" ocpp-interop call "$@" "${action}" --payload "${payload}" 2>/dev/null); code=$?
    ms=$(( $(now_ms) - t0 ))
    keep "${id}-${client}-${server}" "${doc}"

    if ! jq -e --arg a "${action}" --arg v "${OCPP}" '.operation == $a and .version == $v' <<<"${doc}" >/dev/null 2>&1; then
        problems+=("exit ${code}, no result document: ${doc:0:300}")
    elif jq -e '.response' <<<"${want}" >/dev/null; then
        [[ "${code}" == 0 ]] || problems+=("exit ${code}, want 0")
        jq -e '.ok == true and .error == null' <<<"${doc}" >/dev/null || problems+=("not ok: $(jq -c '{error, callError}' <<<"${doc}")")
        jq -e --argjson w "${want}" "${JQ_LIB}"'within($w.response; .response)' <<<"${doc}" >/dev/null \
            || problems+=("response $(jq -c .response <<<"${doc}") is not the fixture answer $(jq -c .response <<<"${want}")")
    else
        [[ "${code}" == 1 ]] || problems+=("exit ${code}, want 1")
        jq -e --argjson w "${want}" '.ok == false and .error.code == "call-error" and .callError.code == $w.callError' <<<"${doc}" >/dev/null \
            || problems+=("want CALLERROR $(jq -r .callError <<<"${want}"), got $(jq -c '{error, callError}' <<<"${doc}" 2>/dev/null)")
    fi
    if [[ ${#problems[@]} -eq 0 ]]; then
        jq -e --argjson p "${payload}" "${JQ_LIB}"'within($p; .request)' <<<"${doc}" >/dev/null \
            || problems+=("the request on the wire $(jq -c .request <<<"${doc}") lost fields of $(jq -c . <<<"${payload}")")
    fi
    if [[ ${#problems[@]} -eq 0 ]]; then
        local request message_id cond
        request=$(jq -c '.request' <<<"${doc}")
        message_id=$(jq -c '.messageId // null' <<<"${doc}")
        cond="${JQ_LIB}"'.event == "call-received" and .station == $s and .action == $a and within($r; .payload)
              and ($m == null or .messageId == null or .messageId == $m)'
        # A CALL the upstream answers with NotImplemented on its own may never
        # reach the adapter (docs/CONTAINER_CONTRACT.md, Events).
        if [[ "$(jq -r '.callError // ""' <<<"${want}")" != NotImplemented ]]; then
            wait_event "${receiver}" "${cond}" --arg s "${STATION}" --arg a "${action}" --argjson r "${request}" --argjson m "${message_id}" >/dev/null \
                || problems+=("${receiver_adapter} reported no call-received event for this CALL")
        fi
        if jq -e '.response' <<<"${want}" >/dev/null; then
            cond="${JQ_LIB}"'.event == "call-answered" and .station == $s and .action == $a and within($w; .payload)
                  and ($m == null or .messageId == null or .messageId == $m)'
            wait_event "${receiver}" "${cond}" --arg s "${STATION}" --arg a "${action}" \
                --argjson w "$(jq -c .response <<<"${want}")" --argjson m "${message_id}" >/dev/null \
                || problems+=("${receiver_adapter} reported no call-answered event with the fixture answer")
        fi
        cond='.event == "call-sent" and .station == $s and .action == $a and .payload == $r'
        wait_event "${sender}" "${cond}" --arg s "${STATION}" --arg a "${action}" --argjson r "${request}" >/dev/null \
            || problems+=("${sender_adapter} reported no call-sent event")
        cond='.event == "call-result" and .station == $s and .action == $a'
        wait_event "${sender}" "${cond}" --arg s "${STATION}" --arg a "${action}" >/dev/null \
            || problems+=("${sender_adapter} reported no call-result event")
    fi
    if [[ ${#problems[@]} -eq 0 ]]; then
        record "${id}" "${client}" "${server}" "${initiator}" "${feat}" "${action}" PASS "${ms}"
    else
        record "${id}" "${client}" "${server}" "${initiator}" "${feat}" "${action}" FAIL "${ms}" "$(IFS='; '; echo "${problems[*]}")"
    fi
}

# one_shot <id> <client> <server> <feature> <action> <want: ok|connect-failed|call-error:<code>> <server container> [client args...]
# [docker run options --] [client flags...]
one_shot() {
    local id="$1" client="$2" server="$3" feat="$4" action="$5" want="$6" srv="$7"; shift 7
    local doc code t0 ms problem="" opts=()
    if [[ " $* " == *" -- "* ]]; then
        while [[ "$1" != "--" ]]; do opts+=("$1"); shift; done
        shift
    fi
    t0=$(now_ms)
    doc=$(run_client "${client}" ${opts[@]+"${opts[@]}"} -- "${action}" --version "${OCPP}" --url "ws://${srv}:9000/ocpp" "$@"); code=$?
    ms=$(( $(now_ms) - t0 ))
    keep "${id}-${client}-${server}" "${doc}"
    case "${want}" in
        ok) [[ "${code}" == 0 ]] && jq -e '.ok == true' <<<"${doc}" >/dev/null 2>&1 || problem="exit ${code}: ${doc:0:300}" ;;
        connect-failed) [[ "${code}" == 3 ]] && jq -e '.ok == false and .error.code == "connect-failed"' <<<"${doc}" >/dev/null 2>&1 \
            || problem="exit ${code}, want 3 connect-failed: ${doc:0:300}" ;;
        call-error:*) [[ "${code}" == 1 ]] && jq -e --arg c "${want#call-error:}" '.error.code == "call-error" and .callError.code == $c' <<<"${doc}" >/dev/null 2>&1 \
            || problem="exit ${code}, want CALLERROR ${want#call-error:}: ${doc:0:300}" ;;
    esac
    ONE_SHOT_PROBLEM="${problem}"; ONE_SHOT_MS="${ms}"; ONE_SHOT_DOC="${doc}"
}

# send_sample <id> <client> <server> <initiator> <sender container> <receiver container> <action> <payload> [call flags...]
# A sample the version sends as a SEND (OCPP 2.1, contract 0.6), where both
# ends declare `send`: it is sent through the control socket of the sender,
# reported by both ends (send-sent, send-received) and never answered.
send_sample() {
    local id="$1" client="$2" server="$3" initiator="$4" sender="$5" receiver="$6" action="$7" payload="$8"; shift 8
    local feat sender_adapter receiver_adapter sender_role receiver_role doc code t0 ms problems=()
    feat=$(jq -r --arg v "${OCPP}" --arg a "${action}" '.[$v][$a] // "other"' <<<"${FEATURE_OF}")
    if ! { feature "${client}" send && feature "${server}" send; }; then
        record "${id}" "${client}" "${server}" "${initiator}" "${feat}" "${action}" SKIP_UNSUPPORTED 0 \
            "${action} is a SEND in OCPP ${OCPP}, and send is not declared by both ${client} and ${server}"
        return
    fi
    if [[ "${initiator}" == client ]]; then
        sender_adapter="${client}"; receiver_adapter="${server}"; sender_role=client; receiver_role=server
    else
        sender_adapter="${server}"; receiver_adapter="${client}"; sender_role=server; receiver_role=client
    fi
    if ! sends "${sender_adapter}" "${sender_role}" "${action}" || ! handles "${receiver_adapter}" "${receiver_role}" "${action}"; then
        record "${id}" "${client}" "${server}" "${initiator}" "${feat}" "${action}" SKIP_UNSUPPORTED 0 \
            "${sender_adapter} does not declare that its ${sender_role} sends ${action}, or ${receiver_adapter} that its ${receiver_role} receives it"
        return
    fi
    t0=$(now_ms)
    doc=$(docker exec "${sender}" ocpp-interop call "$@" "${action}" --payload "${payload}" 2>/dev/null); code=$?
    ms=$(( $(now_ms) - t0 ))
    keep "${id}-${client}-${server}" "${doc}"
    [[ "${code}" == 0 ]] || problems+=("exit ${code}, want 0")
    jq -e --arg a "${action}" '.operation == $a and .ok == true and .response == null and .callError == null and .error == null' <<<"${doc}" >/dev/null 2>&1 \
        || problems+=("not a sent SEND: ${doc:0:300}")
    if [[ ${#problems[@]} -eq 0 ]]; then
        local message_id
        message_id=$(jq -c '.messageId // null' <<<"${doc}")
        wait_event "${receiver}" "${JQ_LIB}"'.event == "send-received" and .station == $s and .action == $a and within($p; .payload)
            and ($m == null or .messageId == null or .messageId == $m)' \
            --arg s "${STATION}" --arg a "${action}" --argjson p "${payload}" --argjson m "${message_id}" >/dev/null \
            || problems+=("${receiver_adapter} reported no send-received event for this SEND")
        wait_event "${sender}" '.event == "send-sent" and .station == $s and .action == $a' --arg s "${STATION}" --arg a "${action}" >/dev/null \
            || problems+=("${sender_adapter} reported no send-sent event")
        sleep 1
        if events "${receiver}" | jq -e --arg a "${action}" 'select(.event == "call-answered" and .action == $a)' >/dev/null 2>&1; then
            problems+=("${receiver_adapter} answered the SEND")
        fi
        if events "${sender}" | jq -e --arg a "${action}" 'select(.event == "call-result" and .action == $a)' >/dev/null 2>&1; then
            problems+=("${sender_adapter} received an answer to the SEND")
        fi
    fi
    if [[ ${#problems[@]} -eq 0 ]]; then
        record "${id}" "${client}" "${server}" "${initiator}" "${feat}" "${action}" PASS "${ms}"
    else
        record "${id}" "${client}" "${server}" "${initiator}" "${feat}" "${action}" FAIL "${ms}" "$(IFS='; '; echo "${problems[*]}")"
    fi
}

# call_result_error <client> <server>: OCPP 2.1 CALLRESULTERROR (contract
# 0.6), where both declare callResultError. The callresulterror fixture goes
# to one end at a time, on a session of its own: the CSMS answers Heartbeat
# with an invalid payload, which the station must answer with a
# CALLRESULTERROR (initiator client); the station answers GetTransactionStatus
# with one, which the CSMS must answer with a CALLRESULTERROR (initiator
# server). The end that sent the invalid answer reports it (call-result-error).
call_result_error() {
    local client="$1" server="$2"
    local srv="crr-${server}-${RUN_ID}" sta="crrsta-${client}-${RUN_ID}" fx="/fixtures/v21/callresulterror/fixture.json"
    local initiator sender receiver action doc code t0 ms problems id="${VDIR}.rpc.call-result-error" srv_fx sta_fx
    if ! { feature "${client}" callResultError && feature "${server}" callResultError; }; then
        for initiator in client server; do
            record "${id}" "${client}" "${server}" "${initiator}" rpc "" SKIP_UNSUPPORTED 0 \
                "callResultError is not declared by both ${client} and ${server}"
        done
        return
    fi
    for initiator in client server; do
        problems=()
        if [[ "${initiator}" == client ]]; then
            srv_fx=(--fixture "${fx}") sta_fx=() sender="${sta}" receiver="${srv}" action=Heartbeat
        else
            srv_fx=() sta_fx=(--fixture "${fx}") sender="${srv}" receiver="${sta}" action=GetTransactionStatus
        fi
        start "${srv}" "${server}" -- server --version "${OCPP}" ${srv_fx[@]+"${srv_fx[@]}"}
        if ! wait_ready "${srv}"; then
            record "${id}" "${client}" "${server}" "${initiator}" rpc "${action}" INFRA_ERROR 0 "the server did not become ready"
            stop_container "${srv}"; continue
        fi
        start "${sta}" "${client}" -- client run --version "${OCPP}" --url "ws://${srv}:9000/ocpp" ${sta_fx[@]+"${sta_fx[@]}"}
        if ! wait_ready "${sta}"; then
            record "${id}" "${client}" "${server}" "${initiator}" rpc "${action}" INFRA_ERROR 0 "client run did not connect"
            stop_container "${sta}"; stop_container "${srv}"; continue
        fi
        t0=$(now_ms)
        if [[ "${initiator}" == client ]]; then
            doc=$(docker exec "${sta}" ocpp-interop call Heartbeat 2>/dev/null); code=$?
        else
            doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" GetTransactionStatus --payload '{}' 2>/dev/null); code=$?
        fi
        ms=$(( $(now_ms) - t0 ))
        keep "${id}-${initiator}-${client}-${server}" "${doc}"
        [[ "${code}" == 1 ]] || problems+=("exit ${code}, want 1")
        jq -e '.ok == false and .error.code == "invalid-response" and (.callResultError.code | type == "string")' <<<"${doc}" >/dev/null 2>&1 \
            || problems+=("no CALLRESULTERROR sent for the invalid ${action} result: ${doc:0:300}")
        if [[ ${#problems[@]} -eq 0 ]]; then
            wait_event "${receiver}" '.event == "call-result-error" and .station == $s and .error.code == $c and (.action == null or .action == $a)
                and ($m == null or .messageId == $m)' --arg s "${STATION}" --arg a "${action}" \
                --arg c "$(jq -r .callResultError.code <<<"${doc}")" --argjson m "$(jq -c '.messageId // null' <<<"${doc}")" >/dev/null \
                || problems+=("the end that sent the invalid ${action} result reported no call-result-error event")
        fi
        stop_container "${sta}"; stop_container "${srv}"
        if [[ ${#problems[@]} -eq 0 ]]; then
            record "${id}" "${client}" "${server}" "${initiator}" rpc "${action}" PASS "${ms}"
        else
            record "${id}" "${client}" "${server}" "${initiator}" rpc "${action}" FAIL "${ms}" "$(IFS='; '; echo "${problems[*]}")"
        fi
    done
}

pairing() {  # pairing <client adapter> <server adapter>
    local client="$1" server="$2" srv sta name action payload id doc problem
    srv="csms-${server}-${RUN_ID}"; sta="station-${client}-${RUN_ID}"
    if ! declares "${client}" '.client.supported == true' || ! declares "${server}" '.server.supported == true'; then
        record "${VDIR}.pairing" "${client}" "${server}" client other "" SKIP_UNSUPPORTED 0 \
            "OCPP ${OCPP} is not declared by ${client} (client) or ${server} (server)"
        return
    fi
    # A station without profile 0 runs the pairing with HTTP Basic
    # authentication (BASE_PROFILE, scripts/lib.sh).
    BASE_PROFILE=0
    if ! profile "${client}" client 0; then
        if ! profile "${client}" client 1 || ! profile "${server}" server 1; then
            record "${VDIR}.pairing" "${client}" "${server}" client other "" SKIP_UNSUPPORTED 0 \
                "${client} (client) has no security profile 0, and not both ${client} and ${server} declare profile 1"
            return
        fi
        BASE_PROFILE=1
    fi
    log "OCPP ${OCPP}: ${client} -> ${server}$([[ "${BASE_PROFILE}" == 0 ]] || echo " (security profile ${BASE_PROFILE})")"

    start "${srv}" "${server}" -- server --version "${OCPP}"
    if ! wait_ready "${srv}"; then
        record "${VDIR}.pairing" "${client}" "${server}" client connectivity "" INFRA_ERROR 0 "the server did not become ready"
        stop_container "${srv}"; return
    fi
    start "${sta}" "${client}" -- client run --version "${OCPP}" --url "ws://${srv}:9000/ocpp"
    if ! wait_ready "${sta}"; then
        record "${VDIR}.pairing" "${client}" "${server}" client connectivity "" INFRA_ERROR 0 "client run did not connect"
        stop_container "${sta}"; stop_container "${srv}"; return
    fi
    if wait_event "${srv}" '.event == "connection-opened" and .station == $s' --arg s "${STATION}" >/dev/null; then
        record "${VDIR}.connect.client-run" "${client}" "${server}" client connectivity "" PASS 0
    else
        record "${VDIR}.connect.client-run" "${client}" "${server}" client connectivity "" FAIL 0 "the server reported no connection-opened event"
    fi

    # Station -> CSMS, every station sample, in the fixture's order. A SEND
    # sample is a test of its own (below).
    while IFS=$'\t' read -r name action payload; do
        if is_send "${action}"; then
            send_sample "${VDIR}.send.$(kebab "${name}")" "${client}" "${server}" client "${sta}" "${srv}" "${action}" "${payload}"
            continue
        fi
        exchange "${VDIR}.from-station.$(kebab "${name}")" "${client}" "${server}" client "${sta}" "${srv}" "${action}" "${payload}"
    done < <(jq -r '.samples | to_entries[] | select(.value.from == "station") | [.key, .value.action, (.value.payload | tojson)] | join("\t")' "${FIXTURE}")
    # A token the fixture does not know: derived answer Invalid.
    if [[ "${OCPP}" == 1.6 ]]; then payload='{"idTag":"04UNKNOWN00001"}'
    else payload='{"idToken":{"idToken":"04000000000001","type":"ISO14443"}}'; fi
    exchange "${VDIR}.from-station.authorize-unknown" "${client}" "${server}" client "${sta}" "${srv}" Authorize "${payload}"

    # CSMS -> station, every CSMS sample.
    while IFS=$'\t' read -r name action payload; do
        if is_send "${action}"; then
            send_sample "${VDIR}.send.$(kebab "${name}")" "${client}" "${server}" server "${srv}" "${sta}" "${action}" "${payload}" --station "${STATION}"
            continue
        fi
        exchange "${VDIR}.from-csms.$(kebab "${name}")" "${client}" "${server}" server "${srv}" "${sta}" "${action}" "${payload}" --station "${STATION}"
    done < <(jq -r '.samples | to_entries[] | select(.value.from == "csms") | [.key, .value.action, (.value.payload | tojson)] | join("\t")' "${FIXTURE}")
    if [[ "${OCPP}" == 1.6 ]]; then
        # A configuration key the fixture does not know: unknownKey.
        exchange "${VDIR}.from-csms.get-configuration-unknown" "${client}" "${server}" server "${srv}" "${sta}" GetConfiguration \
            '{"key":["NoSuchKey","heartbeatinterval"]}' --station "${STATION}"
    else
        # Device model variables: an unknown component, an unknown variable,
        # names that differ in case only, and a read-only variable.
        exchange "${VDIR}.from-csms.get-variables-unknown" "${client}" "${server}" server "${srv}" "${sta}" GetVariables \
            '{"getVariableData":[{"component":{"name":"NoSuchCtrlr"},"variable":{"name":"HeartbeatInterval"}},{"component":{"name":"sampleddatactrlr"},"variable":{"name":"NoSuchVariable"}},{"component":{"name":"sampleddatactrlr"},"variable":{"name":"txupdatedinterval"}}]}' \
            --station "${STATION}"
        exchange "${VDIR}.from-csms.set-variables-read-only" "${client}" "${server}" server "${srv}" "${sta}" SetVariables \
            '{"setVariableData":[{"component":{"name":"ChargingStation"},"variable":{"name":"AvailabilityState"},"attributeValue":"Unavailable"}]}' \
            --station "${STATION}"
    fi

    # Message sizes: DataTransfer from both ends with frames of about 60 KiB
    # (a 16-bit WebSocket payload length), 66 KiB and 120 KiB (a 64-bit one,
    # RFC 6455 §5.2), between implementations. OCPP sets no maximum; contract
    # 0.9 asks the adapters to receive at least 128 KiB unless they declare
    # largeMessages false; the exact boundary, a 131072-byte frame, is sent by
    # scripts/ws-probe.py in the smoke test (docker exec cannot pass it).
    message_sizes "${client}" "${server}" "${sta}" "${srv}"

    # CALLs crossing: both ends send a CALL at the same moment, five times;
    # each must answer the other's while its own is outstanding (OCPP-J 1.6
    # §4.1.1, 2.x Part 4 §4.1.1 restrict a sender to one outstanding CALL,
    # not what it answers meanwhile).
    crossing "${client}" "${server}" "${sta}" "${srv}"

    # The station closes its connection; the CSMS reports it.
    docker stop -t 15 "${sta}" >/dev/null 2>&1
    if [[ "$(docker inspect -f '{{.State.ExitCode}}' "${sta}")" == 0 ]] \
        && wait_event "${srv}" '.event == "connection-closed" and .station == $s' --arg s "${STATION}" >/dev/null; then
        record "${VDIR}.connect.close" "${client}" "${server}" client connectivity "" PASS 0
    else
        record "${VDIR}.connect.close" "${client}" "${server}" client connectivity "" FAIL 0 \
            "client run exit $(docker inspect -f '{{.State.ExitCode}}' "${sta}"), or no connection-closed event on the server"
    fi
    stop_container "${sta}"

    # The station reconnects under the same identity, after that close and
    # after a connection lost without one; a second connection under the
    # identity, as the server's declared policy has it.
    reconnects "${client}" "${server}" "${srv}" "${sta}"
    duplicates "${client}" "${server}" "${srv}"

    # OCPP 2.1 CALLRESULTERROR (message type 5), on a session of its own with
    # the callresulterror fixture at both ends.
    [[ "${OCPP}" == 2.1 ]] && call_result_error "${client}" "${server}"

    # One-shot client: connect, one CALL, disconnect.
    one_shot ${VDIR}.one-shot.boot "${client}" "${server}" provisioning BootNotification ok "${srv}" \
        --payload "$(jq -c '.samples.boot.payload' "${FIXTURE}")"
    problem="${ONE_SHOT_PROBLEM}"
    [[ -z "${problem}" ]] && ! jq -e "${JQ_LIB}"'(.response.currentTime | isdate) and .response.status == "Accepted"' <<<"${ONE_SHOT_DOC}" >/dev/null 2>&1 \
        && problem="not the fixture answer: ${ONE_SHOT_DOC:0:300}"
    record ${VDIR}.one-shot.boot "${client}" "${server}" client provisioning BootNotification \
        "$([[ -z "${problem}" ]] && echo PASS || echo FAIL)" "${ONE_SHOT_MS}" "${problem}"

    # An identity the fixture does not list is refused in the handshake.
    one_shot ${VDIR}.connect.unknown-station "${client}" "${server}" connectivity Heartbeat connect-failed "${srv}" --station OT-FABRIC-UNKNOWN
    problem="${ONE_SHOT_PROBLEM}"
    if [[ -z "${problem}" ]] && ! wait_event "${srv}" '.event == "connection-rejected" and .station == "OT-FABRIC-UNKNOWN" and .reason == "unknown-station"' >/dev/null; then
        problem="the server reported no connection-rejected event with reason unknown-station"
    fi
    record ${VDIR}.connect.unknown-station "${client}" "${server}" client connectivity "" \
        "$([[ -z "${problem}" ]] && echo PASS || echo FAIL)" "${ONE_SHOT_MS}" "${problem}"

    # Identities at the edges of what OCPP 2.x Part 4 §3.1.1 allows (an
    # identifierString of at most 48 characters, without ":"), and valid in
    # 1.6 too (OCPP-J 1.6 §3.1.1): one of 48 characters, and one with every
    # other character of the identifierString set, "|" among them, which is
    # percent-encoded in the URL (RFC 3986).
    edge_identities "${client}" "${server}" "${srv}" connect

    grep -q . < <(events "${srv}" | grep -v '^{') && record ${VDIR}.events.json-lines "${client}" "${server}" server other "" FAIL 0 "server stdout has lines that are not JSON"
    stop_container "${srv}"

    # A station that re-dials by itself, its process kept.
    reconnect_loop "${client}" "${server}"

    # ---- security profile 1: HTTP Basic authentication over ws:// ----
    if profile "${client}" client 1 && profile "${server}" server 1; then
        start "${srv}" "${server}" -- server --version "${OCPP}" --security-profile 1
        if wait_ready "${srv}"; then
            one_shot ${VDIR}.profile1.accepted "${client}" "${server}" security-profile-1 Heartbeat ok "${srv}" --security-profile 1
            record ${VDIR}.profile1.accepted "${client}" "${server}" client security-profile-1 Heartbeat \
                "$([[ -z "${ONE_SHOT_PROBLEM}" ]] && echo PASS || echo FAIL)" "${ONE_SHOT_MS}" "${ONE_SHOT_PROBLEM}"

            if profile "${client}" client 0; then
                one_shot ${VDIR}.profile1.no-credentials "${client}" "${server}" security-profile-1 Heartbeat connect-failed "${srv}" \
                    --security-profile 0
                problem="${ONE_SHOT_PROBLEM}"
                if [[ -z "${problem}" ]] && ! wait_event "${srv}" '.event == "connection-rejected" and .station == $s and .reason == "authentication"' --arg s "${STATION}" >/dev/null; then
                    problem="the server reported no connection-rejected event with reason authentication"
                fi
                record ${VDIR}.profile1.no-credentials "${client}" "${server}" client security-profile-1 "" \
                    "$([[ -z "${problem}" ]] && echo PASS || echo FAIL)" "${ONE_SHOT_MS}" "${problem}"
            else
                record ${VDIR}.profile1.no-credentials "${client}" "${server}" client security-profile-1 "" SKIP_UNSUPPORTED 0 \
                    "${client} (client) cannot connect without credentials (no security profile 0)"
            fi

            # The edge identities as Basic authentication user names, where the
            # pairing itself ran without authentication.
            [[ "${BASE_PROFILE}" == 0 ]] && edge_identities "${client}" "${server}" "${srv}" profile1 --security-profile 1

            one_shot ${VDIR}.profile1.wrong-password "${client}" "${server}" security-profile-1 Heartbeat connect-failed "${srv}" \
                -v "${WORK}/fixtures:/wrong:ro" -- --security-profile 1 --fixture /wrong/password/${VDIR}/baseline/fixture.json
            problem="${ONE_SHOT_PROBLEM}"
            # The second refusal, after no-credentials; the first when that was skipped.
            local refusals=2
            profile "${client}" client 0 || refusals=1
            if [[ -z "${problem}" ]] && [[ $(events "${srv}" | jq -c 'select(.event == "connection-rejected" and .reason == "authentication")' | wc -l) -lt "${refusals}" ]]; then
                problem="the server reported no connection-rejected event with reason authentication for the wrong password"
            fi
            record ${VDIR}.profile1.wrong-password "${client}" "${server}" client security-profile-1 "" \
                "$([[ -z "${problem}" ]] && echo PASS || echo FAIL)" "${ONE_SHOT_MS}" "${problem}"
        else
            record ${VDIR}.profile1.accepted "${client}" "${server}" client security-profile-1 "" INFRA_ERROR 0 "the server did not become ready"
        fi
        stop_container "${srv}"
    else
        for id in ${VDIR}.profile1.accepted ${VDIR}.profile1.no-credentials ${VDIR}.profile1.wrong-password; do
            record "${id}" "${client}" "${server}" client security-profile-1 "" SKIP_UNSUPPORTED 0 \
                "security profile 1 is not declared by both ${client} and ${server}"
        done
    fi

    # ---- transport security and compression ----
    transport "${client}" "${server}"

    # ---- the fixture's own CALLERROR answers ----
    if feature "${server}" fixtureCallErrors; then
        start "${srv}" "${server}" -v "${WORK}/fixtures:/errors:ro" -- server --version "${OCPP}" --fixture /errors/callerror/${VDIR}/baseline/fixture.json
        if wait_ready "${srv}"; then
            one_shot ${VDIR}.fixture-callerror.from-station "${client}" "${server}" errors Heartbeat call-error:GenericError "${srv}"
            problem="${ONE_SHOT_PROBLEM}"
            [[ -z "${problem}" ]] && ! jq -e '.callError.description == "fixture says no"' <<<"${ONE_SHOT_DOC}" >/dev/null 2>&1 \
                && problem="CALLERROR description is not the fixture's: ${ONE_SHOT_DOC:0:300}"
            record ${VDIR}.fixture-callerror.from-station "${client}" "${server}" client errors Heartbeat \
                "$([[ -z "${problem}" ]] && echo PASS || echo FAIL)" "${ONE_SHOT_MS}" "${problem}"
        else
            record ${VDIR}.fixture-callerror.from-station "${client}" "${server}" client errors Heartbeat INFRA_ERROR 0 "the server did not become ready"
        fi
        stop_container "${srv}"
    else
        record ${VDIR}.fixture-callerror.from-station "${client}" "${server}" client errors Heartbeat SKIP_UNSUPPORTED 0 \
            "${server} does not declare fixtureCallErrors: its upstream cannot answer with a chosen CALLERROR"
    fi
    if feature "${client}" fixtureCallErrors; then
        start "${srv}" "${server}" -- server --version "${OCPP}"
        # The station connects only once the server listens.
        wait_ready "${srv}" && start "${sta}" "${client}" -v "${WORK}/fixtures:/errors:ro" -- client run --version "${OCPP}" \
            --url "ws://${srv}:9000/ocpp" --fixture /errors/callerror/${VDIR}/baseline/fixture.json
        if wait_ready "${srv}" && wait_ready "${sta}"; then
            t0=$(now_ms)
            doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" Reset --payload "$(reset_payload)" 2>/dev/null); code=$?
            ms=$(( $(now_ms) - t0 ))
            keep "${VDIR}.fixture-callerror.from-csms-${client}-${server}" "${doc}"
            if [[ "${code}" == 1 ]] && jq -e '.error.code == "call-error" and .callError.code == "GenericError" and .callError.description == "fixture says no"' <<<"${doc}" >/dev/null 2>&1; then
                record ${VDIR}.fixture-callerror.from-csms "${client}" "${server}" server errors Reset PASS "${ms}"
            else
                record ${VDIR}.fixture-callerror.from-csms "${client}" "${server}" server errors Reset FAIL "${ms}" "exit ${code}: ${doc:0:300}"
            fi
        else
            record ${VDIR}.fixture-callerror.from-csms "${client}" "${server}" server errors Reset INFRA_ERROR 0 "server or client run did not become ready"
        fi
        stop_container "${sta}"; stop_container "${srv}"
    else
        record ${VDIR}.fixture-callerror.from-csms "${client}" "${server}" server errors Reset SKIP_UNSUPPORTED 0 \
            "${client} does not declare fixtureCallErrors: its upstream cannot answer with a chosen CALLERROR"
    fi

    # ---- NotImplemented for an action the fixture does not answer ----
    not_implemented "${client}" "${server}"

    # ---- Every optional field, every enumeration value: the full and
    # enums-<r> fixtures, each at both ends of a session of its own ----
    local fxdir
    for fxdir in "${ROOT}/fixtures/${VDIR}/full" "${ROOT}"/fixtures/"${VDIR}"/enums-*; do
        [[ -f "${fxdir}/fixture.json" ]] && fixture_pass "${client}" "${server}" "$(basename "${fxdir}")"
    done
}

# fixture_pass <client> <server> <fixture name>: on a session of its own,
# with that fixture of the version at both ends, every sample from both ends,
# checked as in the pairing: the receiver must report every field it was
# sent, and the sender must get every field of the answer. The fixtures are
# full (every optional field of the OCA schemas, strings at their maximum
# length) and enums-<r> (with the others, every value of every enumeration;
# docs/FIXTURES.md). The CSMS's samples go first: a station whose
# BootNotification is answered Pending or Rejected (the enums fixtures send
# those last) may send nothing else, as OCPP requires. A CSMS that answers by
# itself (fixtureAnswers false: citrineos) is held to the baseline's
# answers, and the station's requests to the fixture's.
fixture_pass() {
    local client="$1" server="$2" fxname="$3" srv="fx-$2-${RUN_ID}" sta="fxsta-$1-${RUN_ID}" saved="${FIXTURE}" name action payload
    local fx="/fx/${VDIR}/${fxname}/fixture.json" host="${ROOT}/fixtures/${VDIR}/${fxname}/fixture.json" srvfx
    # A server that does not answer from the fixture (fixtureAnswers false)
    # is held to the baseline's answers below, so it gets the baseline: the
    # full and enums fixtures would give it other boot statuses and tokens.
    srvfx="${fx}"
    if declares "${server}" '.features.fixtureAnswers == false'; then srvfx="/fx/${VDIR}/baseline/fixture.json"; fi
    start "${srv}" "${server}" -v "${ROOT}/fixtures:/fx:ro" -- server --version "${OCPP}" --fixture "${srvfx}"
    wait_ready "${srv}" && start "${sta}" "${client}" -v "${ROOT}/fixtures:/fx:ro" -- client run --version "${OCPP}" \
        --url "ws://${srv}:9000/ocpp" --fixture "${fx}"
    if ! { wait_ready "${srv}" && wait_ready "${sta}"; }; then
        record "${VDIR}.${fxname}.pairing" "${client}" "${server}" client connectivity "" INFRA_ERROR 0 "server or client run did not become ready"
        stop_container "${sta}"; stop_container "${srv}"; return
    fi
    # The station is connected once the server says so (as in the pairing):
    # a CALL before that may find the server still registering it.
    wait_event "${srv}" '.event == "connection-opened" and .station == $s' --arg s "${STATION}" >/dev/null || true
    FIXTURE="${host}"
    while IFS=$'\t' read -r name action payload; do
        if is_send "${action}"; then
            send_sample "${VDIR}.${fxname}.send.$(kebab "${name}")" "${client}" "${server}" server "${srv}" "${sta}" "${action}" "${payload}" --station "${STATION}"
            continue
        fi
        exchange "${VDIR}.${fxname}.from-csms.$(kebab "${name}")" "${client}" "${server}" server "${srv}" "${sta}" "${action}" "${payload}" --station "${STATION}"
    done < <(jq -r '.samples | to_entries[] | select(.value.from == "csms") | [.key, .value.action, (.value.payload | tojson)] | join("\t")' "${host}")
    if declares "${server}" '.features.fixtureAnswers == false'; then FIXTURE="${saved}"; fi
    while IFS=$'\t' read -r name action payload; do
        if is_send "${action}"; then
            send_sample "${VDIR}.${fxname}.send.$(kebab "${name}")" "${client}" "${server}" client "${sta}" "${srv}" "${action}" "${payload}"
            continue
        fi
        exchange "${VDIR}.${fxname}.from-station.$(kebab "${name}")" "${client}" "${server}" client "${sta}" "${srv}" "${action}" "${payload}"
    done < <(jq -r '.samples | to_entries[] | select(.value.from == "station") | [.key, .value.action, (.value.payload | tojson)] | join("\t")' "${host}")
    FIXTURE="${saved}"
    stop_container "${sta}"; stop_container "${srv}"
}

# edge_identities <client> <server> <server container> <id prefix> [client flags...]
# A one-shot BootNotification under each edge identity of the fixture (the
# stations after the first: OT-FABRIC-TEST-…-48, at most 48 characters, and
# one with "*-_=+|@."), which the CSMS must accept and report with the
# identity as it is, not percent-encoded.
edge_identities() {
    local client="$1" server="$2" srv="$3" prefix="$4"; shift 4
    local id name problem
    while IFS=$'\t' read -r name id; do
        one_shot "${VDIR}.${prefix}.identity-${name}" "${client}" "${server}" connectivity BootNotification ok "${srv}" \
            --station "${id}" --payload "$(jq -c '.samples.boot.payload' "${FIXTURE}")" "$@"
        problem="${ONE_SHOT_PROBLEM}"
        if [[ -z "${problem}" ]] && ! wait_event "${srv}" '.event == "connection-opened" and .station == $s' --arg s "${id}" >/dev/null; then
            problem="the server reported no connection-opened event for the station ${id}"
        fi
        record "${VDIR}.${prefix}.identity-${name}" "${client}" "${server}" client connectivity BootNotification \
            "$([[ -z "${problem}" ]] && echo PASS || echo FAIL)" "${ONE_SHOT_MS}" "${problem}"
    done < <(jq -r '.stations[1:][] | [(if (.id | length) == 48 then "max-length" else "special-characters" end), .id] | @tsv' "${FIXTURE}")
}

# message_sizes <client> <server> <station container> <server container>
# DataTransfer from each end with data of 60, 66 and 120 KiB. The first
# frame has a 16-bit WebSocket payload length, the others a 64-bit one; 120
# KiB stays below the 128 KiB a single argument of docker exec may have.
message_sizes() {
    local client="$1" server="$2" sta="$3" srv="$4" pre="${5:-${VDIR}.size}" kib payload
    for kib in 60 66 120; do
        payload=$(jq -cn --argjson n $((kib * 1024)) '{vendorId: "OTFabric", messageId: "MessageSize", data: ("x" * $n)}')
        if [[ ${kib} -gt 63 ]] && { declares "${client}" '.features.largeMessages == false' || declares "${server}" '.features.largeMessages == false'; }; then
            record "${pre}.from-station.${kib}k" "${client}" "${server}" client other DataTransfer SKIP_UNSUPPORTED 0 \
                "${client} or ${server} declares largeMessages false: no message over 64 KiB"
            record "${pre}.from-csms.${kib}k" "${client}" "${server}" server other DataTransfer SKIP_UNSUPPORTED 0 \
                "${client} or ${server} declares largeMessages false: no message over 64 KiB"
            continue
        fi
        exchange "${pre}.from-station.${kib}k" "${client}" "${server}" client "${sta}" "${srv}" DataTransfer "${payload}"
        exchange "${pre}.from-csms.${kib}k" "${client}" "${server}" server "${srv}" "${sta}" DataTransfer "${payload}" --station "${STATION}"
    done
}

# crossing <client> <server> <station container> <server container>
crossing() {
    local client="$1" server="$2" sta="$3" srv="$4" id="${5:-${VDIR}.ordering.crossing}" i a b problems=() t0 f="${WORK}/crossing-$$"
    t0=$(now_ms)
    for i in 1 2 3 4 5; do
        docker exec "${sta}" ocpp-interop call Heartbeat --timeout-ms 10000 > "${f}.a" 2>/dev/null &
        local pa=$!
        docker exec "${srv}" ocpp-interop call --station "${STATION}" ClearCache --payload '{}' --timeout-ms 10000 > "${f}.b" 2>/dev/null &
        local pb=$!
        wait "${pa}" "${pb}"
        a=$(cat "${f}.a"); b=$(cat "${f}.b")
        jq -e '.ok' <<<"${a}" >/dev/null 2>&1 || problems+=("round ${i}, Heartbeat from the station: ${a:0:160}")
        jq -e '.ok' <<<"${b}" >/dev/null 2>&1 || problems+=("round ${i}, ClearCache from the CSMS: ${b:0:160}")
    done
    rm -f "${f}.a" "${f}.b"
    record "${id}" "${client}" "${server}" client ordering "" \
        "$([[ ${#problems[@]} -eq 0 ]] && echo PASS || echo FAIL)" "$(( $(now_ms) - t0 ))" "$(IFS='; '; echo "${problems[*]}")"
}

# not_implemented <client> <server>: each end sends an action that the
# other end's fixture copy (unanswered/) does not answer: NotImplemented.
not_implemented() {
    local client="$1" server="$2" srv="csms-$2-${RUN_ID}" sta="station-$1-${RUN_ID}" saved="${FIXTURE}" initiator action
    local alt=/alt/unanswered/${VDIR}/baseline/fixture.json
    start "${srv}" "${server}" -v "${WORK}/fixtures:/alt:ro" -- server --version "${OCPP}" --fixture "${alt}"
    # The station connects only once the server listens.
    wait_ready "${srv}" && start "${sta}" "${client}" -v "${WORK}/fixtures:/alt:ro" -- client run --version "${OCPP}" \
        --url "ws://${srv}:9000/ocpp" --fixture "${alt}"
    if wait_ready "${srv}" && wait_ready "${sta}"; then
        # expected() reads the answers from the copy.
        FIXTURE="${WORK}/fixtures/unanswered/${VDIR}/baseline/fixture.json"
        action=$(unanswered station)
        # A CSMS that answers by itself, not from the fixture (feature
        # fixtureAnswers false: citrineos) cannot leave an action unanswered.
        if declares "${server}" '.features.fixtureAnswers == false'; then
            record "${VDIR}.not-implemented.from-station" "${client}" "${server}" client errors "${action}" SKIP_UNSUPPORTED 0 \
                "${server} declares fixtureAnswers false: its upstream answers ${action} itself, whatever the fixture says"
        else
            exchange "${VDIR}.not-implemented.from-station" "${client}" "${server}" client "${sta}" "${srv}" "${action}" \
                "$(jq -c --arg a "${action}" 'first(.samples[] | select(.action == $a and .from == "station")) | .payload' "${FIXTURE}")"
        fi
        action=$(unanswered csms)
        exchange "${VDIR}.not-implemented.from-csms" "${client}" "${server}" server "${srv}" "${sta}" "${action}" \
            "$(jq -c --arg a "${action}" 'first(.samples[] | select(.action == $a and .from == "csms")) | .payload' "${FIXTURE}")" \
            --station "${STATION}"
        FIXTURE="${saved}"
    else
        for initiator in client server; do
            record "${VDIR}.not-implemented.from-$([[ ${initiator} == client ]] && echo station || echo csms)" "${client}" "${server}" \
                "${initiator}" errors "$(unanswered "$([[ ${initiator} == client ]] && echo station || echo csms)")" INFRA_ERROR 0 \
                "server or client run did not become ready"
        done
    fi
    stop_container "${sta}"; stop_container "${srv}"
}

# session_calls <server container> <station container>: two CALLs from the
# station and two from the CSMS on the station's connection. Prints a
# problem per line, nothing when every CALL is answered.
session_calls() {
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

# events_of <container> <event> <count>: wait (up to WAIT_TIMEOUT seconds)
# until the container reported <count> events <event> for the station.
events_of() {
    local i
    for i in $(seq 1 $((WAIT_TIMEOUT * 5))); do
        [[ $(events "$1" | jq -c --arg e "$2" --arg s "${STATION}" 'select(.event == $e and .station == $s)' 2>/dev/null | wc -l) -ge "$3" ]] && return 0
        sleep 0.2
    done
    return 1
}

# reconnects <client> <server> <server container> <station container>, after
# connect.close: the CSMS saw one connection of the station open and close.
#   reconnect.after-close  a new connection under the same identity; CALLs
#                          from both ends reach it.
#   reconnect.after-loss   that connection is lost without a WebSocket close
#                          (the station's process is killed: TCP closes, no
#                          close frame, RFC 6455 §7.1.5 status 1006); the CSMS
#                          reports it closed, and a third connection under
#                          the same identity works as the first.
# OCPP has stations reconnect (2.x Part 4 §5.4); what a CSMS does with a
# second connection while the first is still open it leaves open, and it is
# not tested.
reconnects() {
    local client="$1" server="$2" srv="$3" sta="$4" t0 problems=() id line n
    for id in after-close after-loss; do
        problems=(); t0=$(now_ms)
        start "${sta}" "${client}" -- client run --version "${OCPP}" --url "ws://${srv}:9000/ocpp"
        if wait_ready "${sta}"; then
            n=$([[ "${id}" == after-close ]] && echo 2 || echo 3)
            events_of "${srv}" connection-opened "${n}" || problems+=("the server reported no connection-opened event for connection ${n}")
            while IFS= read -r line; do problems+=("${line}"); done < <(session_calls "${srv}" "${sta}")
        else
            problems+=("client run did not connect: $(events "${sta}" | jq -r 'select(.event == "connection-failed") | .detail' 2>/dev/null | sed -n 1p)")
        fi
        record "${VDIR}.reconnect.${id}" "${client}" "${server}" client connectivity "" \
            "$([[ ${#problems[@]} -eq 0 ]] && echo PASS || echo FAIL)" "$(( $(now_ms) - t0 ))" "$(IFS='; '; echo "${problems[*]}")"
        if [[ "${id}" == after-close ]]; then
            # Lost: the station's process is killed, and only the CSMS
            # notices; the next pass reconnects after it.
            docker kill "${sta}" >/dev/null 2>&1
            if ! events_of "${srv}" connection-closed 2; then
                record "${VDIR}.reconnect.loss-seen" "${client}" "${server}" server connectivity "" FAIL 0 \
                    "the server reported no connection-closed event within ${WAIT_TIMEOUT} s of the station's process being killed"
            else
                record "${VDIR}.reconnect.loss-seen" "${client}" "${server}" server connectivity "" PASS 0
            fi
        fi
        stop_container "${sta}"
    done
}

# count_ev <container> <event>: how many events <event> it reported for the station.
count_ev() { events "$1" | jq -c --arg e "$2" --arg s "${STATION}" 'select(.event == $e and .station == $s)' 2>/dev/null | wc -l | tr -d ' '; }

# running <container>: it is still running.
running() { [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == true ]]; }

# duplicates <client> <server> <server container>: a second connection under
# an identity that has an open one. OCPP does not say what a CSMS does with
# it; each server declares its upstream's policy (server.duplicateIdentity,
# contract 0.9), and the tests check that policy and the cleanup around it.
# Robustness, not conformance:
#   dup.second-connection  replace: the new connection works both ways, the
#                          old one is closed, and its cleanup does not take
#                          the new one down; reject-new: the new one is
#                          refused, the old one works both ways and stays
#                          open; allow-both: both answer their own CALLs,
#                          the CSMS's CALLs go to the declared connection
#   dup.half-open          (replace, allow-both) the same while the old
#                          connection is cut off without a close (its
#                          network is gone: the CSMS may still think it
#                          alive), and after it comes back
#   dup.bad-credentials    with profile 1: a connection with a wrong password
#                          under the same identity is refused and does not
#                          close or replace the authenticated one (whatever
#                          the policy)
duplicates() {
    local client="$1" server="$2" srv="$3" policy routing
    local sta1="dup1-$1-${RUN_ID}" sta2="dup2-$1-${RUN_ID}"
    local problems=() line t0 closed0 got1 got2 doc c
    policy=$(jq -r --arg v "${OCPP}" '.versions[$v].server.duplicateIdentity // empty' "${WORK}/caps-${server}.json")
    routing=$(jq -r --arg v "${OCPP}" '.versions[$v].server.duplicateRouting // empty' "${WORK}/caps-${server}.json")
    if [[ -z "${policy}" ]]; then
        local id
        for id in second-connection half-open; do
            record "${VDIR}.dup.${id}" "${client}" "${server}" client robustness "" SKIP_UNSUPPORTED 0 \
                "${server} (server) does not declare duplicateIdentity for OCPP ${OCPP}"
        done
    else
        # ---- a second connection while the first is open ----
        problems=(); t0=$(now_ms)
        start "${sta1}" "${client}" -- client run --version "${OCPP}" --url "ws://${srv}:9000/ocpp"
        if ! wait_ready "${sta1}"; then
            record "${VDIR}.dup.second-connection" "${client}" "${server}" client robustness "" INFRA_ERROR 0 "the first client run did not connect"
        else
            closed0=$(count_ev "${srv}" connection-closed)
            start "${sta2}" "${client}" -- client run --version "${OCPP}" --url "ws://${srv}:9000/ocpp"
            case "${policy}" in
                replace)
                    if wait_ready "${sta2}"; then
                        for _ in $(seq 1 $((WAIT_TIMEOUT * 5))); do running "${sta1}" || break; sleep 0.2; done
                        ! running "${sta1}" || [[ $(events "${sta1}" | jq -c 'select(.event == "connection-closed")' | wc -l) -gt 0 ]] \
                            || problems+=("the old connection was not closed")
                        while IFS= read -r line; do problems+=("new connection: ${line}"); done < <(session_calls "${srv}" "${sta2}")
                        stop_container "${sta1}"; sleep 3
                        while IFS= read -r line; do problems+=("after the old connection's cleanup: ${line}"); done < <(session_calls "${srv}" "${sta2}")
                    else
                        problems+=("the new connection was refused, policy replace")
                    fi ;;
                reject-new)
                    # Refused: an HTTP error, or a close right after the upgrade
                    # (ocpp-go closes it with 1008): within 10 s the new client
                    # run has ended or reported its connection closed or failed.
                    local refused=""
                    for _ in $(seq 1 50); do
                        if ! running "${sta2}" || events "${sta2}" | jq -e 'select(.event == "connection-closed" or .event == "connection-failed")' >/dev/null 2>&1; then
                            refused=yes; break
                        fi
                        sleep 0.2
                    done
                    [[ -n "${refused}" ]] || problems+=("the new connection is still open after 10 s, policy reject-new")
                    running "${sta1}" || problems+=("the old connection's client run ended")
                    while IFS= read -r line; do problems+=("old connection: ${line}"); done < <(session_calls "${srv}" "${sta1}")
                    [[ $(count_ev "${srv}" connection-closed) == "${closed0}" ]] || problems+=("the CSMS reported a connection of the station closed") ;;
                allow-both)
                    if wait_ready "${sta2}"; then
                        for c in "${sta1}" "${sta2}"; do
                            doc=$(docker exec "${c}" ocpp-interop call Heartbeat --timeout-ms 5000 2>/dev/null)
                            jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || problems+=("Heartbeat on ${c%%-*}: ${doc:0:200}")
                        done
                        got1=$(events "${sta1}" | jq -c 'select(.event == "call-received" and .action == "ClearCache")' | wc -l)
                        got2=$(events "${sta2}" | jq -c 'select(.event == "call-received" and .action == "ClearCache")' | wc -l)
                        doc=$(docker exec "${srv}" ocpp-interop call --station "${STATION}" ClearCache --payload '{}' --timeout-ms 5000 2>/dev/null)
                        jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || problems+=("ClearCache from the CSMS: ${doc:0:200}")
                        sleep 1
                        if [[ "${routing}" == newest && $(events "${sta2}" | jq -c 'select(.event == "call-received" and .action == "ClearCache")' | wc -l) -le "${got2}" ]] \
                            || [[ "${routing}" == oldest && $(events "${sta1}" | jq -c 'select(.event == "call-received" and .action == "ClearCache")' | wc -l) -le "${got1}" ]]; then
                            problems+=("the CSMS's CALL did not reach the ${routing} connection (duplicateRouting)")
                        fi
                    else
                        problems+=("the new connection was refused, policy allow-both")
                    fi ;;
            esac
            record "${VDIR}.dup.second-connection" "${client}" "${server}" client robustness "" \
                "$([[ ${#problems[@]} -eq 0 ]] && echo PASS || echo FAIL)" "$(( $(now_ms) - t0 ))" "policy ${policy}: $(IFS='; '; echo "${problems[*]}")"
        fi
        stop_container "${sta1}"; stop_container "${sta2}"

        # ---- the old connection cut off without a close ----
        problems=(); t0=$(now_ms)
        if [[ "${policy}" == reject-new ]]; then
            record "${VDIR}.dup.half-open" "${client}" "${server}" client robustness "" SKIP_UNSUPPORTED 0 \
                "policy reject-new: when the CSMS notices a connection cut off without a close is its own choice"
        else
            start "${sta1}" "${client}" -- client run --version "${OCPP}" --url "ws://${srv}:9000/ocpp"
            if wait_ready "${sta1}"; then
                docker network disconnect "${NETWORK}" "${sta1}" >/dev/null 2>&1
                start "${sta2}" "${client}" -- client run --version "${OCPP}" --url "ws://${srv}:9000/ocpp"
                if wait_ready "${sta2}"; then
                    doc=$(docker exec "${sta2}" ocpp-interop call Heartbeat --timeout-ms 5000 2>/dev/null)
                    jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || problems+=("Heartbeat on the new connection: ${doc:0:200}")
                    if [[ "${policy}" == replace || "${routing}" == newest ]]; then
                        while IFS= read -r line; do problems+=("new connection: ${line}"); done < <(session_calls "${srv}" "${sta2}")
                        # The old connection comes back, and is cleaned up.
                        docker network connect "${NETWORK}" "${sta1}" >/dev/null 2>&1; sleep 5
                        stop_container "${sta1}"; sleep 3
                        while IFS= read -r line; do problems+=("after the old connection came back and ended: ${line}"); done < <(session_calls "${srv}" "${sta2}")
                    fi
                else
                    problems+=("the new connection was refused while the old one was cut off, policy ${policy}")
                fi
            else
                problems+=("the first client run did not connect")
            fi
            record "${VDIR}.dup.half-open" "${client}" "${server}" client robustness "" \
                "$([[ ${#problems[@]} -eq 0 ]] && echo PASS || echo FAIL)" "$(( $(now_ms) - t0 ))" "policy ${policy}: $(IFS='; '; echo "${problems[*]}")"
            stop_container "${sta1}"; stop_container "${sta2}"
        fi
    fi

    # ---- a refused connection does not evict the authenticated one ----
    if ! { profile "${client}" client 1 && profile "${server}" server 1; }; then
        record "${VDIR}.dup.bad-credentials" "${client}" "${server}" client robustness "" SKIP_UNSUPPORTED 0 \
            "security profile 1 is not declared by both ${client} and ${server}"
        return
    fi
    local psrv="dupp1-${server}-${RUN_ID}"
    problems=(); t0=$(now_ms)
    start "${psrv}" "${server}" -- server --version "${OCPP}" --security-profile 1
    if wait_ready "${psrv}"; then
        start "${sta1}" "${client}" -- client run --version "${OCPP}" --url "ws://${psrv}:9000/ocpp" --security-profile 1
        if wait_ready "${sta1}"; then
            closed0=$(count_ev "${psrv}" connection-closed)
            one_shot "${VDIR}.dup.bad-credentials" "${client}" "${server}" robustness Heartbeat connect-failed "${psrv}" \
                -v "${WORK}/fixtures:/wrong:ro" -- --security-profile 1 --fixture /wrong/password/${VDIR}/baseline/fixture.json
            [[ -z "${ONE_SHOT_PROBLEM}" ]] || problems+=("the wrong password: ${ONE_SHOT_PROBLEM}")
            sleep 2
            running "${sta1}" || problems+=("the authenticated client run ended")
            [[ $(count_ev "${psrv}" connection-closed) == "${closed0}" ]] || problems+=("the CSMS reported the authenticated connection closed")
            while IFS= read -r line; do problems+=("authenticated connection: ${line}"); done < <(session_calls "${psrv}" "${sta1}")
        else
            problems+=("the authenticated client run did not connect")
        fi
    else
        problems+=("the server did not become ready")
    fi
    record "${VDIR}.dup.bad-credentials" "${client}" "${server}" client robustness "" \
        "$([[ ${#problems[@]} -eq 0 ]] && echo PASS || echo FAIL)" "$(( $(now_ms) - t0 ))" "$(IFS='; '; echo "${problems[*]}")"
    stop_container "${sta1}"; stop_container "${psrv}"
}

# reconnect_loop <client> <server>: a station whose upstream reconnects
# (client.reconnect, contract 0.9: client run --reconnect) keeps its process
# while its transport breaks:
#   reconnect.loop-csms-restart  the CSMS's process restarts (TCP closes); the
#                                station re-dials, and CALLs from both ends
#                                work again within 90 s
#   reconnect.loop-partition     the station's network goes for 20 s (packets
#                                dropped: nothing closes, the connection seems
#                                alive until a timeout); within 90 s after it
#                                comes back CALLs from both ends work, over
#                                the same connection or a new one
reconnect_loop() {
    local client="$1" server="$2" srv="csms-$2-${RUN_ID}" sta="station-$1-${RUN_ID}" problems=() t0 id ok_at back
    if ! declares "${client}" '.client.reconnect == true'; then
        for id in loop-csms-restart loop-partition; do
            record "${VDIR}.reconnect.${id}" "${client}" "${server}" client connectivity "" SKIP_UNSUPPORTED 0 \
                "${client} (client) does not declare reconnect for OCPP ${OCPP}"
        done
        return
    fi
    start "${srv}" "${server}" -- server --version "${OCPP}"
    wait_ready "${srv}" || { record "${VDIR}.reconnect.loop-csms-restart" "${client}" "${server}" client connectivity "" INFRA_ERROR 0 "the server did not become ready"; stop_container "${srv}"; return; }
    start "${sta}" "${client}" -- client run --version "${OCPP}" --url "ws://${srv}:9000/ocpp" --reconnect
    if ! wait_ready "${sta}"; then
        record "${VDIR}.reconnect.loop-csms-restart" "${client}" "${server}" client connectivity "" FAIL 0 "client run --reconnect did not connect"
        stop_container "${sta}"; stop_container "${srv}"; return
    fi
    for id in loop-csms-restart loop-partition; do
        problems=(); t0=$(now_ms); ok_at=""
        if [[ "${id}" == loop-csms-restart ]]; then
            docker exec "${srv}" rm -f "${READY_FILE}" >/dev/null 2>&1
            docker restart -t 0 "${srv}" >/dev/null 2>&1
            wait_ready "${srv}" || problems+=("the server did not become ready after its restart")
        elif [[ "$(jq -r --arg v "${OCPP}" '.versions[$v].server.duplicateIdentity // empty' "${WORK}/caps-${server}.json")" == reject-new ]]; then
            # The re-dial may come while the CSMS still holds the old
            # connection, which its declared policy refuses until it
            # notices the old one dead: its choice, not judged here.
            record "${VDIR}.reconnect.${id}" "${client}" "${server}" client connectivity "" SKIP_UNSUPPORTED 0 \
                "${server} (server) declares duplicateIdentity reject-new: a re-dial during its detection of the cut-off connection is refused by policy"
            continue
        else
            docker network disconnect "${NETWORK}" "${sta}" >/dev/null 2>&1
            docker exec "${srv}" ocpp-interop call --station "${STATION}" ClearCache --payload '{}' --timeout-ms 5000 >/dev/null 2>&1
            sleep 20
            docker network connect "${NETWORK}" "${sta}" >/dev/null 2>&1
        fi
        # Within 90 s of the CSMS (restart) or the network (partition) being
        # back: a check that succeeds only after that does not count.
        back=$(now_ms)
        while (( $(now_ms) - back < 90000 )); do
            if [[ -z "$(session_calls "${srv}" "${sta}")" ]]; then
                (( $(now_ms) - back <= 90000 )) && ok_at=$(( ($(now_ms) - back) / 1000 ))
                break
            fi
            sleep 5
        done
        running "${sta}" || problems+=("client run --reconnect ended: $(docker logs --tail 4 "${sta}" 2>&1 | tr '\n' ' ' | head -c 400)")
        if [[ -z "${ok_at}" ]]; then
            problems+=("no CALLs from both ends within 90 s: $(session_calls "${srv}" "${sta}" | tr '\n' ' ')")
            # What the CSMS saw of the station's connections, for the diagnosis.
            problems+=("the CSMS's last connection events: $(events "${srv}" | jq -R -c 'fromjson? | select((.event // "") | startswith("connection-")) | [.time, .event, .reason // .code // .remote]' 2>/dev/null | tail -6 | tr '\n' ' ')")
            problems+=("the station's: $(events "${sta}" | jq -R -c 'fromjson? | select((.event // "") | startswith("connection-")) | [.time, .event, .reason // .code // .detail]' 2>/dev/null | tail -6 | tr '\n' ' ')")
        fi
        record "${VDIR}.reconnect.${id}" "${client}" "${server}" client connectivity "" \
            "$([[ ${#problems[@]} -eq 0 ]] && echo PASS || echo FAIL)" "$(( $(now_ms) - t0 ))" "$(IFS='; '; echo "${problems[*]}")"
    done
    stop_container "${sta}"; stop_container "${srv}"
}

# session <id> <client> <server> <feature> <server flags...> -- <client run flags...>
# A station that stays connected over the transport the flags set up (the
# run's TLS material is mounted at /tls): two CALLs from the station, two from
# the CSMS. The second message in each direction is the first one a broken
# compression context cannot read. With the feature compression, neither end
# may report that compression was not negotiated.
session() {
    local id="$1" client="$2" server="$3" feat="$4"; shift 4
    local srv="csms-${server}-${RUN_ID}" sta="station-${client}-${RUN_ID}" sflags=() problems=() line t0 ms
    while [[ "$1" != "--" ]]; do sflags+=("$1"); shift; done
    shift
    start "${srv}" "${server}" -v "${WORK}/tls:/tls:ro" -- server --version "${OCPP}" ${sflags[@]+"${sflags[@]}"}
    if ! wait_ready "${srv}"; then
        record "${id}" "${client}" "${server}" client "${feat}" "" INFRA_ERROR 0 "the server did not become ready"
        stop_container "${srv}"; return
    fi
    t0=$(now_ms)
    start "${sta}" "${client}" -v "${WORK}/tls:/tls:ro" -- client run --version "${OCPP}" "$@"
    if wait_ready "${sta}"; then
        while IFS= read -r line; do problems+=("${line}"); done < <(session_calls "${srv}" "${sta}")
        wait_event "${srv}" '.event == "connection-opened" and .station == $s' --arg s "${STATION}" >/dev/null \
            || problems+=("the server reported no connection-opened event")
        if [[ "${feat}" == compression ]]; then
            events "${sta}" | jq -e 'select(.event == "connection-opened") | .compression == false' >/dev/null 2>&1 \
                && problems+=("the station reports that compression was not negotiated")
            events "${srv}" | jq -e 'select(.event == "connection-opened") | .compression == false' >/dev/null 2>&1 \
                && problems+=("the CSMS reports that compression was not negotiated")
        fi
    else
        problems+=("client run did not connect: $(events "${sta}" | jq -r 'select(.event == "connection-failed") | .detail' 2>/dev/null | sed -n 1p)")
    fi
    ms=$(( $(now_ms) - t0 ))
    if [[ ${#problems[@]} -eq 0 ]]; then
        record "${id}" "${client}" "${server}" client "${feat}" "" PASS "${ms}"
    else
        record "${id}" "${client}" "${server}" client "${feat}" "" FAIL "${ms}" "$(IFS='; '; echo "${problems[*]}")"
    fi
    grep -q . < <(events "${srv}" | grep -v '^{') && record "${id}.events.json-lines" "${client}" "${server}" server other "" FAIL 0 "server stdout has lines that are not JSON"
    stop_container "${sta}"; stop_container "${srv}"
}

# relayed_pairing <local controller> <client> <server> (contract 0.8): the
# station connects to the Local Controller, which connects to the CSMS under
# the station's identity (Part 4 chapter 6). Every sample of both ends goes
# through it; the tests are those of a pairing, as v<version>.lc.*, with the
# controller in the result's relay. The controller must relay every message
# (relayed events), propagate a close in both directions, and refuse a
# station when there is no CSMS.
# lc_stations <client> <server> <controller> <station container> <server container>:
# the fixture's edge stations (48 characters, every identifierString
# character) connect through the controller beside the first one; the CSMS
# sees each under its decoded identity, and a CALL to each identity reaches
# that station and no other.
lc_stations() {
    local client="$1" server="$2" rel="$3" sta="$4" srv="$5" id name c t0 problems=() names=() conts=() ids=() i doc
    t0=$(now_ms)
    while IFS=$'\t' read -r name id; do
        c="lcsta-${name}-${RUN_ID}"
        start "${c}" "${client}" -- client run --version "${OCPP}" --url "ws://${rel}:9000/ocpp" --station "${id}"
        if ! wait_ready "${c}"; then
            problems+=("${name}: client run did not connect through the controller")
        elif ! wait_event "${srv}" '.event == "connection-opened" and .station == $s' --arg s "${id}" >/dev/null; then
            problems+=("${name}: the CSMS reported no connection-opened for ${id}")
        fi
        names+=("${name}"); conts+=("${c}"); ids+=("${id}")
    done < <(jq -r '.stations[1:][] | [(if (.id | length) == 48 then "max-length" else "special-characters" end), .id] | @tsv' "${FIXTURE}")
    record "${VDIR}.lc.stations" "${client}" "${server}" client connectivity "" \
        "$([[ ${#problems[@]} -eq 0 ]] && echo PASS || echo FAIL)" "$(( $(now_ms) - t0 ))" "$(IFS='; '; echo "${problems[*]}")"
    # Routing: a CALL to each identity, the first station included, arrives
    # at that station only.
    problems=(); t0=$(now_ms)
    names+=("first"); conts+=("${sta}"); ids+=("${STATION}")
    for i in "${!ids[@]}"; do
        running "${conts[i]}" || continue
        doc=$(docker exec "${srv}" ocpp-interop call --station "${ids[i]}" ClearCache --payload '{}' --timeout-ms 10000 2>/dev/null)
        jq -e '.ok' <<<"${doc}" >/dev/null 2>&1 || { problems+=("${names[i]}: ClearCache to ${ids[i]}: ${doc:0:160}"); continue; }
        events "${conts[i]}" | jq -e 'select(.event == "call-received" and .action == "ClearCache")' >/dev/null 2>&1 \
            || problems+=("${names[i]}: the station reported no call-received ClearCache")
    done
    # Each station got exactly its own ClearCache (the first one may have had
    # more from the fixture samples before; only the edge stations count).
    for i in "${!conts[@]}"; do
        [[ "${names[i]}" == first ]] && continue
        local got
        got=$(events "${conts[i]}" | jq -s '[.[] | select(.event == "call-received" and .action == "ClearCache")] | length' 2>/dev/null)
        [[ "${got:-0}" == 1 ]] || problems+=("${names[i]}: ${got:-0} ClearCache CALLs received, want 1")
    done
    record "${VDIR}.lc.routing" "${client}" "${server}" server connectivity ClearCache \
        "$([[ ${#problems[@]} -eq 0 ]] && echo PASS || echo FAIL)" "$(( $(now_ms) - t0 ))" "$(IFS='; '; echo "${problems[*]}")"
    for c in "${conts[@]}"; do [[ "${c}" == "${sta}" ]] || stop_container "${c}"; done
}

relayed_pairing() {
    local lc="$1" client="$2" server="$3" srv sta rel name action payload problems ids
    srv="csms-${server}-${RUN_ID}"; sta="station-${client}-${RUN_ID}"; rel="lc-${lc}-${RUN_ID}"
    if ! declares "${client}" '.client.supported == true' || ! declares "${server}" '.server.supported == true'; then
        return
    fi
    BASE_PROFILE=0
    if ! profile "${client}" client 0; then
        profile "${client}" client 1 && profile "${server}" server 1 || return
        BASE_PROFILE=1
    fi
    RELAY="${lc}"
    log "OCPP ${OCPP}: ${client} -> local controller ${lc} -> ${server}$([[ "${BASE_PROFILE}" == 0 ]] || echo " (security profile ${BASE_PROFILE})")"
    start "${srv}" "${server}" -- server --version "${OCPP}"
    if ! wait_ready "${srv}"; then
        record "${VDIR}.lc.connect" "${client}" "${server}" client connectivity "" INFRA_ERROR 0 "the server did not become ready"
        stop_container "${srv}"; RELAY=""; return
    fi
    start "${rel}" "${lc}" -- local-controller --version "${OCPP}" --upstream "ws://${srv}:9000/ocpp"
    if ! wait_ready "${rel}"; then
        record "${VDIR}.lc.connect" "${client}" "${server}" client connectivity "" INFRA_ERROR 0 "the local controller did not become ready"
        stop_container "${rel}"; stop_container "${srv}"; RELAY=""; return
    fi
    start "${sta}" "${client}" -- client run --version "${OCPP}" --url "ws://${rel}:9000/ocpp"
    if ! wait_ready "${sta}"; then
        record "${VDIR}.lc.connect" "${client}" "${server}" client connectivity "" FAIL 0 "client run did not connect through the local controller"
        stop_container "${sta}"; stop_container "${rel}"; stop_container "${srv}"; RELAY=""; return
    fi
    if wait_event "${srv}" '.event == "connection-opened" and .station == $s' --arg s "${STATION}" >/dev/null; then
        record "${VDIR}.lc.connect" "${client}" "${server}" client connectivity "" PASS 0
    else
        record "${VDIR}.lc.connect" "${client}" "${server}" client connectivity "" FAIL 0 \
            "the CSMS reported no connection-opened event for the station's identity"
    fi

    while IFS=$'\t' read -r name action payload; do
        if is_send "${action}"; then
            send_sample "${VDIR}.lc.send.$(kebab "${name}")" "${client}" "${server}" client "${sta}" "${srv}" "${action}" "${payload}"
            continue
        fi
        exchange "${VDIR}.lc.from-station.$(kebab "${name}")" "${client}" "${server}" client "${sta}" "${srv}" "${action}" "${payload}"
    done < <(jq -r '.samples | to_entries[] | select(.value.from == "station") | [.key, .value.action, (.value.payload | tojson)] | join("\t")' "${FIXTURE}")
    while IFS=$'\t' read -r name action payload; do
        if is_send "${action}"; then
            send_sample "${VDIR}.lc.send.$(kebab "${name}")" "${client}" "${server}" server "${srv}" "${sta}" "${action}" "${payload}" --station "${STATION}"
            continue
        fi
        exchange "${VDIR}.lc.from-csms.$(kebab "${name}")" "${client}" "${server}" server "${srv}" "${sta}" "${action}" "${payload}" --station "${STATION}"
    done < <(jq -r '.samples | to_entries[] | select(.value.from == "csms") | [.key, .value.action, (.value.payload | tojson)] | join("\t")' "${FIXTURE}")

    # Through the controller as between the two: messages up to 120 KiB,
    # CALLs crossing, and the edge identities, all at once (one upstream
    # connection per station, Part 4 §6.2; routing by identity).
    message_sizes "${client}" "${server}" "${sta}" "${srv}" "${VDIR}.lc.size"
    crossing "${client}" "${server}" "${sta}" "${srv}" "${VDIR}.lc.crossing"
    lc_stations "${client}" "${server}" "${rel}" "${sta}" "${srv}"

    # Every CALL that passed went through the controller, in its direction.
    problems=""
    ids=$(jq -c --arg v "${OCPP}" --arg c "${client}" --arg s "${server}" --arg l "${lc}" -s '
        [.[] | select(.version == $v and .client.name == $c and .server.name == $s and .relay.name == $l and .status == "PASS"
                      and (.testId | test("\\.lc\\.from-(station|csms)\\.")))
         | {action, direction: (if .initiator == "client" then "northbound" else "southbound" end)}] | unique' "${WORK}/results.jsonl")
    if ! events "${rel}" | jq -s -e --argjson want "${ids}" --arg st "${STATION}" '
        [.[] | select(.event == "relayed" and .station == $st and .messageType == "CALL") | {action, direction}] as $got
        | [$want[] | . as $w | $got | index([$w]) != null] | all' >/dev/null 2>&1; then
        problems="the local controller reported no relayed event for some of the CALLs that passed"
    fi
    record "${VDIR}.lc.relayed" "${client}" "${server}" client connectivity "" "$([[ -z "${problems}" ]] && echo PASS || echo FAIL)" 0 "${problems}"

    # The station closes: the controller closes the CSMS leg (§6.3).
    docker stop -t 15 "${sta}" >/dev/null 2>&1
    if wait_event "${srv}" '.event == "connection-closed" and .station == $s' --arg s "${STATION}" >/dev/null; then
        record "${VDIR}.lc.close-from-station" "${client}" "${server}" client connectivity "" PASS 0
    else
        record "${VDIR}.lc.close-from-station" "${client}" "${server}" client connectivity "" FAIL 0 \
            "the station closed its connection, but the CSMS reported no connection-closed"
    fi
    stop_container "${sta}"

    # The CSMS goes away: the controller closes the station's connection.
    start "${sta}" "${client}" -- client run --version "${OCPP}" --url "ws://${rel}:9000/ocpp"
    if wait_ready "${sta}"; then
        stop_container "${srv}"
        problems="the CSMS went away, but the station's connection stayed open"
        for _ in $(seq 1 $((WAIT_TIMEOUT * 5))); do
            [[ "$(docker inspect -f '{{.State.Running}}' "${sta}" 2>/dev/null)" == true ]] || { problems=""; break; }
            events "${sta}" | jq -e 'select(.event == "connection-closed")' >/dev/null 2>&1 && { problems=""; break; }
            sleep 0.2
        done
        record "${VDIR}.lc.close-from-csms" "${client}" "${server}" client connectivity "" "$([[ -z "${problems}" ]] && echo PASS || echo FAIL)" 0 "${problems}"
    else
        record "${VDIR}.lc.close-from-csms" "${client}" "${server}" client connectivity "" FAIL 0 "client run did not reconnect through the local controller"
    fi
    stop_container "${sta}"; stop_container "${srv}"

    # No CSMS: the controller refuses the station's handshake.
    one_shot "${VDIR}.lc.no-upstream" "${client}" "${server}" connectivity Heartbeat connect-failed "${rel}"
    record "${VDIR}.lc.no-upstream" "${client}" "${server}" client connectivity "" \
        "$([[ -z "${ONE_SHOT_PROBLEM}" ]] && echo PASS || echo FAIL)" "${ONE_SHOT_MS}" "${ONE_SHOT_PROBLEM}"
    grep -q . < <(events "${rel}" | grep -v '^{') && record "${VDIR}.lc.events.json-lines" "${client}" "${server}" server other "" FAIL 0 \
        "local-controller stdout has lines that are not JSON"
    stop_container "${rel}"; RELAY=""
}

# transport <client> <server>: security profiles 2 and 3, and compression.
transport() {
    local client="$1" server="$2" url="csms-$2-${RUN_ID}:9000/ocpp" tls="/tls/${VDIR}"
    if profile "${client}" client 2 && profile "${server}" server 2; then
        session "${VDIR}.tls.profile2" "${client}" "${server}" security-profile-2 \
            --security-profile 2 --tls-dir "${tls}/rsa/server" -- \
            --url "wss://${url}" --security-profile 2 --tls-dir "${tls}/rsa/station"
    else
        record "${VDIR}.tls.profile2" "${client}" "${server}" client security-profile-2 "" SKIP_UNSUPPORTED 0 \
            "security profile 2 is not declared by both ${client} and ${server}"
    fi
    if profile "${client}" client 3 && profile "${server}" server 3; then
        session "${VDIR}.tls.profile3" "${client}" "${server}" security-profile-3 \
            --security-profile 3 --tls-dir "${tls}/ec/server" -- \
            --url "wss://${url}" --security-profile 3 --tls-dir "${tls}/ec/station"
    else
        record "${VDIR}.tls.profile3" "${client}" "${server}" client security-profile-3 "" SKIP_UNSUPPORTED 0 \
            "security profile 3 is not declared by both ${client} and ${server}"
    fi
    if feature "${client}" compression && feature "${server}" compression; then
        session "${VDIR}.compression" "${client}" "${server}" compression -- --url "ws://${url}" --compression
    else
        record "${VDIR}.compression" "${client}" "${server}" client compression "" SKIP_UNSUPPORTED 0 \
            "compression is not declared by both ${client} and ${server}"
    fi
}

# A Reset the fixture's station answers: Hard in 1.6, Immediate in 2.x.
reset_payload() { if [[ "${OCPP}" == 1.6 ]]; then echo '{"type":"Hard"}'; else echo '{"type":"Immediate"}'; fi; }

# Fixtures for the error cases, mounted read-only into the containers. The
# path ends in <version>/baseline/fixture.json, as the fixture rules require.
for v in "${VERSIONS[@]}"; do
    use_version "${v}"
    mkdir -p "${WORK}/fixtures/password/${VDIR}/baseline" "${WORK}/fixtures/callerror/${VDIR}/baseline"
    jq '.stations[0].password = "NotThePassword000001"' "${FIXTURE}" > "${WORK}/fixtures/password/${VDIR}/baseline/fixture.json"
    jq '.answers.csms.Heartbeat = {"callError": {"code": "GenericError", "description": "fixture says no"}}
        | .answers.station.Reset = {"callError": {"code": "GenericError", "description": "fixture says no"}}' "${FIXTURE}" \
        > "${WORK}/fixtures/callerror/${VDIR}/baseline/fixture.json"
    mkdir -p "${WORK}/fixtures/unanswered/${VDIR}/baseline"
    jq --arg s "$(unanswered station)" --arg c "$(unanswered csms)" 'del(.answers.csms[$s]) | del(.answers.station[$c])' "${FIXTURE}" \
        > "${WORK}/fixtures/unanswered/${VDIR}/baseline/fixture.json"
done
# The TLS material of docs/CONTAINER_CONTRACT.md (Transport security), from
# CAs made for this run: RSA keys for profile 2, ECDSA P-256 keys for profile
# 3. The server certificates name every CSMS container.
csms_names=()
for a in "${ADAPTERS[@]}"; do csms_names+=("csms-${a}-${RUN_ID}"); done
for v in "${VERSIONS[@]}"; do
    use_version "${v}"
    { make_pki "${WORK}/tls/${VDIR}/rsa" rsa "${STATION}" "${csms_names[@]}" localhost 127.0.0.1 \
        && make_pki "${WORK}/tls/${VDIR}/ec" ec "${STATION}" "${csms_names[@]}" localhost 127.0.0.1; } \
        || { log "cannot generate the TLS material"; exit 1; }
done
chmod -R a+rX "${WORK}"

log "adapters: ${ADAPTERS[*]} (${VERSION}), OCPP ${VERSIONS[*]}${INTEROP_PAIRS:+, CSMS and version: ${INTEROP_PAIRS}}${FOCUS:+, only the pairings with:${FOCUS}}"
for v in "${VERSIONS[@]}"; do
    use_version "${v}"
    for server in "${ADAPTERS[@]}"; do
        selected "${server}" "${OCPP}" || continue
        for client in "${ADAPTERS[@]}"; do
            in_scope "${client}" "${server}" || continue
            pairing "${client}" "${server}"
        done
        # Contract 0.8: the Local Controllers of this version. Each CSMS
        # behind each controller, with the controller's own station; and,
        # in the shard of the controller's own CSMS, each station through it.
        for lc in "${ADAPTERS[@]}"; do
            declares "${lc}" '.localController.supported == true' || continue
            if declares "${lc}" '.client.supported == true' && in_scope "${lc}" "${server}"; then
                relayed_pairing "${lc}" "${lc}" "${server}"
            fi
            [[ "${server}" == "${lc}" ]] || continue
            for client in "${ADAPTERS[@]}"; do
                [[ "${client}" == "${lc}" ]] && continue
                in_scope "${client}" "${lc}" && relayed_pairing "${lc}" "${client}" "${lc}"
            done
        done
    done
done

# ---- a known bug that no longer shows is a stale entry ----
# Only a bug whose tests ran in a pairing it applies to can be stale
# (OCPP_VERSIONS or the adapter list may leave them out).
while IFS=$'\t' read -r bug_adapter bug_role bug_regex _ bug_text; do
    jq -e --arg re "${bug_regex}" --arg a "${bug_adapter}" --arg r "${bug_role%%@*}" \
        --arg p "$([[ "${bug_role}" == *@* ]] && echo "${bug_role#*@}")" '
        select((.testId | test($re))
               and (($r != "server" and .client.name == $a and ($p == "" or .server.name == $p))
                    or ($r != "client" and .server.name == $a and ($p == "" or .client.name == $p))))' \
        "${WORK}/results.jsonl" >/dev/null 2>&1 || continue
    if [[ -n "${REPORT_DIR:-}" ]]; then
        mkdir -p "${REPORT_DIR}"
        printf '%s\t%s\n' "$(grep -qxF "${bug_text}" "${WORK}/reproduced" && echo reproduced || echo absent)" "${bug_text}" \
            >> "${REPORT_DIR}/known-bugs-seen.tsv"
    fi
    [[ ${#PAIRS[@]} -gt 0 ]] && continue
    if ! grep -qxF "${bug_text}" "${WORK}/reproduced"; then
        fail "known bug of ${bug_adapter} (${bug_role}) did not reproduce: ${bug_text}"
        log "    remove it from tests/known-bugs.tsv; the pin can move to this version"
    fi
done < "${WORK}/active"

# ---- an all-skipped run is not green ----
# A shard may legitimately have nothing to pass; scripts/report-to-results.py
# judges the merged run.
[[ ${#PAIRS[@]} -gt 0 || "${PASS}" -gt 0 ]] || fail "no test passed: this run proves nothing"

# ---- the report ----
REPORT=$(jq -s --arg id "interop-${RUN_ID}" --arg started "${STARTED}" --arg finished "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg producer "ocpp-interop scripts/interop.sh (images ${VERSION})" \
    '{schemaVersion: "1.0", run: {id: $id, started: $started, finished: $finished, producer: $producer}, results: .}' \
    "${WORK}/results.jsonl")
if [[ -n "${REPORT_DIR:-}" ]]; then
    mkdir -p "${REPORT_DIR}"
    printf '%s\n' "${REPORT}" > "${REPORT_DIR}/report-interop.json"
    # A shard's results.json would judge a part of the run: CI derives it after
    # scripts/merge-reports.py.
    if [[ ${#PAIRS[@]} -eq 0 ]]; then
        python3 "${ROOT}/scripts/report-to-results.py" "${REPORT_DIR}/report-interop.json" "${REPORT_DIR}/results.json" \
            || fail "results.json: the run failed (see above)"
    fi
fi
log "results by version, pairing and initiator:"
jq -r '.results | group_by([.version, .client.name, .server.name, .initiator])[]
       | "  \(.[0].version) \(.[0].client.name) -> \(.[0].server.name), initiator \(.[0].initiator): "
         + (group_by(.status) | map("\(.[0].status) \(length)") | join(", "))' <<<"${REPORT}" >&2
finish
