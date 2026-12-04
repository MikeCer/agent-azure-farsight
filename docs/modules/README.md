# Modules

Modules are the only executable diagnostic surface on endpoints. The current catalog includes early read-only module skeletons and an extension sample; production rollout requires schema review, tests, redaction review, and manifest approval.

## V1 module catalog

| Module | Purpose | Risk tier | Notes |
| --- | --- | --- | --- |
| `Get-AppHealthSnapshot` | Early health snapshot for approved application profiles | Low | Built-in skeleton |
| `Get-AppEventSlice` | Early bounded event-log slice collection | Low | Built-in skeleton |
| `Get-AppLogBundle` | Collects a bounded, redacted ZIP of custom application logs from an approved folder with include/exclude filters, time window, tail-lines, redaction, and manifest | Low / Medium by scope | Implemented module |
| `Get-ConfigEvidence` | Early configuration evidence collection | Low | Built-in skeleton |
| `Test-AppConnectivity` | Early connectivity checks to allowlisted endpoints | Low | Built-in skeleton |
| `Get-ServiceStatusSnapshot` | Bounded Windows service inventory with runtime status | Low | Built-in implemented module |
| `Get-AppDiskEvidence` | Sample read-only disk evidence for an allowlisted app profile | Low | Extension sample |

`Get-AppLogBundle` uses artifact kinds `app-log-bundle` for ZIPs and `app-log-bundle-manifest` for manifest-only runs. Its existing redaction is incomplete: connection-string `Pwd` values can remain in collected ZIPs, redaction counts can be incorrect, and failure envelopes omit specific path findings. Do not rely on this module to remove all secrets. A shared redaction workflow has not yet been implemented.

## Module contract

Each module must provide:

- Manifest entry with ID, version, risk tier, timeout, max artifact size, script hash, and schema reference.
- JSON input schema with narrow enums and bounded values.
- PowerShell that performs read-only diagnostics only.
- Result envelope with `schemaVersion`, `moduleId`, `status`, `summary`, `findings`, and optional artifact metadata.
- Tests for validation, redaction, timeout, and failure handling.

## Parameter schema rules

- Prefer enums over free text.
- Use allowlisted paths, profiles, and switches.
- Bound arrays, strings, numbers, and durations.
- Deny script blocks, command strings, wildcards supplied by users, and arbitrary filesystem paths.

## Redaction rules

Redact usernames, tenant IDs where not needed, secrets, tokens, raw certificates, and full local paths unless explicitly approved.

## Known gaps

- Add finalized production module catalog, schema registry link, and module risk review records.
