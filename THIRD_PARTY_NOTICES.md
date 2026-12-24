# Third-party notices

## What is licensed how

| Part | Licence |
|---|---|
| This repository (adapters, scripts, fixtures, schemas, documentation) | MIT, see [LICENSE](LICENSE) |
| Upstream OCPP implementations and their dependencies inside the images | their own licences, listed below per image |
| `own/go-ocpp/` (links go-ocpp) | MIT |
| OCA specifications and JSON schemas | CC BY-ND 4.0; **not committed** to this repository. The `mobilityhouse` image contains the OCA JSON schemas the ocpp package ships, and the `cbsigma` binary the OCA schemas, WSDLs and appendix CSV files cB-Sigma/ocpp embeds (its `oca/`, with attribution and checksums), unmodified, as part of those packages. The `ocppkit` and `seanlee` binaries have none: ocpp-kit and seanlee0923/ocpp generate their code (and, for seanlee0923/ocpp, the validation) from the schemas |

Each image carries the full licence texts under `/licenses/<component>/`,
this file as `/licenses/THIRD_PARTY_NOTICES.md`, and this repository's
licence as `/licenses/ocpp-interop/LICENSE`. Base images (Debian, Ubuntu,
Python, Eclipse Temurin) carry their own notices in their usual places.

## `ocpp-interop-otfabric`

OT Fabric's own stack, not a reference and not part of a release
(`own/go-ocpp/README.md`). Base images `golang:1.27.2-trixie` (build) and
`debian:trixie-slim` (runtime).

| Component | Version | Licence | Source |
|---|---|---|---|
| go-ocpp | latest release when built | MIT | https://github.com/otfabric/go-ocpp |
| coder/websocket | the version go-ocpp's go.mod requires | ISC | https://github.com/coder/websocket |
| Go standard library | 1.27.2 | BSD-3-Clause | https://go.dev |
| Adapter | this repository, `own/go-ocpp/` | MIT | https://github.com/otfabric/ocpp-interop |

`/licenses/BUNDLED-MODULES.txt` in the image lists every module in the binary.

## `ocpp-interop-mobilityhouse`

Base image `python:3.14.8-slim-trixie` (Debian trixie, CPython 3.14.8).

| Component | Version | Licence | Source |
|---|---|---|---|
| ocpp (The Mobility House) | 2.2.0 | MIT | https://github.com/mobilityhouse/ocpp |
| OCA OCPP JSON schemas (inside the ocpp package: 1.6, 2.0.1, 2.1) | as shipped by ocpp 2.2.0 | CC BY-ND 4.0, © Open Charge Alliance; unmodified | https://openchargealliance.org |
| websockets | 17.2 | BSD-3-Clause | https://github.com/python-websockets/websockets |
| jsonschema | 4.26.0 | MIT | https://github.com/python-jsonschema/jsonschema |
| jsonschema-specifications | 2025.9.1 | MIT | https://github.com/python-jsonschema/jsonschema-specifications |
| referencing | 0.37.0 | MIT | https://github.com/python-jsonschema/referencing |
| rpds-py | 2026.9.1 | MIT | https://github.com/crate-py/rpds |
| attrs | 26.1.0 | MIT | https://github.com/python-attrs/attrs |
| CPython | 3.14.8 | PSF-2.0 | https://www.python.org |

## `ocpp-interop-chargetime`

Base image `eclipse-temurin:25.0.4.1_1-jre-noble` (Ubuntu noble, Eclipse
Temurin JRE 25, GPL-2.0 with the Classpath Exception).

