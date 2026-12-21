# Routing Rules Specification

## Purpose

Defines management and application of routing rules: how the user defines domain/IP-based
traffic rules, how one global rule table is applied to every connection, and how that table
shapes per-connection routing decisions.

## Requirements

### Requirement: Routing profile library
The app SHALL keep a version-2 library of named routing tables in the kernel-owned
`documents/route_object.json` (`{version, name, profiles[], revision}`). The active
table is chosen by the `current_route_id` setting (default 1, first profile when
unmatched); every build uses that table. Go is the ongoing writer of the document
(`writeRouteObject` / `restoreRouteObject`); Dart `route_documents.dart` is the
declared bus-offline backup-restore fallback writer. The retired
`global_route_rules.json` single table is not read or written.

#### Scenario: One active table for every configuration
- **WHEN** the user opens the Routing screen
- **THEN** the app shows the active table from the profile library, and every configuration uses that table

#### Scenario: No legacy document fallback
- **WHEN** `route_object.json` is absent (a fresh install, or an upgrade that
  carried the retired `global_route_rules.json` document)
- **THEN** the app starts from the built-in `defaultRouteObject` (7 rules: sniff,
  DNS hijack-dns, DNS-inbound reject, UDP/443 QUIC reject, private-IP direct,
  private-domain direct, China direct; no `resolve` rule and no AI rule); a
  version-1 document is read as a single "Default" profile and migrated to
  version 2 on startup

### Requirement: Routing rule definition
The app SHALL let the user create routing rules that match traffic by domain lists, IP CIDR
lists, ports, protocols, network types and rule-set references, and assign each matched
rule an outbound action (proxy, direct, block) chosen from available outbounds.

#### Scenario: Domain rule to direct
- **WHEN** the user adds a rule matching a domain to Direct and starts the VPN
- **THEN** traffic to that domain bypasses the proxy

### Requirement: Rule ordering
Routing decisions SHALL evaluate rules in the user-defined order and apply the first
matching rule. The stored `rule_order` is the visible order.

#### Scenario: Overlapping rules
- **WHEN** two rules both match a destination but assign different actions
- **THEN** the earlier rule in the list determines the action

#### Scenario: Reorder persists
- **WHEN** the user drags a rule to a new position
- **THEN** the stored order matches the visible order and the router evaluates it that way

### Requirement: Rule set references
Routing rules SHALL be able to reference external rule sets, and the app SHALL report
unresolvable rule set references as configuration errors rather than silently ignoring
them.

#### Scenario: Missing rule set
- **WHEN** a rule references a rule set that cannot be resolved at connection start
- **THEN** the app surfaces a routing configuration error

### Requirement: Rule editing surface
The single table SHALL be editable on the Routing screen with search, drag ordering,
bulk text add, delete with undo and per-rule disable. A single-rule editor presents the
rule's fields; saving replaces the whole table atomically. There is no import of rules
from external files, share links or JSON fragments.

#### Scenario: Atomic save
- **WHEN** the user saves the rule table
- **THEN** the kernel writes the whole table through one versioned, atomic document write

### Requirement: Backup scope
A backup carries the `route_object` table — the version-2 profile library read from
`documents/route_object.json`. Containers produced by an older build (with retired
`route_profiles` / `route_rules` / `global_route_rules` tables) are not merged: their
per-table rules are ignored, and a container without the `route_object` table leaves the
live document untouched.
