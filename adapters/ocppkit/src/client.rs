// SPDX-License-Identifier: MIT
//! `client run` and `client <Action>`: a station, ocpp-kit's
//! transport::Station.

use std::sync::Arc;
use std::time::{Duration, Instant};

use ocpp_kit::Version;
use ocpp_kit::decode::DecodeOptions;
use ocpp_kit::engine::{Backoff, Role};
use ocpp_kit::transport::{BasicAuthPassword, ClientTls, Event, Handle, SecurityProfile, Station};
use serde_json::{Value, json};
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::broadcast;

use crate::control::{self, ControlHandler};
use crate::endpoint::{Endpoint, FixtureHandler};
use crate::fixture::Fixture;
use crate::out::{ResultDoc, event};
use crate::server::{MAX_MESSAGE, close_fields, engine_config};
use crate::{ADAPTER, tls};

pub struct ConnectOptions {
    pub version: String,
    pub base: String,
    pub station: String,
    pub profile: u8,
    pub tls: Option<ClientTls>,
    pub compression: bool,
    pub connect_timeout: Duration,
    /// client run --reconnect (contract 0.9): ocpp-kit's own reconnection
    /// (StationBuilder::reconnect) after the connection is lost.
    pub reconnect: bool,
}

/// The reconnect schedule of --reconnect (OCPP 2.x Part 4 §5.4, ocpp-kit's
/// Backoff): RetryBackOffWaitMinimum 10 s, RetryBackOffRandomRange 5 s,
/// RetryBackOffRepeatTimes 0, so a retry every 10 to 15 s. ocpp-kit's
/// default (10 s, 10 s, 3 doublings) waits up to 90 s between attempts.
const RECONNECT_BACKOFF: Backoff = Backoff {
    wait_minimum: Duration::from_secs(10),
    random_range: Duration::from_secs(5),
    repeat_times: 0,
};

/// Opens the station's connection. The first attempt is the only one: a
/// failure ends the station, with or without --reconnect. With the handle,
/// whether permessage-deflate was negotiated (Event::Connected), or None if
/// the event was not seen, and the subscription that saw it: the events
/// after Event::Connected are still in it, so that a CSMS that closes the
/// connection right after the upgrade (ocpp-go with a duplicate identity)
/// is not missed by a subscription made later.
pub async fn connect(
    opts: ConnectOptions,
    endpoint: Arc<Endpoint>,
    fixture: &Fixture,
) -> Result<(Handle, Option<bool>, broadcast::Receiver<Event>), String> {
    let version: Version = opts.version.parse().expect("checked");
    let mut builder = Station::builder()
        .identity(&opts.station)
        .map_err(|e| format!("identity {:?}: {e}", opts.station))?
        .url(opts.base.clone())
        .versions([version])
        .compression(opts.compression)
        .reconnect(opts.reconnect)
        .backoff(RECONNECT_BACKOFF)
        .decode_options(DecodeOptions::strict().with_max_payload_size(MAX_MESSAGE))
        .engine_config(engine_config(Role::ChargingStation, version))
        .handler(FixtureHandler(endpoint));
    match opts.profile {
        // OCPP 1.6 without the Security Whitepaper; ocpp-kit refuses it for
        // a station that offers a 2.x version (A00.FR.202), checked before.
        0 => builder = builder.security_profile(SecurityProfile::Unsecured),
        1 => builder = builder.security_profile(SecurityProfile::BasicAuth),
        2 => builder = builder.security_profile(SecurityProfile::TlsBasicAuth),
        3 => builder = builder.security_profile(SecurityProfile::TlsClientCertificate),
        _ => {}
    }
    if opts.profile == 1 || opts.profile == 2 {
        let password = BasicAuthPassword::utf8(fixture.password(&opts.station))
            .map_err(|e| format!("password: {e}"))?;
        builder = builder.password(password);
    }
    if let Some(t) = opts.tls {
        builder = builder.tls(t);
    }
    let station = builder.build().map_err(|e| e.to_string())?;
    let handle = station.spawn().map_err(|e| e.to_string())?;
    let mut events = handle.events();
    let deadline = Instant::now() + opts.connect_timeout;
    loop {
        if let Some(ended) = handle.ended() {
            handle.shutdown(Duration::from_millis(100)).await;
            return Err(ended.to_string());
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            handle.shutdown(Duration::from_millis(100)).await;
            return Err(
                "the WebSocket handshake did not complete within --connect-timeout-ms".into(),
            );
        }
        match tokio::time::timeout(left.min(Duration::from_millis(50)), events.recv()).await {
            Ok(Ok(Event::Connected { compressed, .. })) => {
                return Ok((handle, Some(compressed), events));
            }
            Ok(Ok(Event::Disconnected { reason })) => {
                handle.shutdown(Duration::from_millis(100)).await;
                return Err(reason.to_string());
            }
            Ok(Ok(Event::ConnectFailed { error, .. })) => {
                handle.shutdown(Duration::from_millis(100)).await;
                return Err(error.to_string());
            }
            // The event was missed (the channel lagged): the state says so.
            _ if handle.state().connected => return Ok((handle, None, events)),
            _ => {}
        }
    }
}