| Component | Version | Licence | Source |
|---|---|---|---|
| Java-OCA-OCPP: ocpp16j, ocpp16, ocpp2, ocpp-json, ocpp-common (ChargeTimeEU) | 2.0 | MIT | https://github.com/ChargeTimeEU/Java-OCA-OCPP |
| Java-WebSocket | 1.6.0 | MIT | https://github.com/TooTallNate/Java-WebSocket |
| Gson | 2.13.2 | Apache-2.0 | https://github.com/google/gson |
| error_prone_annotations | 2.41.0 | Apache-2.0 | https://github.com/google/error-prone |
| jsr305 (com.google.code.findbugs) | 3.0.2 | Apache-2.0 | http://findbugs.sourceforge.net (code.google.com/p/jsr-305) |
| jaxb-api (javax.xml.bind) | 2.3.1 | CDDL-1.1 or GPL-2.0 with the Classpath Exception | https://github.com/javaee/jaxb-spec |
| javax.activation-api | 1.2.0 | CDDL-1.1 or GPL-2.0 with the Classpath Exception | https://github.com/javaee/activation |
| SLF4J API and SLF4J Simple | 2.0.17 | MIT | https://www.slf4j.org |

## `ocpp-interop-lorenzodonini`

Base image `debian:trixie-slim` (Debian trixie). One statically linked Go
binary (built with Go 1.27.2); `/licenses/BUNDLED-MODULES.txt` lists the
modules in it, as `go version -m` reports them.

| Component | Version | Licence | Source |
|---|---|---|---|
| ocpp-go (lorenzodonini) | v0.19.0 | MIT | https://github.com/lorenzodonini/ocpp-go |
| gorilla/websocket | v1.5.3 | BSD-2-Clause | https://github.com/gorilla/websocket |
| gorilla/mux | v1.8.1 | BSD-3-Clause | https://github.com/gorilla/mux |
| go-playground/validator (gopkg.in/go-playground/validator.v9) | v9.30.0 | MIT | https://github.com/go-playground/validator |
| go-playground/universal-translator | v0.16.0 | MIT | https://github.com/go-playground/universal-translator |
| go-playground/locales | v0.12.1 | MIT | https://github.com/go-playground/locales |
| leodido/go-urn | v1.1.0 | MIT (the module has no licence file; the text in `/licenses` is the one the project added with v1.2.0) | https://github.com/leodido/go-urn |
| relvacode/iso8601 | v1.6.0 | MIT | https://github.com/relvacode/iso8601 |
| Go standard library and runtime | 1.27.2 | BSD-3-Clause | https://go.dev |

## `ocpp-interop-everest`

Base image `debian:trixie-slim` (Debian trixie), whose OpenSSL 3, SQLite 3,
zlib, zstd and C++ runtime the executable links dynamically. One executable
built from source, and libwebsockets as a shared library;
`/licenses/BUNDLED.txt` lists every source by tag and commit.

