// SPDX-License-Identifier: MIT
//
// print-capabilities (docs/CAPABILITIES.md). Only what scripts/smoke.sh and
// scripts/interop.sh exercise is declared.

import {
  ADAPTER, ADAPTER_VERSION, CONTRACT_VERSION, SCHEMA_VERSION, UPSTREAM_REVISION, UPSTREAM_VERSION, writeLine,
} from './common.mjs';

export const SUPPORTED_VERSIONS = ['1.6', '2.0.1', '2.1'];

// Per version, what the CSMS sends (CitrineOS's REST message API has an
// endpoint for it, and the self-tests get the station's answer back) and what
// it handles (CitrineOS's answer is the fixture's).
// Per version, what the CSMS sends (CitrineOS's REST message API has an
// endpoint for it, and the self-tests get the station's answer back) and what
// it handles (CitrineOS's answer is the fixture's), as scripts/interop.sh
// found them with the mobilityhouse station. adapters/citrineos/README.md
// says why each action that is left out is.
const V16_HANDLES = [
    'Authorize', 'BootNotification', 'DiagnosticsStatusNotification', 'FirmwareStatusNotification',
    'Heartbeat', 'MeterValues', 'SecurityEventNotification', 'StatusNotification', 'StopTransaction',
  ];
const V16_SENDS = [
    'ChangeAvailability', 'ChangeConfiguration', 'ClearCache', 'ClearChargingProfile', 'DataTransfer',
    'GetCompositeSchedule', 'GetConfiguration', 'GetDiagnostics', 'GetLocalListVersion',
    'RemoteStartTransaction', 'RemoteStopTransaction', 'Reset', 'SendLocalList', 'SetChargingProfile',
    'TriggerMessage', 'UnlockConnector', 'UpdateFirmware',
  ];
const V2_HANDLES = [
    'BootNotification', 'ClearedChargingLimit', 'FirmwareStatusNotification', 'Heartbeat',
    'LogStatusNotification', 'MeterValues', 'NotifyChargingLimit', 'NotifyEVChargingSchedule', 'NotifyEvent',
    'NotifyMonitoringReport', 'NotifyReport', 'PublishFirmwareStatusNotification', 'ReportChargingProfiles',
    'ReservationStatusUpdate', 'SecurityEventNotification', 'StatusNotification', 'TransactionEvent',
  ];
const V201_SENDS = [
    'CertificateSigned', 'ChangeAvailability', 'ClearCache', 'ClearChargingProfile', 'ClearDisplayMessage',
    'ClearVariableMonitoring', 'CostUpdated', 'CustomerInformation', 'DataTransfer', 'DeleteCertificate',
    'GetBaseReport', 'GetChargingProfiles', 'GetDisplayMessages', 'GetInstalledCertificateIds',
    'GetLocalListVersion', 'GetLog', 'GetMonitoringReport', 'GetReport', 'GetTransactionStatus',
    'GetVariables', 'PublishFirmware', 'RequestStartTransaction', 'RequestStopTransaction', 'ReserveNow',
    'Reset', 'SendLocalList', 'SetChargingProfile', 'SetDisplayMessage', 'SetMonitoringBase',
    'SetMonitoringLevel', 'SetNetworkProfile', 'SetVariableMonitoring', 'SetVariables', 'TriggerMessage',
    'UnlockConnector', 'UnpublishFirmware', 'UpdateFirmware',
  ];
const SERVER = {
  '1.6': { sends: V16_SENDS, handles: V16_HANDLES },
  '2.0.1': { sends: V201_SENDS, handles: V2_HANDLES },
  // OCPP 2.1: of the actions 2.1 adds, CitrineOS's message API sends
  // SetDefaultTariff (and NotifyWebPaymentStarted, whose endpoint does not
  // register), and none of the station's that it answers matches the fixture.
  '2.1': { sends: [...V201_SENDS, 'SetDefaultTariff'].sort(), handles: V2_HANDLES },
};

