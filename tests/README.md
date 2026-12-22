# tests

Tests have been AI-Generated. Pester 5 tests for PSGraphToolbox. Every test asserts an outcome that can fail, the suite runs offline in about 20 seconds on Windows PowerShell 5.1 and PowerShell 7, and the riskiest code (functions that change tenant state, delta sync, request building) is covered. `utils\build.ps1` runs the offline suite before it creates the package (`-RunIntegration` adds the live tests).

## How to run (quick start)

1. Open PowerShell (5.1 or 7) in the repository root.
2. Make sure Pester 5.5+ and `Microsoft.Graph.Authentication` are installed (`Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser`).
3. Run the offline suite:

   ```powershell
   .\tests\Invoke-Tests.ps1 -BuildFromSource
   ```

   Expected result: about 20-30 seconds, `Tests Passed: 423, Failed: 0`, exit code 0. No Graph connection is needed.
4. Optional: `-KnownBugs` shows which known defects still reproduce, `-Integration` runs the live read-only tests after `Connect-MgGraph`.

More options are in [Run](#run) below.

## What the suite protects

The suite was checked with mutation testing: 36 deliberate bugs (wrong role GUID, `-WhatIf` ignored, a retry status dropped, wrong chunk size, ...) were planted in the built module and every one made a test fail. The previous suite caught 3 of 23.

- **`Unit\`** covers the validators, URI building, chunking, hashtables, the UTC-to-local conversion, the storage provider and the HTML encoding of `Export-GtHtmlReport`.
- **`Core\`** covers `Invoke-GtGraphRequest`, the batch function, by-ID lookup and delta sync. The Graph fake answers by URI and body, not by call count, so a function that requests the wrong URL fails the test.
- **`Mutating\`** covers session revoke, Temporary Access Pass, PIM self-activation (including the 22 role IDs), app disable and group add/remove. Each is tested for `-WhatIf`, a declined prompt, the exact URI and body, and failures.
- **`Module\`** holds contract tests that run against the built module.
- **`Integration\`** are live read-only tests. A test that needs data the tenant does not have ends as Inconclusive with the reason, not as a silent pass.

## Run

```powershell
.\tests\Invoke-Tests.ps1 -BuildFromSource     # gate: offline tests against a module built from src\ (no Graph connection needed)
.\tests\Invoke-Tests.ps1                      # gate against PsGraphToolbox.psd1 in the repo root (fails if it is stale)
.\tests\Invoke-Tests.ps1 -Path .\tests\Mutating -Output Detailed
.\tests\Invoke-Tests.ps1 -Integration         # live, read-only tests (Connect-MgGraph first)
.\tests\Invoke-Tests.ps1 -KnownBugs           # which known defects are still reproducible
```

The default output only prints one line per test file and a total. To see every test with its result, add `-Output Detailed` (`[+]` passed, `[-]` failed with the reason, `[?]` inconclusive with the reason, `[!]` skipped). Inconclusive tests are also listed by name after a normal run.

The script exits with code 1 when a test fails (use `-PassThru` to get the result object instead), and `-ResultPath result.xml` writes every test result to an NUnit XML file. A pipeline step can call it directly.

Requirements: Pester 5.5+, `Microsoft.Graph.Authentication` (the module's dependency; tests fake its commands but Pester needs them to exist).

## Layout

| Folder | What it covers |
|---|---|
| `Unit\` | Pure helpers (validators, identifier parsing, URI building, chunking, hashtables, UTC to local conversion), the JSON storage provider, HTML encoding in `Export-GtHtmlReport` |
| `Core\` | `Invoke-GtGraphRequest`, `Invoke-GtGraphBatchRequest`, `Get-GtGraphDirectoryObjectsByIds`, `Sync-GtGraphResourceDelta` with the Graph boundary faked |
| `Mutating\` | Everything that writes to Graph: session revoke, Temporary Access Pass, PIM self-activation, disabling an app, group member add/remove |
| `Reports\` | `Get-GtAppPermissionsReport` |
| `Module\` | Contract tests: the built module matches `src\`, exports match, every exported function has a test (or an allowlist reason), every function that writes to Graph offers `-WhatIf`, no Constrained Language Mode violations |
| `Integration\` | Live read-only tests, tagged `Integration` |
| `TestSupport.ps1` | Shared helpers, dot-sourced in each file's `BeforeAll` |
| `Invoke-Tests.ps1` | The runner |

## Tags

| Tag | Meaning | In the default run |
|---|---|---|
| `Unit` | Offline | yes |
| `Safety` | Tests that guard destructive or credential-issuing behavior | yes |
| `Module` | Contract checks on the built module | yes |
| `Integration` | Needs a live tenant | no (`-Integration`) |
| `KnownBug` | Describes behavior the module should have but does not. Fails today by design | no (`-KnownBugs`) |

When a `KnownBug` test starts to pass, `-KnownBugs` lists it as "FIXED?"; remove the tag and it becomes part of the gate.

## Conventions

- **Fake at the boundary.** `Invoke-MgGraphRequest` (and `Invoke-GtGraphRequest` where a function only reads) are mocked with `-ModuleName PsGraphToolbox`. The fake answers by request (URI, body), not by call count. Every call is recorded in `$script:Calls` for assertions on URI, method, headers and body.
- **Assert the effect.** For mutating functions that is "which Graph calls were made", not "was a helper called". `-WhatIf` and a declined prompt must produce zero write calls.
- **Mock bodies see the test file's `$script:` scope**, not the module's. State shared with a mock is kept in `$script:` variables set in `BeforeEach` (no `$global:` variables, except `statusCode`, see below).
- **`-StatusCodeVariable`** cannot be set from a mock in the caller's scope. `Set-GtMockStatusCode` / `Clear-GtMockStatusCode` in `TestSupport.ps1` emulate it through the global scope, which the module functions read by scope inheritance. Clear it in `AfterEach`.
- **Time is fixed.** dateTime tests use `Get-GtTestUtcInstant` (2024-01-15 12:00 UTC) and compare the instant, not just `Kind`. Sleeps are faked and summed, so tests do not depend on how a wait is sliced.
- **Files** go to `$TestDrive` only. No real network.
- Write `-ForEach` tables (see `Validators.Tests.ps1`) so a failure names the input.
- Run the module's own `Write-Host` output through `6>&1` and `Split-GtStreams`; do not mock `Write-Host`.
- Test data that has to be independent of the code under test (for example Microsoft's role template IDs in `Invoke-GtPimRoleSelfActivation.Tests.ps1`) lives in the test file that uses it.
- **Do not change session-wide state without restoring it.** `Invoke-GtGraphRequest` sets the global `_GtGraphRetryConfigured` once per session after calling the SDK's `Set-MgRequestContext`. The request and batch tests save the flag in `BeforeAll` (`Get-GtRetryFlagState`) and put it back in `AfterAll` (`Restore-GtRetryFlagState`); only the one test that asserts the "once per session" behavior clears it, inside the test. Why: deleting the flag made the next real call in the same console (the live tests, or a second `build.ps1 -RunIntegration`) call `Set-MgRequestContext` again, and that second call from `Invoke-GtGraphRequest` breaks the Graph session (`The pipeline has been stopped` / `Invalid URI`, session unusable afterwards). Reproduced by running `.\tests\Invoke-Tests.ps1 -Integration` twice with `Remove-Variable _GtGraphRetryConfigured -Scope Global` in between. The same two calls typed by hand in a console do not break it, so the exact trigger inside the module's call is not isolated. Normal use is unaffected: the flag is set once per session.
- Do not put a file edit and a test run in the same parallel batch; the run can start before the edit lands.
- Do not test layout or wording that nobody depends on (page size, date format, exact status messages); they only make refactoring harder.

## Known defects the suite documents (`KnownBug`)

| Defect | Test |
|---|---|
| `isValidGuid` / `isValidUserPrincipalName` accept a trailing newline (`$` matches before `\n`) | `Validators.Tests.ps1` |
| `isValidUserPrincipalName` rejects UPNs with an apostrophe (`o'brien@...`) | `Validators.Tests.ps1` |
| `Get-IdFromInputObject` rejects a hashtable with an `id` key | `Validators.Tests.ps1` |
| `Split-ArrayIntoChunks -ChunkSize 0` never returns (`-BatchSize 0` inherits it) | `Helpers.Data.Tests.ps1` |
| `New-GtRequestUri` strips `beta/` or `v1.0/` found inside a query value | `Helpers.Data.Tests.ps1` |
| `Export-GtHtmlReport` does not HTML-encode property names in card view and filters | `Export-GtHtmlReport.Tests.ps1` |
| The manifest has `AliasesToExport = @()`: `chunk`, `userSearch`, `searchUser`, `deviceSearch`, `searchDevice`, `ownedDevices` are declared but never exported | `Module.Contract.Tests.ps1` |
| `build.ps1` reads sources without `-Encoding UTF8` in 5.1, so non-ASCII characters become mojibake in the built `.psm1` (reproduces against the repo's `PsGraphToolbox.psm1`; passes under `-BuildFromSource`, where the runner reads UTF-8 explicitly) | `Module.Contract.Tests.ps1` |

Design observation, not tested as a defect: `Invoke-GtPimRoleSelfActivation` has no `-WhatIf`. It is listed as an explicit exemption in `Module.Contract.Tests.ps1`.

## Keeping the tests in step with the module

Automatic guards (all in `Module\Module.Contract.Tests.ps1`, part of the gate):

- the built module matches `src\`; exports match what `src\` declares
- **every exported function has a test, or an entry in the allowlist** in that file (see below)
- every function that writes to Graph offers `-WhatIf`, and may never be on the allowlist
- no Constrained Language Mode violations

Definition of done for a change to `src\`:

1. `.\tests\Invoke-Tests.ps1 -BuildFromSource` is green.
2. **New function:** add a test file in the matching folder. Writes to Graph go in `Mutating\` (`-WhatIf`, declined prompt, exact URI and body, failure).
3. **Bug fix:** write the failing test first. If the fix must wait, tag it `KnownBug`; remove the tag when fixed.
4. **Behavior change:** update the failing tests and say why. Do not loosen an assertion to get green.

`utils\build.ps1` runs the same gate and stops before it creates the package when a test fails. It prints a tip for the live tests; `-RunIntegration` runs them as part of the build.

### The allowlist of untested functions

Simple readers, searches and reports that have no test yet are listed in `$script:untestedAllowlist` in `Module.Contract.Tests.ps1`, each group with a reason. The list **may only shrink**:

- a new function without a test fails the gate; it does not get added to the list to make it pass (an entry needs a reason and a reviewer's agreement);
- once a listed function gets a test, the gate fails until it is removed from the list;
- a function that writes to Graph can never be listed.

When a listed function gains logic (branching, retries, shaping beyond a query), write its tests first, following `Reports\Get-GtAppPermissionsReport.Tests.ps1`.

## Platform notes

- PowerShell 7 parses ISO date strings in JSON into `[datetime]`, Windows PowerShell 5.1 keeps strings. Tests that read JSON back parse the value explicitly or inspect the raw text.
- `[uri]::EscapeDataString` differs between the two (for example `'`), so URI tests compare the unescaped query.
- Run once in a non-UTC time zone: in UTC the UTC to local shift cannot be observed (the runner warns, and one test reports Inconclusive).
- `-BuildFromSource` builds into `tests\.build\` (git-ignored) so the real `PsGraphToolbox.psd1/.psm1` made by `build.ps1` are never overwritten.
