# The test suite

Part of [TestEnvironment](../README.md).

Pester 6 unit tests live under `Unit\`, mirroring the module's own layout: shared concerns
under `Core\`, the shared dispatchers under `Public\`, provider-specific ones under
`Providers\<name>\`, and the module-wide contract and gates at the root. `Build\` holds the suite
of `Build\Measure-CommandStyle.ps1`, the one build script with tests of its own; the help build and
the release rehearsal are checked by the jobs that run them. `Verify\` holds the suite of
`Verify\Invoke-LiveCycle.ps1`, which runs the script against a stand-in for the module. Every Graph call, RSAT cmdlet, Okta request, Authentik request, FreeIPA request,
PingOne request and OneLogin request is mocked, so the suite reaches no tenant, no domain, no org, no realm and no
environment, creates nothing, and is
safe to run on a workstation. On a GitHub-hosted runner it takes 5 to 35 minutes; the
[Checks section of CLAUDE.md](../CLAUDE.md#checks) gives the measured times.

`Helpers\` holds code the test run shares and that does not ship: what more than one suite needs to
read the module's source and data, and the decisions of the run itself. `CommandAst.ps1` finds the
script blocks a command call is given, on the call or in a splatted table, and the splats whose
table it cannot read: one it cannot find, one built from another table, and one changed after its
literal on the way to the call. It follows a variable along every path that can lead to the call,
through branches, loops, `try` and jumps, and finds each table it can hold there; `Get-TestSplatSet`
gives the sets of tables one call can get, so that each is judged on its own; the contract suite and
`Providers\AD\SeedLookupScope.Tests.ps1` dot-source it, and a suite that needs to read a splatted
table uses it rather than writing its own. `Get-TestUnguardedCall` finds the calls of a command that do
not run under `-ErrorAction Stop` in a `try` with a `catch`, and `Get-TestErrorListName` the list that a
step takes the `Errors` of its result from. `Get-TestSeedStep` reads the steps of an
orchestrator, each with its name and the commands that it calls. `CsvField.ps1` finds the rows of a CSV file
whose field count differs from the header's, which `Import-Csv` passes without a word:
`Get-TestCsvFieldCountMismatch` emits each one, and `Get-TestCsvFieldCountReport` joins them into
the one line a test asserts is empty. Every provider's seed data suite and
`Core\SeedPeople.Tests.ps1` dot-source it. `RepositoryFile.ps1` gives the files of the repository
without the copies of it that can sit in its folder: `Get-TestRepositoryFile` does not enter `.git`,
the staged `out`, or a worktree or clone checked out below the root, which a plain recursive listing
reads as this repository's own files. A test that walks the whole repository takes its list from it;
the contract suite, `Get-DocumentedExample.ps1` and `AnalyzerGate.ps1` do. `ModuleConnection.ps1`
saves every provider connection the module holds and puts it back: a suite that sets
`$script:EntraConnection` or any other inside `InModuleScope`, or calls a command that does without
mocking it, such as `Disconnect-ADEnvironment`, calls `Save-TestModuleConnection` in its top-level
`BeforeAll` and `Restore-TestModuleConnection` in its `AfterAll`, because the shuffled run otherwise
hands what it left to a random suite after it, and the contract suite fails a file that changes one
without both. What a provider connection is, and which commands change one, is read from the
module's source and not listed:
`Get-TestModuleConnectionName` gives the `$script:` variables ending in `Connection` that the source
names, and the pair saves and restores those and no other variable, so a `TestConnection` a suite
left in module scope is not touched; `Get-TestModuleConnectionGraph` and
`Get-TestModuleConnectionWriter` give the functions that write one and every function that calls
them, the dispatchers included, and `Get-TestConnectionChange` reads a test file against that with
the file's own mocks taken out.
`UnitTestGate.ps1` holds every decision `Invoke-UnitTest.ps1` makes about a run - the Pester
configuration, in which the TestRegistry plugin is off and the coverage report has a name of its own,
the removal of the files the run wrote for itself, whether it passed, the coverage paths and floor,
the time budget, the error preference it runs under, the warnings and errors no test captured, the
process with a stand-in profile, and the module state the run left - as one function each; the script
dot-sources it, and `Unit\UnitTestGate.Tests.ps1` proves that each one fails a run it should fail.
`AnalyzerGate.ps1` does the same for `Invoke-ScriptAnalysis.ps1`, the analyzer step
of the quality gate: it runs PSScriptAnalyzer again when the analyzer itself ends with an error,
never for a finding, says which of the two failed the step, and writes the warning of a run that
recovered as an annotation GitHub Actions shows. It also lists the files the step analyzes, through
the walk in `RepositoryFile.ps1` that the contract tests use, so a worktree or clone checked out
below the repository folder is not analyzed as if it were this repository's code.
`Unit\AnalyzerGate.Tests.ps1` proves each.
`ModuleScopeWrite.ps1` is the one reading of a `$script:` write: `Get-TestScriptScopeWrite` names
the script-scope variables a node of a syntax tree assigns, steps, or sets, creates, removes or
clears through the `*-Variable` commands, so that the contract on what a test file leaves in the
module and the contract on provider connections agree on what a write is; the contract suite and
`ModuleConnection.ps1` dot-source it. `ADSeedData.ps1` holds `Copy-ADTestSeedData`, which copies
the AD provider's data into a new folder with only the first rows of `ADDevices.csv`, because the
AD steps and the verifier write or read several DNS records and a computer for every device and a
test that proves something about one device gets the same answer from a few dozen;
`Providers\AD\New-ADTestDnsZone.Tests.ps1` and `Providers\AD\Test-ADEnvironment.Tests.ps1`
dot-source it. `AnsweringHost.ps1` holds `Invoke-WithAnswer`, which runs a script block in a runspace
whose host answers the confirmation prompts, and gives back the text of each one. A mock cannot answer
a prompt, so a test of what a command does when a person says No uses it.

Every file imports the module only if it is not already loaded, and none removes it afterwards. A
warm forced import costs about 190 ms and 111 files paid it, a quarter of the run. The trade is that
state one file leaves in the module is visible to the next, which is what the shuffled CI run exists
to catch: a test that only passes after a fresh import, or only before another file connected, fails
there with a seed to replay. `Module.Contract.Tests.ps1` still forces a fresh import, because it
asserts what a freshly imported module looks like.

A shuffled run catches such a leftover only when another file happens to trip over it, so the runner
also looks for them directly. After the tests it compares the variables the loaded module keeps with
those of a fresh import made in a runspace of its own, by content rather than by object, because the
contract suite's forced import replaces every table the module builds at load. That import would
also discard what the files before it left, so the contract suite runs the same check,
`Get-UnitTestModuleStateCheck`, just before it, and the two together judge every file whatever the
order. A variable a test added, changed or removed and did not put back fails the run, named with
the type it holds; a fresh import that cannot be made fails it too, without ending it before the
time budget and the coverage are reported. No variable is excepted: a command keeps the counts of one
call in variables of its own. This complements the contract test that reads each test file's syntax
tree: that one names the line, and this one catches the writes a syntax tree cannot see, such as a
module function called unmocked or a name built at run time.

```powershell
.\Tests\Invoke-UnitTest.ps1