const COMMON_NOTES = [
  'A CSMS only: CitrineOS has no charging station. client exits 5 after the usage checks.',
  'CitrineOS is an application and answers every CALL from a station itself. The fixture decides only what CitrineOS takes from its data: the stations it accepts, their Basic authentication passwords (SecurityCtrlr.BasicAuthPassword), the id tokens and their status (its Authorizations), the heartbeat interval and the status of its BootNotification answer. handles lists the actions whose answer the self-tests found equal to the fixture\'s.',
  'No fixtureAnswers: an action the fixture does not answer is still answered by CitrineOS (or refused as it decides), not with NotImplemented. No fixtureCallErrors: CitrineOS cannot answer with a chosen CALLERROR; a fixture with a callError answer for the CSMS exits 5.',
  'Not handled (CitrineOS answers otherwise than the fixture): StartTransaction (1.6: CitrineOS numbers transactions itself), DataTransfer (Rejected), Get15118EVCertificate and GetCertificateStatus (Failed: no V2G or OCSP service), NotifyEVChargingNeeds (Rejected), NotifySettlement, VatNumberValidation (Rejected); 2.x Authorize: CitrineOS answers the fixture\'s accepted, blocked and expired tokens as the fixture does, but a token it does not know with Unknown (a valid OCPP 2.x status), where the fixture derives Invalid; NotifyCustomerInformation and NotifyDisplayMessages for a requestId it did not send; SignCertificate (it parses the CSR); the 1.6 Security Whitepaper messages LogStatusNotification, SignCertificate and SignedFirmwareStatusNotification (NotImplemented; it answers SecurityEventNotification from v2.1.0); the 2.1 DER, periodic event stream, NotifyPriorityCharging, PullDynamicScheduleUpdate and GetCertificateChainStatus requests (FormatViolation).',
  'Not sent: actions without an endpoint in CitrineOS\'s message API (1.6 reservations and Security Whitepaper messages; most of what 2.1 adds), and CancelReservation (CitrineOS sends it only for a reservation it made), GetCompositeSchedule in 2.x (its endpoint fails with HTTP 500), InstallCertificate (its endpoint refuses the fixture\'s certificate), SignedUpdateFirmware (1.6, HTTP 500).',
  'compression: the CSMS accepts permessage-deflate (CitrineOS\'s ws server, perMessageDeflate); there is no station role.',
  'duplicateIdentity reject-new: CitrineOS refuses (HTTP 401) a second connection for an identity that is connected (its ConnectedStationFilter, run by Authenticator.authenticate at the upgrade, packages/ocpp/src/transport/network-connection/authenticator/connected-station-filter.ts, while its connection cache holds the identity), and the adapter reports it as connection-rejected with reason authentication. The cache entry lives until CitrineOS handles the close of the old connection, or until it expires (3 ping intervals, 180 s; refreshed at each ping): a connection lost without a close holds the identity until CitrineOS\'s keepalive finds it dead (WebsocketNetworkConnection._ping: with the adapter\'s pingInterval of 60 s, a ping 60 s after the last pong, the first one 60 to 120 s after the connection opened, and 60 s to wait for its pong), so a station that re-dials sooner is refused until then. WebsocketNetworkConnection._onConnection also replaces (terminates) an old connection it still holds when a new one passes the filter, which happens only once the cache entry has expired.',
  'largeMessages: CitrineOS\'s ws WebSocketServer sets no maxPayload (websocket-network-connection.ts, _createAndStartWebsocketServer), so ws 8.21.3\'s default of 100 MiB applies.',
  'call sends through CitrineOS\'s REST message API (/ocpp/<version>/<module>/<action>) with a callback URL; an action without an endpoint is unsupported (exit 5). CitrineOS has one outstanding CALL per station, and gives it up only after its own timeout, timeouts.maxCallLengthSeconds (20 s by default, packages/types/src/config/types.ts; one setting for every CALL, which the adapter cannot set per call): --timeout-ms ends the call, but the next CALL to that station waits for CitrineOS\'s timeout (callTimeoutSeconds).',
  'With security profile 3 CitrineOS requires the client certificate\'s CommonName to equal the station\'s serial number once a BootNotification has told it one (the identity before that).',
  'The container runs PostgreSQL (PostGIS) and RabbitMQ, which CitrineOS needs, next to it; the server takes several seconds to become ready.',
];

// CitrineOS's timeouts.maxCallLengthSeconds, which the adapter leaves at its default.
export const CALL_TIMEOUT_SECONDS = 20;

export function capabilities() {
  const versions = {};
  for (const version of SUPPORTED_VERSIONS) {
    versions[version] = {
      client: { supported: false, sends: [], handles: [] },
      server: {
        supported: true, sends: SERVER[version].sends, handles: SERVER[version].handles, duplicateIdentity: 'reject-new',
        callTimeoutSeconds: CALL_TIMEOUT_SECONDS,
      },
      features: {
        securityProfiles: [0, 1, 2, 3],
        compression: true,
        send: false,
        callResultError: false,
        fixtureCallErrors: false,
        fixtureAnswers: false,
        messageIds: true,
        largeMessages: true,
      },
      notes: COMMON_NOTES,
    };
  }
  return {
    schemaVersion: SCHEMA_VERSION,
    adapter: ADAPTER,
    adapterVersion: ADAPTER_VERSION,
    contractVersion: CONTRACT_VERSION,
    upstream: {
      name: 'CitrineOS core',
      repository: 'https://github.com/citrineos/citrineos-core',
      version: UPSTREAM_VERSION,
      revision: UPSTREAM_REVISION,
      license: 'Apache-2.0',
      language: 'TypeScript',
      independentEngine: true,
    },
    versions,
  };
}

export function printCapabilities() {
  writeLine(capabilities());
}