/// `client <Action>`: connect, send one CALL, print the result document.
pub async fn one_shot(
    opts: ConnectOptions,
    fixture: Arc<Fixture>,
    action: &str,
    payload: Value,
    timeout_ms: u64,
) -> i32 {
    let started = Instant::now();
    let endpoint = Endpoint::new(&opts.version, fixture.clone(), "station", false);
    let station = opts.station.clone();
    let version = opts.version.clone();
    let url = format!("{}/{}", opts.base, opts.station);
    // What the station cannot send is refused before any network access.
    let check = endpoint
        .execute(&station, action, payload.clone(), timeout_ms, None)
        .await;
    if check.err_code == "unsupported" || check.err_code == "invalid-request" {
        crate::out::write_line(&check.to_value(ADAPTER));
        return crate::out::exit_code_of(&check.err_code);
    }
    let mut doc = match connect(opts, endpoint.clone(), &fixture).await {
        Ok((handle, _, _)) => {
            let doc = endpoint
                .execute(&station, action, payload, timeout_ms, Some(handle.clone()))
                .await;
            handle.shutdown(Duration::from_secs(2)).await;
            doc
        }
        Err(e) => ResultDoc::failed(
            &version,
            action,
            payload,
            "connect-failed",
            format!("{url}: {e}"),
        ),
    };
    doc.elapsed_ms = started.elapsed().as_millis();
    crate::out::write_line(&doc.to_value(ADAPTER));
    crate::out::exit_code_of(&doc.err_code)
}

