# Operations

Robin builds on macOS 14 or newer and Ubuntu 24.04 with the Swift 6.4.2 toolchain. On Ubuntu, install the build prerequisites before the first SwiftPM build:

```sh
sudo apt-get update
sudo apt-get install build-essential pkg-config
```

Robin uses SQLite.swift. On Apple platforms it uses the system SQLite library; on Linux the Swift package builds SQLite from its bundled amalgamation. Linux builds therefore do not need the system SQLite development headers, and the running service does not need a separate SQLite package. The runtime host needs the Swift runtime libraries, but it does not need Node. Production mode requires an HTTPS `PUBLIC_ORIGIN`, persistent `DATA_DIR`, a Base64 `WEB_SECRET` containing at least 32 random bytes, verified sender and editor addresses, and a TLS SMTP relay. Robin requires STARTTLS or implicit TLS and verifies the relay certificate and hostname. Credentials are sent only after TLS is active. SMTP failure does not prevent public pages from serving.

## Local server settings

At startup, Robin reads a `.env` file from the current working directory if one exists, then applies the process environment over it. Set `ROBIN_ENV_FILE` to select another file. The file accepts `KEY=value`, optional `export`, quoted values, and comments; it does not expand variables. A malformed file stops startup with a line number but never prints the value. The `.env` file is ignored by Git. Use it for local project settings. In production, keep secrets outside the application directory: systemd can load a service-specific `EnvironmentFile`, or set `ROBIN_ENV_FILE` to a protected file path.

| Setting | Default | Purpose |
| --- | --- | --- |
| `HOST` | `127.0.0.1` | IPv4 interface to bind. Keep the preview on loopback. |
| `PORT` | `8080` | HTTP port. |
| `PUBLIC_ORIGIN` | `http://<HOST>:<PORT>` | Absolute canonical origin, without credentials, query, or fragment. Production requires HTTPS. |
| `DATA_DIR` | Platform application support in development | Production must set an absolute persistent local directory for `robin.sqlite`. Robin creates it privately. |
| `WEB_ENV` | `development` | Set to `production` to require the production settings below and use SMTP instead of the development inbox. |
| `MAIL_FROM` | `editor@example.test` in development | Required in production. The verified envelope and visible From address. |
| `EDITOR_EMAIL` | `editor@example.test` in development | Required in production. Destination for contact messages. |
| `SMTP_HOST` | Unused in development | Required in production. Relay hostname or IP address. |
| `SMTP_PORT` | `587` with STARTTLS; `465` with implicit TLS | Relay port from 1 through 65535. |
| `SMTP_TLS` | `starttls` | Required encryption mode: `starttls` or `implicit`. Robin does not offer a production plaintext mode. |
| `SMTP_USER`, `SMTP_PASSWORD` | Unset | Optional pair for SMTP AUTH PLAIN. Both must be supplied together. Robin sends them only after TLS succeeds. |

The readiness endpoint checks SQLite. Liveness reports that the process can answer. Neither endpoint exposes database details.

## Request logs

Each parsed request writes one JSON line to standard output with `request_id`, `method`, route template, numeric status, `duration_ms`, and `outcome`. API error envelopes use the same request ID. Logs omit URLs and query strings, headers, cookies, request bodies, email addresses, link proofs, and SMTP credentials.

## Static export settings

`swift run Fieldnotes export --output <directory>` uses the `PUBLIC_ORIGIN` as the canonical origin and does not open the application database or connect to SMTP. Set `LIVE_ORIGIN` when static files and live pages use different origins. Robin rewrites links created with `Link` and Markdown links to live page routes. Leave it unset when one host serves both the static files and the live app routes.

## Build and stage Fieldnotes

Build from the Fieldnotes package while the matching Robin checkout is next to it. Stage the executable and every SwiftPM resource bundle in the same application directory; the `Fieldnotes_Fieldnotes.bundle` contains the Markdown collection. Keep the original source tree out of the runtime host.

