# ADR-0006 • Broker-managed skill files

Status pending review, 2026-12-26

## Context

A broker needs exact Markdown bytes, YAML lists and conditional replacement.
The note index and the tolerant Agent Skills reader serve different contracts.

## Decision

Use a dedicated skills folder, selected explicitly outside linked vaults.
This is a broker data exchange, never a source of notes or a harness delivery.
Use Yams 6.2.2 (MIT, including libyaml) in ContextStore for parsing only.
Keep the original bytes. Reject ambiguous keys and unsupported structures.
The broker owns Google authorization and tool execution.

## Consequences

SwiftPM needs network access on first resolve. Track upstream parser fixes.
The folder grants access to every skill in it. Never select a private vault.
Drive uses a short-lived access token supplied by the broker.

## Alternatives considered

A line parser cannot reliably distinguish malformed YAML, quoted strings,
nested extensions and lists. Serializing parsed values loses exact revisions.

## Verification

Temporary-folder, malformed YAML, stdio tool and simulated HTTP tests.
Live Drive conditional writes still require verification with consent.