.\Tests\Invoke-UnitTest.ps1 -TagFilter 'Contract'     # manifest, exports, layout, seed data
.\Tests\Invoke-UnitTest.ps1 -TagFilter 'Safety'       # ownership proof, guards with no switch, credentials
.\Tests\Invoke-UnitTest.ps1 -TagFilter 'Destructive'  # the teardown paths
.\Tests\Invoke-UnitTest.ps1 -Coverage                 # coverage by area, and the floor CI enforces
```

Runs can be started side by side, from one checkout or several: each has its own process, profile and
report file. For that reason a test cannot use Pester's `TestRegistry:` drive, which the runner turns
off, because its key in the registry belongs to the user and not to the run.

`Safety` is for a test that fails when the module could touch something it did not create, or could
leak a secret: the proof of ownership, a property with no parameter to loosen it, the limit on what
a seeded rule or policy reaches, and how a credential is made, stored, read and sent. A suite mostly
about one of these has the tag on its `Describe`, and a single test in another suite has it on its
`It`. Every teardown suite has it, because a teardown decides some of what it leaves alone by itself.
The contract suite requires a tagged suite for every function that proves ownership, for every
teardown, and for every suite whose function name says that it opens or closes a session or handles
a secret. A single test in another suite is not checked.

`Invoke-UnitTest.ps1` is what both test jobs in CI run. It imports Pester 6.3.0, shuffles, and
fails unless Pester's result is `Passed` and at least one test ran: a failed `BeforeAll` or a file
that failed discovery fails no test, so a count of failed tests would let both through. Each of
these checks has a test in `Unit\UnitTestGate.Tests.ps1`, because a check that broke would let CI
pass a run it should fail, and nothing else would notice.

It also fails when the tests take more than a quarter longer than their time budget: 0.21 seconds for
each test that ran on PowerShell 7 and 0.25 on Windows PowerShell, about the slowest runs measured
on CI, so the budget grows with the suite. A run of part of the suite, by `-Path` or `-TagFilter`,
has no budget unless `-DurationBudget` gives one, because discovery of the whole suite and the
import would fall on the few tests that ran. The time on a
runner varies by more than two to one with the runner a job lands on, so the budget catches a large
slowdown rather than every one. On a workstation slower than the runners, pass `-DurationBudget 0`.

Every run is shuffled with a fresh seed, on a workstation and in CI, and prints the seed, so a
test that only passes because of what ran before it fails rather than hiding in file order. Repeat
a failing order with the seed from the log or the failure message:

```powershell
.\Tests\Invoke-UnitTest.ps1 -ShuffleSeed 1719944540
```

The `desktop` job in CI imports the module under Windows PowerShell 5.1, checks its exports, and then runs
the whole suite there, shuffled, against the generated stubs alone. The Linux job imports the module
where none of the RSAT modules can exist, and then runs the suite there too, with the real
SecretManagement and SecretStore.

A test says nothing about the platform unless the platform is its subject:

- A suite that saves a credential record, and is about the record or the account, calls
  `Set-TestStandInEncryption` from `Helpers\StandInEncryption.ps1` in a `BeforeEach`. Off Windows the
  module refuses to save a secret outside a vault, so the helper puts a stand-in in place of the
  encryption there. On Windows it does nothing and the real encryption runs.
- A test about one platform mocks `Get-TestRuntime`, which is the only place the module learns it from.
- A test of what only Windows has, DPAPI or an access list, is left out elsewhere with `-Skip`. It asks
  `Test-TestWindowsHost`, in the same helper, dot-sourced in `BeforeDiscovery`.
- A path that a mock returns and the code under test joins or opens is under `TestDrive:`. `Join-Path`
  refuses a drive that does not exist, and Linux has no `C:`. A path that is only passed on or printed
  can be any text.
- `Core\SecretStorageOffWindows.Tests.ps1` runs the refusal and a real SecretStore on Linux and macOS.

## What the suites pin

Every file opens with a comment saying why it exists. The ones below are the suites that carry a
promise the README makes, or a regression for a bug that reached a real directory.

| File | Covers |
|---|---|
| `Module.Contract.Tests.ps1` | Manifest validity, export agreement, one function per file, no cmdlet shadowing, no stray files at the module root, no duplicate function names across providers, that nothing provider-specific has crept into `Core`, and that no `Start-Job` body or `Invoke-TestParallel` block reads `$script:` state or, in a job, calls a module function - with every block a call is given found on the call or in a splatted table, an unreadable splat failing, and the number of calls pinned, and that no script that runs on Windows PowerShell builds a parameter default from `$PSScriptRoot`, which 5.1 leaves empty under `-File` |
| `Core\SeedGeneratorHelper.Tests.ps1` | The helpers every seed generator shares: the login key, the stable hash and the sampling rule pinned for fixed inputs, a new person moving at most one member of a sampled group, files written as UTF-8 with a byte order mark and CRLF, every generator using the shared copies and writing no other way, and every provider's data regenerated and compared byte for byte with the committed files, on both editions |
| `Core\SeedPeople.Tests.ps1` | The one file the shared people's names live in: unique ASCII keys, the writing-system cohort present, the decomposed name, ideographic space and astral surname kept by codepoint, every generator reading the file, and every provider's users file carrying each shared person under exactly the shared names |
| `Core\Test-TestLateCheck.Tests.ps1` | That time can change a missing object, a missing value and a count that is too low, and not a stray object, a count that is too high or a check that something else has decided |
| `Core\Invoke-TestLateVerification.Tests.ps1` | That only a provider with a delay in its repair map is read again, and only for a check that a step owns and time can change; that memberships are read again only when they fail or the check that finds their objects does, and never when the first read left them out; and that `-Quiet` prints nothing |
| `Core\Wait-TestLateCheck.Tests.ps1` | That a failed check is read again until it passes or the pauses are used up, that one that passed stays passed until a late object gives it more to judge, that an answer that judged less is not used, that a check which could not be read never replaces an answer, and that a verification that fails to run ends the waiting with its error |
| `Core\Get-TestReplacedSecret.Tests.ps1` | What happens to the vault secret that only a replaced record names: written over, removed, or left because the record names another service, and nothing for a file that names none |
| `Core\Remove-TestReplacedSecret.Tests.ps1` | Such a secret removed with the password of its vault, one that is left or whose vault is not registered named in a warning, and nothing done under `-WhatIf` |
| `Core\Get-TestVaultSecretName.Tests.ps1` | The one form of a vault secret's name: provider, host and account |
| `Providers\ReplacedRecordSecret.Tests.ps1` | That the Authentik, FreeIPA and Okta bootstraps name the vault secret of the record they replace in their one question, and that Authentik and FreeIPA end before any change when its vault cannot be looked up |
| `Core\Export-TestCredentialRecord.Tests.ps1` | The one credential record: the secret is never on disk readable, and the record is refused where nothing can encrypt it, a vault pointer is written only after the vault is proven usable, the record is UTF-8 with no byte order mark, the folder and file are restricted to the current user, a record that lies about its protection or names no vault is refused, every provider path helper builds on the one credential root, and the vault secret of a replaced record is removed after the new record is written, unless the new one is in its place |
| `Core\Assert-TestSecretProtection.Tests.ps1` | The check before a secret is made: it passes where a secret can be encrypted and with `-UseSecretStore`, and anywhere else, a Windows session without a working DPAPI included, ends with an error that names the switch |
| `Core\Get-TestSecretStoreHint.Tests.ps1` | The advice to add `-UseSecretStore`: nothing on Windows, the switch on every other platform, and in each message that names a command which is refused there without it |
| `Core\Protect-TestSecret.Tests.ps1` | That the plaintext is not recoverable from a protected value by inspection, the round trip is exact including non-ASCII, a platform without DPAPI, a Windows session that cannot encrypt and a value that came back unencrypted are refused with an error that names the vault, and a blob another user or machine wrote is explained rather than failing opaquely |
| `Core\Export-TestPasswordDocumentation.Tests.ps1` | The plain-text file of generated passwords: written where it was asked for, restricted to the current user before a password is in it, no file left when that fails, and the file of an earlier step added to and never removed |
| `Core\Save-TestUserPassword.Tests.ps1` | The password generated for the seeded users: a file only when asked, a warning when the caller has it neither in a file nor in the result, and nothing under `-WhatIf` |
| `Core\Set-TestVaultSecret.Tests.ps1` | The one write to a SecretStore vault: the secret reaches `Set-Secret` as a SecureString with the same codepoints, under the name and in the vault given, nothing is stored under `-WhatIf`, an empty secret is refused at binding, and metadata reaches `Set-Secret` only when there is some |
| `Core\Invoke-TestWebRequest.Tests.ps1` | The one HTTP call: a string, object or byte-array body reaches `Invoke-WebRequest` as UTF-8 bytes with the charset named, the response is decoded from its raw stream rather than `.Content`, the progress preference is restored even when the call throws, a failed response reaches the caller as one shape on either edition - an integer status, a header table and the body in `ErrorDetails` - whichever way the running PowerShell handed it over, a transport failure propagates untouched, `-SkipHttpErrorCheck` is asked for exactly where the cmdlet has it and HTTP/2 never, and TLS 1.2 is added on the Desktop edition without removing anything |
| `Core\Get-TestRuntime.Tests.ps1` | That every capability is detected on the cmdlet that has it, so the flags agree with `Get-Command` on whichever PowerShell runs the suite, that the HTTP decisions follow the flags, that the result is computed once and cached, and that `Get-TestEnvironmentRuntime` returns it |
| `Core\New-TestEnvironmentCheck.Tests.ps1` | The one shape every verification result takes: identifiers compared as sets with the missing and unexpected named on both sides, a decomposed and a precomposed name told apart where `-eq` would not, memberships judged on what is missing only, an observational count and a check that could not be read kept out of the verdict, and the console line per check |
| `Core\New-TestEnvironmentPartialCheck.Tests.ps1` | That a check made of several reads leaves out what a refused one would have shown, fails for what the others show to be missing, and is Unread when they show nothing |
| `Core\Complete-TestResult.Tests.ps1` | The one place a result's lists become arrays before it is returned: a `List[string]` becomes `string[]` and a `List[object]` `object[]`, on a hashtable and on an object, in the tallies nested in a teardown result, with an empty list an empty array, everything else untouched and the same result handed back |
| `Core\Invoke-TestResultCall.Tests.ps1` | The one way a call's result is kept when the call ends on an error: the result before an error, an error with no result, and a throw, under `Stop` and under `Continue` |
| `Core\Add-TestStepFailure.Tests.ps1` | That a failure of a seed step goes into its result and into a warning that follows the step's `-WarningAction`, and that a seed which runs the step gets the entry once |
| `Core\Invoke-TestSeedStep.Tests.ps1` | That a seed step which ended on an error and one which returned `Errors` both give an error record each, that neither is written before the seed has its result, that a step which wrote its result first keeps it, and that what a step kept before it ended without a result is there |
| `Core\New-TestRemovalResult.Tests.ps1` | The tally a teardown keeps for one type of object: an empty `List[string]` for what was removed and one for the errors, and lists of its own for every call, so two types never share one |
| `Core\Invoke-TestParallel.Tests.ps1` | Real workers, no network: one result per item in input order whatever order the workers finish, the block running inside the module where a private function is in reach, one item's exception failing that item alone, and none of the session's state - the active connection - present in a worker |
| `Providers\FreeIPA\Invoke-FreeIPABatch.Tests.ps1` | The realm's wire shape - one `batch` method carrying the commands with their arguments, options and API version - chunking, one answer per command in order, a refused command failing alone, an expected error name ignored, a request the realm could not take failing every command in it with the same message, and an unanswered command reported rather than dropped |
| `Core\Write-TestUnreadWarning.Tests.ps1` | One warning with the number of failed reads, the number asked for and the first error, and none when no read failed |
| `Core\ConvertTo-TestDateText.Tests.ps1` | A date as ISO 8601 text with its offset, also one that says neither local nor UTC, in an object, a dictionary, a list and a set, a collection of one or none kept a collection, and the value that came in unchanged |
| `Core\ConvertTo-TestConsoleRow.Tests.ps1` | A copy of a report row with unknown for each value its `Unread` property names, the row itself unchanged, and a row without that property passed on, piped and by parameter alike |
| `Core\New-TestEnvironmentReport.Tests.ps1` | The one report shape and the one file writer: Provider, Target, GeneratedOn, Counts, Sections and a property per section in order with both type names; JSON as UTF-8 without a byte order mark; ISO 8601 dates in every format under any culture; one CSV per section with an empty file for an empty section and lists joined rather than written as a type name; HTML with a heading and count per section, encoded, with a marked warning; a section that could not be read told from an empty one in the object and in all three files; the rows of a partial section kept without a count |
| `Public\Get-TestEnvironmentReport.Tests.ps1` | The shared surface by contract: every provider's report takes `-OutputFormat` with the same four values, `-OutputPath` and `-PassThru`; every provider that stores a credential answers to `-UseStoredCredential`; the dispatchers forward both the shared names and the Entra aliases |
| `Providers\Entra\Test-EntraExternalUser.Tests.ps1` | An external identity by its type or by the `#EXT#` of its UPN, so that the guest converted to a member and the one made in the tenant are both one |
| `Providers\Entra\ConvertFrom-EntraSeedUpn.Tests.ps1` | That the key of a seed row is read out of a UPN the seed made and out of the one Entra makes for an invited guest |
| `Providers\Entra\Get-EntraEnvironmentReport.Tests.ps1`, `Providers\PingOne\Get-PingOneEnvironmentReport.Tests.ps1`, `Providers\AD\Get-ADEnvironmentReport.Tests.ps1` | That each returns the shared shape with -PassThru and nothing without it, writes the three file formats as UTF-8 through the shared writer, refuses a file format with no path, and, for Entra, gives every read that Graph refused as `$null` in the object and unknown on the console, named in `Unread` and in one warning for each kind, and, for AD, projects objects to the columns shown, reads only those properties under the seed OU, reports each of the five listings that failed as unknown and a missing organizational unit as empty, and keeps the members of the other groups when those of one could not be read |
| `Core\Compare-TestIdentitySnapshot.Tests.ps1` | The comparison on identities alone: matched by key, then by display name folded for case and normalisation, the rest reported as only on one side without failing; matched names compared by codepoint so the decomposed twin `-eq` calls equal is the finding; parts compared against parts and never against a composed name; the enabled state reported without a verdict |
| `Public\Compare-TestEnvironment.Tests.ps1` | That the command reads both providers through their own snapshot readers, refuses an unknown provider and the same one twice, says both must be connected when one cannot be read, prints each side's counts, matches, own people, states and verdict, and that every provider folder on disk has a snapshot reader |
| `Providers\<Provider>\Get-<Provider>IdentitySnapshot.Tests.ps1`, one per provider | Each snapshot reader reduces the users teardown would find to the same identity, with the key stripped of what the provider added; PingOne leaves the display name absent, FreeIPA reads the lock flag, Entra leaves external identities out, Okta calls only ACTIVE enabled, AD reads only tagged users under the seed OU, OneLogin counts a suspended or rejected person as disabled |
| `Public\RefusedRead.Tests.ps1` | That `Test-TestEnvironment`, `Get-TestEnvironmentReport` and `Repair-TestEnvironment` end with the refusal and give no answer when a read behind them is refused, for a caller with `-ErrorAction SilentlyContinue` and no `try`, and that the repair then runs no step |
| `Public\Repair-TestEnvironment.Tests.ps1` | That nothing runs when every check passes; that only the steps owning the failed checks run, everything else skipped by name through the orchestrator; `-WhatIf` names them and runs none; an unexpected object is reported and left alone; and that every provider's repair map covers every judged check its verifier builds, read from the verifier's source, with steps the orchestrator knows; that every provider's seed lists `-Skip` in the order in which its steps run, which is the order that a repair names them in; and that a seed or a second verification that fails or throws, alone or both, costs neither the result nor the seed's own result, under `Stop` and under `Continue`; that the password options reach the seed, that one the provider's map does not name, or a vault option without `-UseSecretStore`, is refused before anything is verified, and that every map names options its seed has; that the two warnings say where a password is that went to no file and no vault; that on Entra a check that still fails is read again, for two minutes at most, that a check which could not be read again is not called repaired, and that no time is spent on a stray object, a guest too many or what a step reported as refused; and that a map that asks for later reads names the errors and the membership checks they need, while the other providers never wait |
| `Public\Test-TestEnvironment.Tests.ps1` | That the dispatcher reaches the connected provider's `Test-<Provider>Environment` with the mirrored parameters bound, refuses an unknown one at binding, and that every provider folder on disk implements that command. That without `-Wait` it reads once, and with it a failed check is read again, one result and one verdict come out, and the error of a later read follows the result |
| `Verify\Invoke-LiveCycle.Tests.ps1` | That the script reads an Entra tenant again after its teardown while something is still listed, with the pauses of the provider's repair map, and fails only for what no read has found empty; that a type which could be read after the seed alone, or a last read that failed, is a finding; that a type which could be read neither time is none, and is named and the summary is still written; that an error of the seed, a verification or the teardown is a finding after which the cycle goes on, under `Stop` as under `Continue`; that the returned object agrees with the verdict; and that it reads any other provider once |
| `Providers\<Provider>\Test-<Provider>Environment.Tests.ps1`, one per provider | Each verifier against a directory built from the module's own seed files by the rules the seed applies: it passes; then one removed user, one display name swapped for its decomposed twin, one group the data never names and one dropped membership are each named in the result; a member a rule added is forgiven; `-SkipMembership` reads nothing; `-Quiet` prints nothing. The AD suite also pins that a missing seed OU reports everything missing without searching |
| `Core\Confirm-TestTeardown.Tests.ps1` | That the one teardown question reaches the cmdlet as written and its answer is returned, and that a host which cannot ask is read as a refusal, never a yes |
| `Core\ConvertTo-TestBase64Url.Tests.ps1` | Padding, URL-unsafe characters, byte-exact round trips including leading zeros |
| `Core\Import-TestCredentialRecord.Tests.ps1` | That a record which cannot be used says how that record is written again: `New-TestServiceApp` for a service app's, the connect for OneLogin's and PingOne's, and the seed for a OneLogin app's secret, on every failure a record can produce |
| `Core\Initialize-TestSecretVault.Tests.ps1` | That a locked store is detected by the error it throws, that an unlock failure is fatal rather than a warning, and that the vault is proven before anything remote is created |
| `Providers\Entra\Get-EntraCapability.Tests.ps1` | That a plan counts only on an enabled SKU and when provisioned, that P2 or Governance implies P1, and that a tenant whose SKUs cannot be read answers unknown rather than unlicensed, so the probe can only remove noise, never a step |
| `Providers\Entra\New-EntraDeviceCodeToken.Tests.ps1` | That Graph scopes are sent with the resource in front and OpenID scopes without it, and that `offline_access` is always asked for |
| `Providers\Entra\Write-EntraBootstrapNextStep.Tests.ps1` | That the banner after an interactive sign-in prints the commands of the state it is given, under the exported names, and the reason when the tenant could not be read |
| `Providers\Entra\SeedData.Tests.ps1` | The shape and referential integrity of all 1,174 seed rows |
| `Providers\Entra\New-EntraClientAssertion.Tests.ps1` | That the JWT verifies against its own public key, that `x5t` is the thumbprint **bytes** not its hex text, and that the audience is the v2.0 tenant endpoint |
| `Providers\Entra\Invoke-EntraRequest.Tests.ps1` | UTF-8 both ways, query encoding, pagination and its loop guard, both retry policies, and that the inner exception is set rather than stringified |
| `Providers\Entra\Invoke-EntraBatch.Tests.ps1` | Chunking at twenty, correlation by id rather than position, per-response status, and that only the throttled request is retried |
| `Providers\Entra\Get-EntraSeededObject.Tests.ps1` | That the container is authoritative, that the fallback still runs when it is gone, and that neither claims **anybody else's** objects |
| `Providers\Entra\Add-EntraSeedContainment.Tests.ps1` | That objects go into the unit of their type, that a unit that does not exist is a warning, and that a refused lookup or placement ends with one error the step can keep |
| `Providers\Entra\New-EntraGroup.Tests.ps1` | That a dynamic rule without the seed prefix is refused, that an uncreatable group kind is refused, that nesting is built and groups are contained, and that a failed lookup, a refused group or refused members cost neither the rest of the work nor the result, under `Continue` and `Stop` |
| `Providers\Entra\New-EntraConditionalAccessPolicy.Tests.ps1` | That every policy is report-only, that no parameter can enable one, that an unscoped policy is refused, that `includeLocations` survives JSON as an array, and that a policy is not created without a group, user or strength that Graph refused to look up, while the others are, under `Continue` and `Stop` |
| `Providers\Entra\Get-EntraServiceApp.Tests.ps1` | That the status calls the application gone only when Graph answers 404, and leaves it and its consents unknown when they could not be read; that a credential is called refused only when Entra refused it; that a key in a vault that could not be read is not called missing; and that a session connected to another tenant is named in a warning |
| `Providers\Entra\RefusedObject.Tests.ps1` | That the steps for units, locations, roles and authentication strengths make the other objects when Graph refuses one or a row cannot be sent, under `Continue` and under `Stop`, and write the error last |
| `Providers\Entra\RefusedListing.Tests.ps1` | That each seed step creates nothing when Graph refuses the listing of what exists, for a caller with `-ErrorAction SilentlyContinue` and no `try`, in a runspace of its own, and that the teardown leaves the refused type, names it in its result and in a warning, and removes the rest |
| `Providers\Entra\Select-EntraLiveObject.Tests.ps1` | That a listed object which is in the recycle bin, or which nothing answers for after two pauses, is left out, that one made a moment ago is not, and that a refused read leaves nothing out |
| `Providers\Entra\Test-EntraNotFoundError.Tests.ps1`, `Providers\Entra\Resolve-EntraSeededId.Tests.ps1` | That only a 404 means that an object is not there, and that a lookup Graph refused ends with its error, is not cached and is asked again |
| `Providers\Entra\Split-EntraOwnedObject.Tests.ps1` | That an app the connected identity does not own is set aside before anything is deleted, and that one whose owners cannot be read is attempted |
| `Providers\Entra\Remove-EntraEnvironment.Tests.ps1` | That `-WhatIf` beats `-Force`, the licence-before-group, untrust-before-delete and units-last ordering, and that the bin purge spares objects that are not ours |
| `Providers\Entra\New-EntraEnvironment.Tests.ps1` | Step ordering, that the provider's README lists every step in that order, `-Skip`, failure isolation, and a backstop that fails loudly if any step escapes the mocks and reaches a real tenant |
| `Providers\Okta\Test-OktaSeededObject.Tests.ps1` | The second proof of each Okta type but the user and the linked object: the object the seed makes is proved, and the same object with one thing changed to somebody else's is not; and that a group which cannot be read is an error, not a proof |
| `Providers\Okta\Get-OktaSeededObject.Tests.ps1` | That an object with only the name is left out, and named in a warning when asked |
| `Providers\Okta\Select-OktaSeededObject.Tests.ps1` | That a name which belongs to somebody else is an error |
| `Providers\Okta\Get-OktaSchemaPath.Tests.ps1` | That a user type which only has the name does not lend its schema |
| `Providers\Okta\Get-OktaLinkedObjectName.Tests.ps1` | The identifier a linked object gets from the prefix and its name |
| `Providers\Okta\Get-OktaSeededApp.Tests.ps1` | That an app is claimed by its tag or its URL's domain, never by the prefix alone, and the service app only on request |
| `Providers\Okta\Get-OktaServiceApp.Tests.ps1` | That the private key is returned only when asked for, and an unencrypted one is warned about |
| `Providers\Okta\Import-OktaAppCredential.Tests.ps1` | That a version 1 file is still read with a warning, and one whose parts disagree is refused |
| `Providers\Okta\New-OktaRsaKeyPair.Tests.ps1` | That no private member reaches the public JWK |
| `Providers\Okta\New-OktaGroupRule.Tests.ps1` | The target group resolved from the CSV key to an id, the expression sent verbatim, and an active rule deactivated before an update, and a name that belongs to somebody else left as it is and reported |
| `Providers\Okta\New-OktaTrustedOrigin.Tests.ps1` | The scope list split into scopes, and every origin under a reserved domain, and a name that belongs to somebody else left as it is and reported |
| `Providers\Okta\New-OktaEventHook.Tests.ps1` | The event list split into items, and hooks at a host that resolves, and a name that belongs to somebody else left as it is and reported |
| `Providers\Okta\New-OktaNetworkZone.Tests.ps1` | The gateway type inferred from the shape of each value, and a name that belongs to somebody else left as it is and reported |
| `Providers\Okta\New-OktaPolicy.Tests.ps1` | That a group which does not resolve never leaves a policy without a group condition, which would apply to the whole org, and a name that belongs to somebody else left as it is and reported |
| `Providers\Okta\New-OktaUserType.Tests.ps1` | The create sent through the request that waits out a previous type's deletion, and a name that belongs to somebody else left as it is and reported |
| `Providers\Okta\New-OktaLinkedObject.Tests.ps1` | The direction of each link, and a definition the seed did not make refused, with nobody linked by it |
| `Providers\Okta\RefusedWrite.Tests.ps1` | That each seed step, with one of its writes refused, makes everything else, gives its result and then the error, under `Stop` and under `Continue` alike; that an object which stands is in the result with an error that says what it lacks; and that the result has its members, assignments, rule and state as Okta has them |
| `Providers\Okta\Revoke-OktaApiToken.Tests.ps1` | That one token is deleted, and none under `-WhatIf` |
| `Providers\Okta\Test-OktaPrerequisite.Tests.ps1` | That a tenant full of the seed's own users can be seeded again, and one full of other people's cannot |
| `Providers\AD\SeedData.Tests.ps1` | The shape and referential integrity of all 1,114 rows in the four AD files it reads: the 20-character `sAMAccountName` cap, the tier on every user with the shared people Core, dangling managers and group nesting, group scopes AD will actually accept, and that the people are still shared with the Entra data |
| `Providers\AD\Remove-ADEnvironment.Tests.ps1` | That `-WhatIf` beats `-Force`, that the group sweep searches the whole container rather than one sub-OU, and that a search which fails is an error while a container that is not there is not |
| `Providers\AD\Test-ADTestNotFoundError.Tests.ps1` | That an object which is not there is told from a server that cannot answer, by the category or code the real cmdlets give and never by the message |
| `Providers\AD\Get-ADTestDnsZoneObject.Tests.ps1` | That the object behind a DNS zone is found in any of the three partitions, that a partition the controller does not hold has no zone in it, and that a partition which could not be searched is an error rather than "no such zone" |
| `Providers\AD\New-ADTestGroupPolicy.Tests.ps1` | That a real policy sharing the seeded name is not adopted, linked or deleted |
| `Providers\AD\New-ADTestOU.Tests.ps1` | Path construction and the skip-if-present behaviour a re-run depends on |
| `Providers\AD\Invoke-ADTestSecretStoreOrchestration.Tests.ps1` | That the count of stored passwords is the number the vault took, through the real writer, also when entries were skipped |
| `Providers\AD\Remove-ADTestSecretVault.Tests.ps1` | That the vault is unregistered without resetting a store other modules share, and stays registered when a secret is left in it; that a locked store is opened first |
| `Providers\AD\Get-ADTestVaultSecretInfo.Tests.ps1` | That the store is opened before its secrets are listed, and that a failed listing also says why it was not opened |
| `Providers\Authentik\SeedData.Tests.ps1` | The shape and referential integrity of the Authentik seed rows: the three-deep nesting, the contractor flag on every external user, and the placeholder a policy uses to name a seeded group |
| `Providers\Authentik\Invoke-AuthentikRequest.Tests.ps1` | Page-number pagination and its loop guard, the two error shapes the API answers with, Retry-After on a throttle, and UTF-8 both ways |
| `Providers\Authentik\Get-AuthentikSeededObject.Tests.ps1` | That every type needs its evidence and not just its name, and that the service account is excluded unless asked for |
| `Providers\Authentik\Remove-AuthentikEnvironment.Tests.ps1` | That `-WhatIf` beats `-Force`, the ordering across all sixteen object types, from invitations and tokens through bindings, policies, entitlements, applications, providers, scope mappings and roles to users, groups and rules, and that the service account is left alone by default and removed last when not |
| `Providers\Authentik\New-AuthentikBinding.Tests.ps1` | That every target and subject kind resolves to a seeded object, a user subject is sent as an integer, a rule is bound by its own pk, and a re-run finds the existing binding |
| `Providers\Authentik\New-AuthentikToken.Tests.ps1` | That the secret is never requested or returned, and the three expiry states reach the API as a flag and an absolute time |
| `Providers\Authentik\Get-AuthentikEnvironmentReport.Tests.ps1` | That every section is present in the one shared order, grants and policy bindings are folded in from each seeded target, an expired token is called expired whether the timestamp arrives as a DateTime or a string, every file format writes UTF-8, and the grants of an application, entitlement or rule whose bindings could not be read are unknown, with what every policy is bound to |
| `Providers\Authentik\Export-AuthentikCredential.Tests.ps1` | That the token is never written as plaintext, a SecretStore record holds only a pointer, the record and its folder are restricted to the current user, and a record reads back unchanged |
| `Providers\Authentik\Import-AuthentikCredential.Tests.ps1` | That a record another machine wrote, one with a field missing, and a missing record are each refused with an explanation, and that an unprotected token is warned about |
| `Providers\Authentik\Get-AuthentikCredentialPath.Tests.ps1` | That a record is named by the host of its instance, and that text which is not a URL names none |
| `Providers\Authentik\Disconnect-AuthentikEnvironment.Tests.ps1` | That the stored connection is cleared, not a copy of it, and is kept under `-WhatIf` |
| `Providers\Authentik\Get-AuthentikAccessToken.Tests.ps1` | That the token comes back as a SecureString unless plain text is asked for by name, and which record it is read from |
| `Providers\Authentik\Get-AuthentikServiceApp.Tests.ps1` | That the status never carries the token, proves the stored credential only when asked, says where the record would be when there is none, calls the account gone and the token refused only when the instance says so, says that a token which signs in under another name works, and names a session connected to another instance in a warning |
| `Providers\Authentik\New-AuthentikFlow.Tests.ps1` | That no request ever reaches the brand or a flow without the seed prefix, that no switch exists to change that, and the stage order, provider attachment and re-run behaviour |
| `Providers\Authentik\Test-AuthentikPrerequisite.Tests.ps1` | That the pre-flight check names every seed file a command actually reads, so a step added with a new file cannot pass the check and fail halfway |
| `Providers\Authentik\New-AuthentikEnvironment.Tests.ps1` | Step ordering, `-Skip`, failure isolation, and the backstop |
| `Providers\FreeIPA\SeedData.Tests.ps1` | The shape and referential integrity of the FreeIPA seed rows across all twenty-six files: the lifecycle states, the non-POSIX group inside the POSIX chain, the automember rules agreeing with the memberships the data lists, that no row names a stock object except through an allowed `builtin:` reference, and that the prefix and tag appear only as placeholders |
| `Providers\FreeIPA\Invoke-FreeIPARequest.Tests.ps1` | The JSON-RPC shape: a single argument still sent as a list, the API version in the options, success and failure both arriving as HTTP 200, an expected failure returning nothing, an expired session renewed exactly once, and a search unbounded so the server's two-second limit cannot truncate it |
| `Providers\FreeIPA\Connect-FreeIPAEnvironment.Tests.ps1` | That nothing is stored until the login and the proving calls succeed, the password and client never come back on the pipeline, an expired bootstrap password is changed only when the new one is given, and an expired service account password is rotated and the record rewritten |
| `Providers\FreeIPA\Disconnect-FreeIPAEnvironment.Tests.ps1` | That the stored connection is cleared, not a copy of it, and that nothing connected is no error |
| `Providers\FreeIPA\Get-FreeIPAServiceApp.Tests.ps1` | That the status never carries the password, that it proves the stored password only when asked, that a password which stopped working is reported rather than thrown, that the account is called gone and the password refused only when the realm says so, and that a session connected to another realm is named in a warning |
| `Providers\FreeIPA\Export-FreeIPACredential.Tests.ps1` | That the password is never on disk as plaintext, the pinned CA round-trips through the record, a SecretStore record holds only a pointer, and the record and its folder are restricted to the current user |
| `Providers\FreeIPA\Import-FreeIPACredential.Tests.ps1` | That a record another machine wrote, one with a field missing, and a missing record are each refused with an explanation |
| `Providers\FreeIPA\Get-FreeIPACredentialPath.Tests.ps1` | That a record is named by the host of its server, and that text which is not a URL names none |
| `Providers\FreeIPA\Get-FreeIPASeededObject.Tests.ps1` | That every type needs its evidence and not just its name, that users are filtered by the tag server-side and staged and preserved ones asked for separately, and that the service account is excluded unless asked for |
| `Providers\FreeIPA\New-FreeIPAUser.Tests.ps1` | The four lifecycle states, managers before their reports, a MustChange password set as an administrator and a Current one changed as the user, no password without `-AccountPassword`, the shared GID for the user with no private group, and membership one call per group |
| `Providers\FreeIPA\New-FreeIPAHost.Tests.ps1` | That every host is a forced record that never touches a keytab, that its address goes into the zones of the seed alone, and only what is not there yet, the fully qualified name under the realm's domain, and managed-by applied only when both hosts exist |
| `Providers\FreeIPA\Get-FreeIPAHostAddressPlan.Tests.ps1` | What a new host is created with for each combination of DNS records that outlived the old one, and that a record which says something else keeps it from being created |
| `Providers\FreeIPA\RealmWithoutDns.Tests.ps1` | That a realm installed without DNS, which refuses the search for zones, counts as one without zones in the hosts step, the report and the teardown, and that any other refusal does not |
| `Providers\FreeIPA\Remove-FreeIPAEnvironment.Tests.ps1` | That `-WhatIf` beats `-Force`, the hosts-then-host-groups-then-users-then-groups ordering with leaf groups first, batches of fifty that still confirm every object by name, a failure inside a batch recorded against its name, and the service account left alone unless asked for and removed last |
| `Providers\FreeIPA\RefusedWrite.Tests.ps1` | That each seed step, with one of its writes refused, makes everything else, gives its result and then the error, under `Stop` and under `Continue` alike; that an object which stands is in the result with an error that says what it lacks; and that a rule which could not be disabled and a certificate which could not be revoked are not given as what the data asked for |
| `Providers\FreeIPA\New-FreeIPAEnvironment.Tests.ps1` | Step ordering, `-Skip`, failure isolation, and the backstop |
| `Providers\FreeIPA\New-FreeIPAHbacRule.Tests.ps1` | That no request ever names a rule without the seed prefix and no switch exists to change that, a stock service referenced through `builtin:` is sent by its own name and never created, a category of all carries no members, and the disabled rule is disabled after creation |
| `Providers\FreeIPA\New-FreeIPASudoRule.Tests.ps1` | That a command which already exists in the realm is reused and never modified, the clauses go on after the rule exists with a local run-as account sent as written, each option is its own call, and the disabled rule is disabled after creation |
| `Providers\FreeIPA\New-FreeIPARole.Tests.ps1` | The delegation chain built from the bottom with the tag substituted into the write permission's filter and a stock privilege never created |
| `Providers\FreeIPA\New-FreeIPAPasswordPolicy.Tests.ps1` | One password policy per seeded group in the API's attribute names, and never the global policy |
| `Providers\FreeIPA\New-FreeIPAService.Tests.ps1` | Services forced on seeded hosts, and delegation targets created before the rules that name them |
| `Providers\FreeIPA\New-FreeIPANetgroup.Tests.ps1` | That every netgroup exists before any is given members |
| `Providers\FreeIPA\New-FreeIPAIdView.Tests.ps1` | Views before their overrides with only the fields a row fills, and the Default Trust View never named |
| `Providers\FreeIPA\New-FreeIPAOtpToken.Tests.ps1` | Tokens enrolled with the QR code suppressed, and the secret never kept or returned |
| `Providers\FreeIPA\New-FreeIPAAutomemberRule.Tests.ps1` | Conditions with the exclusive regex kept apart, and the rebuild scoped to the seeded entries by name in batches |
| `Providers\FreeIPA\New-FreeIPAAutomount.Tests.ps1` | Automount keys with the NFS host substituted for the realm's domain, in the map FreeIPA made |
| `Providers\FreeIPA\New-FreeIPASelinuxUserMap.Tests.ps1` | Maps scoped by a rule or by members, never both |
| `Providers\FreeIPA\New-FreeIPACertMapRule.Tests.ps1` | The domain and the realm escaped into a certificate match rule |
| `Providers\AD\New-ADTestDnsZone.Tests.ps1` | The domain's own zone never named; each zone stamped with the tag so teardown can prove it; a zone sharing the seed's name without the tag refused rather than adopted; a domain with no DnsServer module a warning rather than a failure |
| `Providers\AD\Get-ADTestSeedZone.Tests.ps1` | Both zones derived from the prefix, the domain and the seed range, and a domain with no DNS name refused |
| `Providers\AD\New-ADTestPasswordPolicy.Tests.ps1` | The prefix on the name and the tag in `adminDescription`; protection from accidental deletion off so the module can remove what it made; a zero really meaning never for an age and a lockout; each policy applied to its seeded group, with a missing group reported rather than passed over |
| `Providers\AD\New-ADTestSecurityGroups.Tests.ps1` | That every row with a rule is resolved through `Resolve-ADTestGroupMember` with the seed OU and exactly what it returns is added and counted, that a member the group already holds is neither an error nor an addition, that nesting looks both groups up inside the seed OU, and that `-WhatIf` and `-SkipMemberAssignment` add nobody |
| `Providers\AD\Resolve-ADTestGroupMember.Tests.ps1` | The membership rule contract: the filter reaches the directory as written and scoped to the seed OU, a device-owner rule keeps only owners inside the seed OU, a person matched twice is returned once, a limit picks the same people every run, and an unknown source is refused |
| `Providers\AD\New-ADEnvironment.Tests.ps1` | Step ordering, `-Skip`, `-Tier` reaching the users step alone, the vault and `-ExportPasswordFile` reaching the service account step and no password file without that switch, that `-PassThru` carries every step's own result, that a step returning errors or throwing is counted as failed while the rest still run, that a domain controller that stops answering ends the run, that the deny-logon policy follows a service account step that returned, with an error for one account too, and not one that threw, and a backstop that fails loudly if any step reaches an RSAT cmdlet |
| `Providers\AD\SeedLookupScope.Tests.ps1` | That every directory search the user and group steps run inside a background job, and every lookup of a user or group by display name across the seed steps, is scoped to the seed OU, apart from the domain-wide check that an account name is free, so a seeded object can never take in or point at an account the seed did not create |
| `Providers\AD\Resolve-ADTestSeedTemplate.Tests.ps1` | That a column of templates in the seed data gives one name for each, with the prefix in lower case and the seed's zone in it, and an empty column none |
| `Providers\AD\Update-ADTestPrincipalName.Tests.ps1` | That a service account that exists is given the principal names and the delegation targets in the data that it lacks and loses none, that one without the tag is left alone, and that a refused read or write comes back as a message |
| `Providers\AD\Update-ADTestOwner.Tests.ps1` | That an object that exists gets the owner the data names when it has another or none, that one without the tag and an owner who is not seeded are left alone, that both searches stay under the seed OU, and that a refused write does not stop the next |
| `Providers\AD\Select-ADTestSeedUser.Tests.ps1` | Which rows a `-Tier` keeps, that managers come before their reports, and that a manager the tier left out is not looked for |
| `Providers\AD\New-ADTestUser.Tests.ps1`, `Providers\AD\New-ADTestDevice.Tests.ps1` | That the tier is asked for before any job starts; and, with the script block of each job run in this session, that its calls go to the controller the connection chose, that a row which lost its connection is done again, that a user whose OU cannot be read or does not exist is not created elsewhere, and that a device whose owner is not seeded is no error |
| `Providers\AD\Invoke-ADTestTransientRetry.Tests.ps1` | That only a row which lost its directory connection is tried again, once, and that every other message is passed on |
| `Providers\AD\New-ADTestOUStructure.Tests.ps1` | That an organisational unit which failed is in the `Errors` every step reports by |
| `Providers\AD\Set-ADTestServerPin.Tests.ps1` | That every AD and DNS call is aimed at one controller without touching the caller's session, and that a disconnect clears it |
| `Providers\AD\Test-ADTestDirectoryReachable.Tests.ps1` | That the question is answered true or false and never throws |
| `Providers\AD\Split-ADTestBatch.Tests.ps1` | That every batch the user, manager and device steps hand to a job comes out whole and in order, a batch of one included, and that the steps split through it rather than a loop of their own |
| `Providers\AD\Get-ADTestBatchError.Tests.ps1` | What a finished batch job adds to its step's errors - a failed or stopped job, one that returned nothing, and the errors it reported, from a real job too - and that every place a step receives a job reads it through this function |
| `Providers\FreeIPA\New-FreeIPAIdentityProvider.Tests.ps1` | A proxy at a seeded host with the marker and a provider from its template with the seed client; a fresh random secret sent once on creation, never on a re-run, never kept and never returned; nothing named without the prefix |
| `Providers\FreeIPA\New-FreeIPADnsZone.Tests.ps1` | Both zones created with the seed's SOA contact; the realm's zone never an argument; a zone of the seed's name with another contact refused, never adopted; a record that exists modified rather than duplicated; a realm without DNS a warning and nothing created |
| `Providers\FreeIPA\Get-FreeIPASeedZone.Tests.ps1` | Both zones and their contact derived from the prefix, the domain and the seed subnet, and a connection with no domain refused |
| `Providers\FreeIPA\New-FreeIPACaAcl.Tests.ps1` | CA ACL members resolved to realm names with a profile or CA named only through `builtin:`, and the stock rule never named |
| `Providers\FreeIPA\New-FreeIPACertificate.Tests.ps1` | Requests built with the login or host name and the realm, the SAN only where a row asks, a row satisfied by a certificate already in its state so a second run asks the CA for nothing, revoked rows revoked with their reason, the private key never returned |
| `Providers\FreeIPA\New-FreeIPACertificateRequest.Tests.ps1` | Real PKCS#10 from in-box .NET on both editions |
| `Providers\FreeIPA\ConvertFrom-FreeIPACertificateDate.Tests.ps1` | The CA's asctime dates, the padded day included |
| `Providers\PingOne\New-PingOneEnvironment.Tests.ps1` | Step ordering, `-Skip`, failure isolation, `-Tier` and `-ShowProgress` reaching the users step alone, and the backstop |
| `Providers\PingOne\SeedData.Tests.ps1` | The shape of the PingOne seed rows, the types and states PingOne will accept, that every reference resolves, and the shapes the seed exists for: a three-deep chain, a dynamic group that matches nothing, Finance holding one member, five writing systems beyond Latin and a decomposed name checked by codepoint |
| `Providers\PingOne\Invoke-PingOneRequest.Tests.ps1` | Bodies sent as UTF-8 bytes and responses decoded from the raw stream on both editions, pagination emitted item by item, the loop guard, and the progress preference restored |
| `Providers\PingOne\Get-PingOneSeededObject.Tests.ps1` | That every type needs the tag and the prefix, platform applications and resources are refused by type, users are proved by population before the tag, and a missing schema attribute is never filtered on |
| `Providers\PingOne\Remove-PingOneEnvironment.Tests.ps1` | That `-WhatIf` beats `-Force`, an unanswerable confirmation stops the run before anything is enumerated, removal runs in the order PingOne will delete in, `-Keep Users` keeps the populations and attributes they depend on, and a refused listing leaves its type, and for the users the populations and attributes too, with an error and a warning |
| `Providers\PingOne\New-PingOnePopulation.Tests.ps1` | That no seeded population is ever made the default, no parameter exists to change that, and an existing population is reused |
| `Providers\PingOne\New-PingOneApplication.Tests.ps1` | That a public client is never created without PKCE, a SAML application is granted no scopes, access is restricted through groups, and redirect URLs never name a real host |
| `Providers\PingOne\New-PingOneUser.Tests.ps1` | That a user whose lookup was refused is not created and is named in the result and in a warning, and that the others are created |
| `Providers\RefusedRead.Tests.ps1` | That each seed step of Authentik, FreeIPA, Okta, OneLogin and PingOne, run once for every read it makes with that read refused, either ends before it writes or names the refusal in its result and, to a caller without `-PassThru`, in a warning or an error, for a caller with `-ErrorAction SilentlyContinue` and no `try`, in a runspace of its own, and that the teardown of each goes on past every refused read and names it both ways |
| `Providers\VaultPassword.Tests.ps1` | That `-VaultPassword` arrives unchanged at each command between the one a person calls and the vault, link by link, and that every place in the source where a command hands it on has such a test, here or in the suite the file names. |
| `Providers\Clear-ProviderConnection.Tests.ps1` | The local half of a disconnect for the four providers whose connection holds more than a variable, through the helper and through the Disconnect command that calls it: the PingOne and OneLogin client secrets are zeroed, the FreeIPA client is disposed, the AD server pin leaves the default parameter table and nothing else does, and a helper called with no connection does nothing |
| `Providers\PingOne\Export-PingOneCredential.Tests.ps1` | Writing the PingOne record through the shared writer: it carries the environment and client ids and never the secret as text, and nothing is written under `-WhatIf` |
| `Providers\PingOne\Import-PingOneCredential.Tests.ps1` | Reading it back: a round trip returns the secret as a SecureString, the older `.pingone.secret` file is read only when no record exists and is left as it was, and a missing or unreadable store is an error that says what to run |
| `Providers\PingOne\Connect-PingOneEnvironment.Tests.ps1` | That `-SaveSecret` writes the record after the token is issued and not before, `-UseStoredSecret` reads it, a record saved for another client id is refused before any request, nothing is stored when the credential is refused, `-UseSecretStore` and `-VaultPassword` reach the writer, and the older `.pingone.secret` file is removed once the record that replaces it is written and left alone when `-SaveSecret` is not given, when no record was written, and when the credential is refused |
| `Providers\OneLogin\Invoke-OneLoginRequest.Tests.ps1` | Bodies sent as UTF-8 bytes and responses decoded from the raw stream, a JSON array body passed through untouched, pagination by page and Total-Pages with items emitted one by one, one token renewal on a 401, a short 429 waited out and a long one reported, and every error shape reduced to one line |
| `Providers\OneLogin\Get-OneLoginSeededObject.Tests.ps1` | That a person needs the tag and the prefix and the listing asks for the field that carries it; an app, API server and sign-up profile the tag and the prefix; a role or group every member seeded, at least one member and no administrator, and a group no policy but a prefixed non-default one or one that is gone; a policy that is made for users and used by seeded groups alone; a mapping the seed-tag gate, match all and add-role actions; an app rule a seeded app and conditions on seeded roles alone; a hook the marker line in its code and the same conditions; that a mapping, rule or hook may name a deleted role but never somebody else's; a field declaration and the attribute prefix; and that each refusal names its reason |
| `Providers\OneLogin\Remove-OneLoginEnvironment.Tests.ps1` | That `-WhatIf` beats `-Force`, a refusal stops the run before anything is proved, every type is proved before the first deletion and against the objects that prove it, deletions run from the sign-up profile to the fields, an app rule goes with its app unless the app is kept, what is left alone is named, `-Keep` keeps everything the kept type is proved by, a refused listing leaves its type, what it proves and what proves that, with an error and a warning, and a refused deletion keeps what proves the object, with a second try for a policy after its groups |
| `Providers\OneLogin\New-OneLoginEnvironment.Tests.ps1` | Step ordering, `-Skip`, failure isolation, `-Tier` reaching every step that decides what exists and no `-Tier` passed when none was given, and the backstop |
| `Providers\OneLogin\Get-OneLoginSeedScope.Tests.ps1` | That every tier together covers every role and group the data declares, and that a Bulk-only seed creates no role |
| `Providers\OneLogin\New-OneLoginStep.Tests.ps1` | That every mapping carries the seed-tag gate with no parameter to remove it; that only ids the seed created or proved are ever sent; that role grants go out as JSON arrays, are waited for, and are sent again when OneLogin never applied them; that a reused person is put back sending only what differs; that every directory identifier stays under the prefix or the lab domain; that the locked person is locked through the lock call and never sent status 3, and locked again only when the lock is running out; that a person left unlicensed is named; that no client secret is kept; that a policy is never the default and lands on seeded groups only; that only seeded apps are API clients; that an app rule sits on a seeded app with its fixed action; that the hook is disabled, gated, marked and disabled again; that the sign-up profile keeps its safe shape; that an MFA factor is enrolled verified where offered and skipped where not; that no step has a parameter that could loosen any of it; and that a prefixed role or app belonging to somebody else is left alone |
| `Providers\OneLogin\SeedData.Tests.ps1` | The shape of the OneLogin seed rows and what OneLogin keeps: durable states only, ten licensed people, roles only for people who can hold them, a rejected person in no group, unlicensed roleless Bulk people, the trial's role and app limits, every role and group with a Core member, managers before their reports, and the writing systems and the decomposed name |
| `Providers\OneLogin\Test-OneLoginEnvironment.Tests.ps1` | That an account built from the seed files passes reading only, and that a missing person, a decomposed name, a person left unlicensed, a wrong manager, a lost group placement, a dropped role grant, a changed policy setting, a policy moved off its group, a stray API client, an edited directory field and a lock run out are each named, while a person a mapping added is not |
| `Providers\OneLogin\OneLoginAppSecret.Tests.ps1` | Saved app secrets, written for real into TestDrive: nothing kept without `-SaveAppSecret`; with it, the two confidential clients only, from the create answer, never on the pipeline and not in plaintext on disk on Windows; an app that already existed named as having none; `Get-OneLoginAppCredential` returning the secret as a PSCredential; a record whose content disagrees with its name ignored; and teardown deleting a record with its app and one whose app is gone, never the record of a live app or another account, nothing under `-WhatIf`, nothing read under `-Keep Apps`, and orphans left when the apps cannot be listed |
| `Providers\OneLogin\Connect-OneLoginEnvironment.Tests.ps1` | The account named three ways, nothing stored when the credential is refused, and the record written only after the connection is proved and read back with the name alone |
| `Providers\OneLogin\Get-OneLoginAccessToken.Tests.ps1` | The token request against the account's own host, and the token reused by the next call |
| `Providers\OneLogin\Get-OneLoginEnvironmentReport.Tests.ps1` | The report shape and files, and an app's roles counted from the roles |

The AD provider's tests run without RSAT at all, against generated stubs in `Tests\Stubs`, which are appended to `PSModulePath` rather than prepended - so a host that really has RSAT exercises the true binding surface instead.

The compatibility shims for the three modules this one replaced stayed behind in the repository
this module was split from, each with a small suite asserting that the old names still accept
the parameters they used to.

Several are regressions for bugs found while building — the array unrolling, the `continue` in a
`switch`, the unscoped dynamic rule that captured two real accounts, the 404 that placed 72 of 305
users — and each assertion would have caught its bug before a tenant ever saw it.

The backstop in `New-EntraEnvironment.Tests.ps1` exists because of a defect in the Okta
module's suite: a step was added to the orchestrator without a mock, and those tests quietly made
real network calls for a while. A suite whose central promise is "this reaches no tenant" has to
enforce that promise rather than assert it in a comment.