```sh
cd /path/to/robin-template
swift build -c release
install -d -o fieldnotes -g fieldnotes /srv/fieldnotes/app
install -o fieldnotes -g fieldnotes .build/release/Fieldnotes /srv/fieldnotes/app/Fieldnotes
cp -R .build/release/*.bundle /srv/fieldnotes/app/
```

The service needs the Swift runtime libraries and SQLite on the target Linux host. Build on the matching Ubuntu architecture. Before installing an upgrade, retain the previous application directory and take a SQLite archive. The Fieldnotes template includes a sample systemd unit that expects `/srv/fieldnotes/app`, `/srv/fieldnotes/data`, and `/etc/fieldnotes/fieldnotes.env`; create those paths with the `fieldnotes` service account. The environment file must set `PUBLIC_ORIGIN`, `DATA_DIR`, `WEB_SECRET`, `MAIL_FROM`, `EDITOR_EMAIL`, and `SMTP_HOST`. Do not store relay secrets in the application directory or backup archive.

The unit file is a deployment starting point. The release checks also ran this unit under systemd 255 in an isolated Ubuntu 24.04 ARM64 container with Swift 6.4.2 runtime libraries installed. The unprivileged service answered its health routes and homepage, and a systemd restart shut it down cleanly and brought it back. This container check does not replace checks on the actual target host.

## Back up a live database

Use the framework's SQLite online backup API. It creates a new archive directory containing `robin.sqlite` and a manifest with the Robin and schema versions. Do not reuse an existing archive path.

```swift
import Foundation
import Robin

@main
struct BackupFieldnotes {
    static func main() async throws {
        let databaseURL = URL(fileURLWithPath: "/srv/fieldnotes/data/robin.sqlite")
        let archiveURL = URL(fileURLWithPath: "/srv/fieldnotes/backups/fieldnotes-2026-11-19")
        let database = try AccountDatabase(at: databaseURL)
        try await database.backup(to: archiveURL)
    }
}
```

Store deployment secrets separately from the archive. Keep backups on protected storage and periodically test them on a different host.

## Restore an archive

Stop the site before restoring. This avoids a running process keeping the old database or its WAL files open. The restore checks the manifest version, SQLite integrity, schema support, and foreign keys before replacing the target database. It stages the replacement and keeps the prior database available if installation fails.

```swift
import Foundation
import Robin

@main
struct RestoreFieldnotes {
    static func main() throws {
        let archive = URL(fileURLWithPath: "/srv/fieldnotes/backups/fieldnotes-2026-11-19")
        let target = URL(fileURLWithPath: "/srv/fieldnotes/data/robin.sqlite")
        try AccountDatabase.restore(archiveAt: archive, to: target)
    }
}
```

Restore preserves accounts and reading history. It invalidates sessions, pending email links, browser challenges, and rate-limit buckets before the site starts. Members must sign in again. Only restore archives from a trusted source.

## Before a public deployment

Keep production behind an HTTPS reverse proxy and restrict the service port to that proxy. Robin validates mail, origin, and secret settings before listening. It does not test SMTP connectivity at startup; a relay outage leaves public reading and health routes available, while a failed send returns a recoverable contact page. Contact is never automatically resent after an ambiguous SMTP result.

Production SMTP uses a 10-second connection and response timeout. Test the relay from the deployed host before accepting visitor mail. The current release evidence includes local authenticated SMTP protocol tests with required STARTTLS and implicit TLS, a trusted test certificate, relay rejection, timeout, and invalid-response checks. A fresh Ubuntu container also ran the Linux release binary as an unprivileged account behind a loopback-only Nginx HTTPS proxy; readiness, the homepage, and the guide catalog returned HTTP 200. `nginx -t` and `systemd-analyze verify` accepted the proxy configuration and sample unit. A separate Ubuntu 24.04 ARM64 container ran the release binary through the sample unit under systemd 255; health routes and the homepage returned HTTP 200, the signed-out dashboard redirected, and a managed restart returned the service to ready. The systemd check used non-production SMTP placeholders and did not verify a public certificate. A real provider relay, a systemd-managed target host, upgrade rollback, and restore onto an independent Linux machine remain release checks.
