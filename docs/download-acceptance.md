# Download module acceptance

Status: implementation under review; no build or device test has been run in the remote editing workflow.

## Agreed behavior

- Automatic retry only for network failures and timeouts, bounded by existing retry policy and user preference.
- Preserve valid partial files; discard invalid resume state safely.
- Manual line selection; no automatic switching.
- Manage completed files in app; manual export only.
- Resume queued tasks after relaunch, never explicitly paused tasks.
- Local destination and format checks required; playback probe optional. Remote availability and unknown total size are not guaranteed.

## Local validation (Codex)

Use the dev branch. Inspect existing build scripts and regenerate UniFFI bindings for download_eligible before building Swift. Run Rust workspace tests and the Apple project's supported test/build commands. Do not assume generated bindings are already current.

Use authorized synthetic media fixtures and temporary directories. Record PASS/FAIL/BLOCKED with evidence.

| ID | Scenario | Expected |
|---|---|---|
| Q01 | Pause queued task before dispatch | No transfer starts |
| Q02 | Pause active task, then resume | No spurious failure; valid partial retained |
| Q03 | Delete during transfer or retry delay | No resurrection |
| Q04 | Network loss and reconnection | Queued task resumes; bounded retry |
| Q05 | Relaunch with queued and paused tasks | Only queued tasks resume |
| Q06 | Concurrent manual actions in two windows | Latest persisted state wins |
| Q07 | Cancellation returned without task cancellation | No infinite scheduler loop |
| Q08 | Permanent failure | No automatic retry |
| Q09 | Disable retry during backoff | No automatic resume |
| P01 | Invalid/unwritable/full destination | No enqueue; retry available |
| P02 | Unsupported format or web-only route | No offline submission |
| P03 | Supported format, playback probe not run | Submission permitted |
| P04 | Unknown remote size | No capacity guarantee displayed |
| F01 | Valid direct file, known and unknown length | Complete file only |
| F02 | Invalid content range, short or oversized body | No completed record |
| F03 | HTML/JSON/XML response | No completed record |
| F04 | Crash between journal invalidation and new journal | No stale validator reuse |
| F05 | Changed validator or length | Never append mismatched representation |
| F06 | HLS interrupted transfer and separate audio | Consistent local files and playlist |
| F07 | Invalid partial data | Safe cleanup without deleting valid partials |
| U01 | Failure, manual retry, successful completion | No stale error on active/completed item |
| U02 | Existing records and manual export | No regression |
| U03 | Incognito changes during transfer | No new persistent failure reason when disabled |
| U04 | Background expiration and foreground return | No stuck ownership or unintended restart |

## Known open issues

- Remote response validation currently happens during transfer, not a separate network preflight.
- Storage capacity is a basic check, not a full-size reservation.
- Audit network error mapping across Rust and Swift, cancellation ownership, retry races, partial cleanup and crash consistency. Existing tests do not cover all scenarios above.
- Verify generated binding naming and availability; check localization keys and compatibility with existing game downloads and media MIME types.
- Do not mark the module accepted until builds and relevant regression/device tests pass.

## Handoff checklist

Remote changes include Rust unit tests for retry policy, byte ranges, response MIME/prefix, format eligibility, journal reset and batch queue eligibility; Apple package tests cover existing/missing destination directories and regular-file rejection. These tests have not been executed. Run the ParkCore test target on a supported Apple host after generating the binary dependency.

Static compatibility review: no schema migration or new runtime dependency was introduced. Failure history still uses the existing opaque-key UserDefaults store and checks privacy before new persistence; existing history is not automatically erased. Verify incognito transitions, legacy records and manual export locally. No claim of full compatibility is made.

Remaining acceptance blockers: compile and binding generation, full/readonly disk fixtures, end-to-end queue races and crash recovery, actual network-error mapping (media transport currently collapses some failures into Unavailable), and device lifecycle. Fix failures on dev before declaring acceptance. Do not treat the unit tests as evidence of passing integration scenarios.