/// `client run`: connect and stay connected.
pub async fn run(
    opts: ConnectOptions,
    fixture: Arc<Fixture>,
    hold_ms: u64,
    ready_file: String,
    control_socket: String,
) -> i32 {
    let mut term = signal(SignalKind::terminate()).expect("signal handler");
    let mut int = signal(SignalKind::interrupt()).expect("signal handler");
    let endpoint = Endpoint::new(&opts.version, fixture.clone(), "station", true);
    let station = opts.station.clone();
    let version = opts.version.clone();
    let offered = opts.compression;
    let reconnect = opts.reconnect;
    let url = format!("{}/{}", opts.base, opts.station);
    let (handle, compressed, mut events) = match connect(opts, endpoint.clone(), &fixture).await {
        Ok(h) => h,
        Err(e) => {
            event(
                "connection-failed",
                Some(&station),
                vec![("url", json!(url)), ("detail", json!(e))],
            );
            event("stopped", None, vec![]);
            return 3;
        }
    };
    endpoint.watch(station.clone(), &handle);
    // Event::Connected says whether permessage-deflate was negotiated; not
    // offered, it was not.
    // Whether the last connection reported is open (--reconnect).
    let up = std::cell::Cell::new(false);
    let opened = |compressed: Option<bool>| {
        up.set(true);
        let compression = match compressed {
            Some(c) => json!(c),
            None if !offered => json!(false),
            None => Value::Null,
        };
        event(
            "connection-opened",
            Some(&station),
            vec![
                ("subprotocol", json!(format!("ocpp{version}"))),
                ("remote", json!(url)),
                ("compression", compression),
            ],
        );
    };
    opened(compressed);
    let control_handle = handle.clone();
    let control_endpoint = endpoint.clone();
    let control_station = station.clone();
    let control_version = version.clone();
    let handler: ControlHandler = Arc::new(move |request| {
        let handle = control_handle.clone();
        let endpoint = control_endpoint.clone();
        let station = control_station.clone();
        let version = control_version.clone();
        Box::pin(async move {
            if let Some(wanted) = &request.station {
                if !wanted.is_empty() && *wanted != station {
                    return ResultDoc::failed(
                        &version,
                        &request.action,
                        request.payload,
                        "not-connected",
                        format!("no open connection for station {wanted:?}"),
                    );
                }
            }
            if !handle.state().connected {
                return ResultDoc::failed(
                    &version,
                    &request.action,
                    request.payload,
                    "not-connected",
                    "the connection is closed",
                );
            }
            endpoint
                .execute(
                    &station,
                    &request.action,
                    request.payload,
                    request.timeout_ms,
                    Some(handle),
                )
                .await
        })
    });
    let control = match control::serve(&control_socket, ADAPTER, handler) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("client: cannot open the control socket {control_socket}: {e}");
            handle.shutdown(Duration::from_secs(1)).await;
            return 3;
        }
    };
    if let Err(e) = std::fs::write(&ready_file, "ready\n") {
        eprintln!("client: cannot write {ready_file}: {e}");
        return 1;
    }
    event(
        "ready",
        Some(&station),
        vec![("version", json!(version)), ("url", json!(url))],
    );

    let lost = async {
        loop {
            match events.recv().await {
                // With --reconnect, ocpp-kit dials again by itself (with
                // RECONNECT_BACKOFF); every connection is reported, and the
                // control socket keeps the same Handle, which follows the
                // station across connections.
                Ok(Event::Disconnected { reason }) if reconnect => {
                    up.set(false);
                    event("connection-closed", Some(&station), close_fields(&reason));
                }
                Ok(Event::Connected { compressed, .. }) if reconnect => opened(Some(compressed)),
                Ok(Event::Disconnected { reason }) => return close_fields(&reason),
                Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                    return vec![("code", Value::Null), ("reason", Value::Null)];
                }
                _ => {}
            }
        }
    };
    let hold = async {
        if hold_ms > 0 {
            tokio::time::sleep(Duration::from_millis(hold_ms)).await;
        } else {
            std::future::pending::<()>().await;
        }
    };
    let was_lost = tokio::select! {
        _ = term.recv() => None,
        _ = int.recv() => None,
        _ = hold => None,
        fields = lost => Some(fields),
    };
    let _ = std::fs::remove_file(&ready_file);
    control.abort();
    if let Some(fields) = was_lost {
        // The CSMS's close frame, when it sent one (DisconnectReason::PeerClosed).
        event("connection-closed", Some(&station), fields);
        event("stopped", None, vec![]);
        return 1;
    }
    handle.shutdown(Duration::from_secs(5)).await;
    // This end closed the connection: ocpp-kit does not report the close
    // frame it sent. With --reconnect, only if a connection was open.
    if up.get() {
        event(
            "connection-closed",
            Some(&station),
            vec![("code", Value::Null), ("reason", Value::Null)],
        );
    }
    event("stopped", None, vec![]);
    0
}

pub fn client_tls(dir: &str, profile: u8) -> Result<ClientTls, String> {
    tls::client_tls(dir, profile)
}
