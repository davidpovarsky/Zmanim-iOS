# Zmanim calendar-day cache repair: verified main backport

## Scope and result

This repair applies to `main` at `b90c78f795e27b2bafbb2b1e81f251de65e2e1ad`, tree `eecb047981ff1a4af88764fab09e20a9a0fa465d`. It is a **main backport**, not a claim that the active product candidate was defective or has passed acceptance. SOURCE-05 owns the isolated branch `source-integrity/zmanim-f798ad97`; the PRO-01 parent owns GitHub publication and review.

Both original failures were reproduced natively before editing. The repaired code passed **34 focused native checks**, plus separate typechecks of the **full, unadapted app and widget Swift source sets** for the repository's iOS 17 minimum using the iPhoneOS 27 SDK. App typechecking emitted a concurrency warning in unchanged `LocationService.swift`; widget typechecking had no diagnostics. No production services, live location/network requests, notifications, simulator, device, signing, merge or release were used.

## Branch qualification

| Branch and exact head | Finding status |
| --- | --- |
| `main` — `b90c78f795e27b2bafbb2b1e81f251de65e2e1ad` | Original app and widget defects reproduced; this isolated backport is verified. |
| `feature/met-weather-widget-paging-eod` — `83c883ba455fd1ede7d754b2f716cda1872faccb` | The original defect is already addressed in inspected source. App reuse checks the selected-zone calendar day and has a rollover path; widget validation checks day coverage and saved-city identity/coordinates/time zone. No mutation or runtime/device acceptance is claimed here. |
| `fix/runtime-widget-notification-validation` — `57fda967f4ba89628da9c66d7adc9985f61755af` | The app retains the same-position/nonempty early-return defect. Its widget adds a day check, but its stale refresh still uses device location/time zone and its snapshot callback still accepts nonempty cached data. This historical branch was inspected only. |

The exact source hashes and qualification are retained in [branch-qualification.json](branch-qualification.json). The feature branch has a richer multi-day, per-location design; do not apply this simpler main backport over that architecture. Its existing source protection is evidence separate from the new main regression results. Product/device gates remain unchanged.

## Repair decisions

The old app skipped loading whenever coordinates were within 100 metres and `todayItems` was nonempty. The old widget repeatedly returned any nonempty saved snapshot. Neither condition checked its selected location's calendar day.

`ZmanCachePolicy` now supplies one Foundation calendar-day policy to both entry points. It uses the selected time zone and Gregorian calendar rather than elapsed 24-hour age or the device's unrelated zone. The app retains same-day reuse, refreshes expired days, and filters successful responses using the clock after the asynchronous fetch. An empty or previous-day response cannot publish a successful new snapshot. On failure, stale or unrelated visible rows are cleared and an error is retained. Widget refresh requests are bounded by the next selected-zone midnight.

Two optional Codable fields identify the location mode and fixed-city query that produced a snapshot. Existing snapshots still decode. Missing provenance is treated as ambiguous: the selected city or current location is resolved before reuse. A known fixed-city snapshot refreshes at its saved coordinates and time zone; changing the configured city resolves that new city. Failed resolution never falls back to device location. These fields do not replace the feature branch's existing `LocationIdentity` architecture.

The widget's live snapshot callback now rejects stale cache and uses demonstration data only in preview context. Timeline failures return an explicit unavailable state and leave saved data and its original timestamp untouched. No production persistence format beyond the two optional fields or notification scheduling policy was changed. `project.yml` already includes the shared source directory in both targets, so no target registration edit is necessary.

## Validation evidence and limits

The focused harness compiles `AppModel.swift` verbatim. To run its widget decision code natively on macOS, it extracts the exact `ZmanEntry` and `ZmanProvider` declarations from the iOS widget file, drops protocol conformance, and replaces only the otherwise-unconstructible `Context` parameter type. Method bodies remain unchanged. The harness records original and extracted-source hashes. Location, HTTP, App Group storage, notification and widget-daemon boundaries are deterministic test doubles; no service is contacted.

The 34 cases exercise same-day reuse, unchanged-location next-day invalidation, selected-zone midnight while the device remains on another day, both DST boundaries, empty caches, fixed-city retention/change/legacy decoding, failed city resolution, failed/empty/stale/mixed fetch results, midnight during a fetch, retry after failure, real-versus-preview snapshots, and refresh scheduling at selected-zone midnight. The source-extraction limitation is explicit; the full unadapted source sets were separately typechecked against iOS.

See [report.json](report.json) and its referenced raw receipts for exact commands, results, toolchain, source hashes and timings. The existing product suite and device acceptance were not duplicated. A Swift 6 language-mode migration of the unchanged location delegate remains separate from this Swift 5-mode project repair.

To reproduce on the existing Apple runner, use fresh build/evidence directories outside the actual source checkout:

```bash
ZMANIM_CHECKOUT="$(git rev-parse --show-toplevel)"
ZMANIM_RUN="$(mktemp -d "${TMPDIR:-/tmp}/zmanim-source-integrity.XXXXXX")"
python3 "$ZMANIM_CHECKOUT/Tests/SourceIntegrity/run.py" \
  --source "$ZMANIM_CHECKOUT" \
  --build "$ZMANIM_RUN/build-cache" \
  --evidence "$ZMANIM_RUN/evidence"
```

For the negative control, restore the pinned baseline into another isolated source directory, copy the three harness files, and run with `--baseline`. The expected two failing assertions then count as successful defect reproduction, not as product passes. Raw iOS typecheck commands are retained in `raw/evidence/ios-typecheck.json`.

## Preservation and rollback

Before editing, all **31 tracked files and their modes** were captured from authenticated, immutable GitHub blobs. Their Git blob IDs were independently recomputed. A compressed archive was restored into a separate directory; every byte hash and executable mode matched. Staging the restored files produced the exact baseline Git tree above. The archive SHA-256 is `710b29e07047b94525ebabe72e2490a53bfcb0e95ddaacbe528152e5ac64571a`.

The local synthetic baseline commit `3223b13a4659dc9ede075b05a3657c0e089fca36` records that exact tracked tree for isolated editing. **It does not preserve the original Git history or refs, unknown dirty workspaces, untracked files, or build artifacts.** No known original checkout was modified or retired. The detailed restore receipt is [raw/preservation/restore-receipt.json](raw/preservation/restore-receipt.json).

GCP source lives at `/mnt/development/sqc-runs/conv-f798ad9722874d4bb242a6a119c5eb8a/source-05/zmanim/source`. Native source, build cache and evidence are separate siblings under `/Users/m1/builds/zmanim-b90c78f-source05-f798ad97/`. The parent must verify destination `main` still matches the recorded base before publishing the scoped files in a separate draft PR. Final commit and tree identifiers belong in the external publication handoff, avoiding self-referential commit metadata.

If rollback is required after integration, create a branch from the current integration head and revert the published repair commit. Preserve later work, review conflicts, rerun the relevant focused checks, and retain the evidence. Do not reset a shared checkout or remove stored snapshots. A revert restores the known main-branch defects and should be assessed accordingly.