| Component | Version | Licence | Source |
|---|---|---|---|
| libocpp (EVerest, `lib/everest/ocpp` of everest-core) | everest-core 2026.10.1 (libocpp 0.31.1) | Apache-2.0 | https://github.com/EVerest/everest-core |
| EVerest liblog, everest-date, libtimer, everest-util, everest-sqlite, libevse-security (`lib/everest/log`, `date`, `timer`, `util`, `sqlite`, `evse_security`) | everest-core 2026.10.1 | Apache-2.0 | https://github.com/EVerest/everest-core |
| WebSocket++ `uri.hpp` and `base64.hpp` (bundled in libocpp's `3rd_party/websocketpp_utils`) | as bundled | BSD-3-Clause (the licence is in the headers) | https://github.com/zaphoyd/websocketpp |
| libwebsockets | 5.0.0 | MIT (some bundled sources BSD-3-Clause, BSD-2-Clause; see its LICENSE) | https://github.com/warmcat/libwebsockets |
| nlohmann/json | 3.12.0 | MIT | https://github.com/nlohmann/json |
| json-schema-validator (pboettch) | 2.4.1 | MIT | https://github.com/pboettch/json-schema-validator |
| date (Howard Hinnant) | 3.0.5 | MIT | https://github.com/HowardHinnant/date |
| rapidyaml (ryml), with its bundled copy of c4core | 0.16.0 | MIT | https://github.com/biojppm/rapidyaml |
| debugbreak (bundled in rapidyaml's c4core) | as bundled | BSD-2-Clause (the licence is in the header) | https://github.com/scottt/debugbreak |
| fast_float (bundled in rapidyaml's c4core) | as bundled | MIT (fast_float is MIT, Apache-2.0 or BSL-1.0; the bundled header carries the MIT notice) | https://github.com/fastfloat/fast_float |
| Boost (log and the libraries it uses: thread, filesystem, regex, chrono, atomic; Debian's static libraries) | 1.83 | BSL-1.0 | https://www.boost.org |

## `ocpp-interop-citrineos`

Base image `node:24.16.0-bookworm-slim` (Debian bookworm, Node.js 24.16.0).
CitrineOS is built from its release tag and deployed with its production
npm dependencies, each installed by version and integrity hash from the
release's `pnpm-lock.yaml`. `/licenses/BUNDLED-PACKAGES.txt` lists every npm
package in the image; `/licenses/node_modules/<package>@<version>/` holds its
licence files, and `/licenses/node_modules/WITHOUT-LICENSE-FILE.txt` names the
few that ship none, with the licence their `package.json` declares. They are
under permissive licences (MIT, ISC, Apache-2.0, BSD, 0BSD, BlueOak-1.0.0,
Unlicense, MIT-0; three are dual-licensed BSD-3-Clause or GPL-2.0, used
under BSD-3-Clause). PostgreSQL, PostGIS and RabbitMQ are Debian's packages;
their copyright files are in `/licenses/debian/`, and the source of each is
in the Debian archive (bookworm).

| Component | Version | Licence | Source |
|---|---|---|---|
| CitrineOS core (`@citrineos/ocpp-server`, `ocpp`, `base`, `dal`, `types`) | v2.1.0 | Apache-2.0 | https://github.com/citrineos/citrineos-core |
| npm dependencies of CitrineOS (fastify, sequelize, pg, amqplib, ws, ajv, awilix, tslog, the AWS and Google Cloud storage clients and others) | as locked by the release | their own permissive licences, listed in `/licenses` | https://www.npmjs.com |
| Node.js | 24.16.0 | MIT (bundled third-party code under its own licences, see its LICENSE) | https://nodejs.org |
| PostgreSQL | 15.19 (Debian 15.19-0+deb12u1) | PostgreSQL License | https://www.postgresql.org |
| PostGIS | 3.3.2 (Debian 3.3.2+dfsg-1+b1) | GPL-2.0-or-later | https://postgis.net |
| RabbitMQ | 3.10.8 (Debian 3.10.8-1.1+deb12u1) | MPL-2.0 | https://www.rabbitmq.com |
| Erlang/OTP | 25.2.3 (Debian 1:25.2.3+dfsg-1+deb12u4) | Apache-2.0 | https://www.erlang.org |

## `ocpp-interop-cbsigma`

Base image `debian:trixie-slim` (Debian trixie). One statically linked Go
binary (built with Go 1.27.2); `/licenses/BUNDLED-MODULES.txt` lists the
modules in it, as `go version -m` reports them, and `/licenses` holds their
licence and NOTICE files.

| Component | Version | Licence | Source |
|---|---|---|---|
| cB-Sigma/ocpp | v0.2.0 | Apache-2.0 (with a NOTICE file), except its embedded `oca/` files | https://github.com/cB-Sigma/ocpp |
| OCA OCPP 1.6, 2.0.1 and 2.1 JSON schemas, OCPP-S 1.6 WSDLs and appendix CSV files, embedded unmodified in cB-Sigma/ocpp | as its `oca/` | CC BY-ND 4.0 (Open Charge Alliance) | https://openchargealliance.org |
| cB-Sigma/jsonschema | v0.3.0 | Apache-2.0 (with a NOTICE file) | https://github.com/cB-Sigma/jsonschema |
| coder/websocket | v1.8.15 | ISC | https://github.com/coder/websocket |
| santhosh-tekuri/jsonschema | v6.0.3 | Apache-2.0 | https://github.com/santhosh-tekuri/jsonschema |
| go-jose | v4.1.4 | Apache-2.0 | https://github.com/go-jose/go-jose |
| golang.org/x/net | v0.59.0 | BSD-3-Clause | https://go.googlesource.com/net |
| golang.org/x/text | v0.42.0 | BSD-3-Clause | https://go.googlesource.com/text |
| Go standard library and runtime | 1.27.2 | BSD-3-Clause | https://go.dev |

## `ocpp-interop-ocppkit`

Base image `debian:trixie-slim` (Debian trixie). One Rust binary (built with
Rust 1.99.1), linked statically against its crates;
`/licenses/BUNDLED-CRATES.txt` lists every crate in it with the licence its
Cargo.toml declares, and `/licenses/<crate>-<version>/` holds its licence
files (`LICENSE-DECLARED` for the two crates that ship none: uuid-simd and
vsimd, both MIT). Build scripts and procedural macros run at build time only
and are not in the binary.

| Component | Version | Licence | Source |
|---|---|---|---|
| hupe1980/ocpp-kit | 0.13.0 | MIT OR Apache-2.0 | https://github.com/hupe1980/ocpp-kit |
| tokio | 1.54.1 | MIT | https://github.com/tokio-rs/tokio |
| rustls | 0.23.49 | Apache-2.0 OR ISC OR MIT | https://github.com/rustls/rustls |
| aws-lc-rs, aws-lc-sys (AWS-LC, the crypto provider of rustls) | 1.20.0, 0.48.0 | ISC AND (Apache-2.0 OR ISC); aws-lc-sys also Apache-2.0, MIT and BSD-3-Clause parts | https://github.com/aws/aws-lc-rs |
| rustls-webpki, untrusted | 0.103.16, 0.9.0 | ISC | https://github.com/rustls/webpki |
| webpki-roots | 1.0.11 | CDLA-Permissive-2.0 | https://github.com/rustls/webpki-roots |
| serde, serde_json | 1.0.229, 1.0.157 | MIT OR Apache-2.0 | https://github.com/serde-rs |
| jsonschema | 0.33.0 | MIT | https://github.com/Stranger6667/jsonschema |
| regex, aho-corasick, memchr | 1.13.1, 1.1.5, 2.8.3 | MIT OR Apache-2.0; Unlicense OR MIT | https://github.com/rust-lang/regex |
| x509-parser, der-parser | 0.17.0, 10.0.0 | MIT OR Apache-2.0 | https://github.com/rusticata/x509-parser |
| ICU4X crates (icu_*, zerovec, yoke and others, through idna) | 2.x | Unicode-3.0 | https://github.com/unicode-org/icu4x |
| subtle | 2.6.1 | BSD-3-Clause | https://github.com/dalek-cryptography/subtle |
| foldhash | 0.2.0 | Zlib | https://github.com/orlp/foldhash |
| other crates (listed in `/licenses/BUNDLED-CRATES.txt`) | as locked in `adapters/ocppkit/Cargo.lock` | MIT, Apache-2.0 or both | https://crates.io |
| Rust standard library | 1.99.1 | MIT OR Apache-2.0 | https://github.com/rust-lang/rust |

## `ocpp-interop-seanlee`

Base image `debian:trixie-slim` (Debian trixie). One statically linked Go
binary (built with Go 1.27.2); `/licenses/BUNDLED-MODULES.txt` lists the
modules in it, as `go version -m` reports them, and `/licenses` holds their
licence files.

| Component | Version | Licence | Source |
|---|---|---|---|
| seanlee0923/ocpp | v0.11.1 | MIT | https://github.com/seanlee0923/ocpp |
| gorilla/websocket | v1.5.3 | BSD-2-Clause | https://github.com/gorilla/websocket |
| google/uuid | v1.6.0 | BSD-3-Clause | https://github.com/google/uuid |
| Go standard library and runtime | 1.27.2 | BSD-3-Clause | https://go.dev |
