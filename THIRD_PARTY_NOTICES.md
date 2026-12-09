# Third-party notices

Breyta Shell links against the following Microsoft crates. All are dual
licensed under MIT OR Apache-2.0 and are Copyright (c) Microsoft Corporation.

| Crate | Version | Licence | Purpose |
|---|---|---|---|
| `windows` | 0.62.2 | MIT OR Apache-2.0 | Win32, COM, shell, and OLE Automation bindings |
| `windows-core` | 0.62.2 | MIT OR Apache-2.0 | COM interface traits, `GUID`, `HRESULT`, `BSTR`, `PWSTR` |
| `windows-strings` | 0.5.1 | MIT OR Apache-2.0 | `BSTR`, `PCWSTR`, `PWSTR` types (transitive) |
| `windows-result` | 0.4.1 | MIT OR Apache-2.0 | `HRESULT` and `Error` (transitive) |
| `windows-implement` | 0.60.2 | MIT OR Apache-2.0 | `#[implement]` macro for COM interfaces (transitive, build time) |
| `windows-interface` | 0.59.3 | MIT OR Apache-2.0 | Interface macro support (transitive, build time) |
| `windows-link` | 0.2.1 | MIT OR Apache-2.0 | Raw linking support (transitive) |
| `windows-threading` | 0.2.1 | MIT OR Apache-2.0 | Threading helpers (transitive) |
| `windows-collections`, `windows-future`, `windows-numerics` | 0.3.x / 0.3.x / 0.3.x | MIT OR Apache-2.0 | Pulled in by the `windows` crate feature set (transitive) |
| `syn`, `quote`, `proc-macro2`, `unicode-ident` | build time | MIT OR Apache-2.0 | Procedural macro dependencies (transitive, build time) |

There are no runtime dependencies other than the ones above, and no crates that
perform networking, telemetry, or crash reporting.

Run `cargo tree` to reproduce this list for a given build.
