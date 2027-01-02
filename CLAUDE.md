# TestEnvironment

Seeds a realistic identity test environment - Entra ID, Active Directory, Okta, Authentik,
FreeIPA, PingOne or OneLogin - and tears it down again cleanly, proving ownership before deleting anything. Published
to the PowerShell Gallery.

## Where the conventions live

General PowerShell conventions - module structure, comment-based help, Pester, error
handling - come from
[ai-powershell-standards](https://github.com/fadwen/ai-powershell-standards). Its installer
writes them into this repository, and `.github/workflows/sync-copilot-standards.yml` runs it
every week and opens a pull request when they change:

- `.github/copilot-instructions.md`
- `.github/instructions/powershell-*.instructions.md`
- `.github/instructions/pester-supporting-docs/`
- `.claude/rules/powershell-standards/`
- the `powershell-*` skills under `.github/skills/`, `.claude/skills/` and `.agents/skills/`
- `.github/scripts/Invoke-CredentialScan.ps1`

**The next sync overwrites those files.** A local edit there is silently reverted, and a file
the standards stop producing is deleted. Changes belong upstream in the standards repository.
`AGENTS.md` is this repository's own, and the installer leaves it alone. So are the other parts of
the credential scan: `.gitleaks.toml`, `.gitleaksignore` and the `credentials` job in
`quality-gates.yml`. The job names the scanner's version and the hash of its archive, and a sync that
brings a new script does not move them: they are changed here, by hand and together.

This file is not one of them, so it is the right place for anything specific to this
module. What follows is *not* general convention - it is the set of local invariants that
look wrong or arbitrary until you know why, and that are cheap to break by accident.

## Invariants

### `RequiredModules` is empty, and a contract test enforces it

The providers do not share a platform. Entra and Okta reach a REST API from any host; AD
needs RSAT's `ActiveDirectory` and `GroupPolicy`. Declaring those would impose a
Windows-only, RSAT-only dependency on somebody seeding an Okta org from a container, so the
AD provider imports them at connect time and says so clearly when they are absent. The same
goes for the Graph SDK: authentication is a client assertion signed with in-box .NET types
and every call goes through `Invoke-WebRequest`.

`Module.Contract.Tests.ps1` fails on any `RequiredModules` entry, and the Linux job in
`quality-gates.yml` imports the module where none of those modules could exist.

### Providers are discovered, not listed, and load in a fixed order

`Core` first, because providers call into it. Then, for every folder under `Providers/`, its
`Private/`, then `Public/`, then its `Initialize.ps1`, which holds the provider's module-scope
state. Then the shared dispatchers in `Public/`. A provider appears by existing.

`Initialize.ps1` exists because the Okta seed domain once lived in that provider's old root
module and was lost in the consolidation. Nothing failed at import; the `-replace` that used
it matched an empty pattern and mangled an app URL while reporting success. A contract test
now proves every `$script:` variable a provider reads is assigned somewhere.

Every provider has one, because it also starts the connection: it assigns
`$script:<Provider>Connection = $null`. The module sets strict mode, and under it a read of a
variable nothing has assigned is an error, so a check for a connection made before any
`Connect-*` fails instead of answering no. For the same reason a disconnect sets the variable
back to `$null` and never removes it. Two contract tests in `Module.Contract.Tests.ps1` hold
this for every provider, present and future: one imports the module in a runspace of its own
and requires every connection name the source declares to be assigned and empty, and one
refuses a `Remove-Variable` of a connection anywhere in the shipped code. Seven identical
assignments look like something to tidy away; they are the rule.

Every provider shares one session state, so two providers defining the same function name
means the second silently wins. The contract test checks for that too.

### The edition is read once, in `Core/Get-TestRuntime.ps1`, and nothing else tests `$PSVersionTable` for it

The module runs on Windows PowerShell 5.1, because a freshly built domain controller has nothing
else, and on PowerShell 7.6, which the REST providers are better served by. `Get-TestRuntime`
detects what the running PowerShell can do - on the cmdlet, never from a version number: a
parameter that exists on `Invoke-WebRequest` is one that works - caches the answer in
`$script:TestEnvironmentRuntime` at import, and `Get-TestEnvironmentRuntime` shows it. Everything
that differs by edition reads that object; a new `$PSVersionTable.PSEdition` test elsewhere is the
old scattering coming back.

What it decides today lives in two places. `Export-TestEnvironmentReport` passes
`-NoTypeInformation` to `ConvertTo-Csv` only where `Capability.CsvTypeInformationOptIn` says the
cmdlet would otherwise write a `#TYPE` line, because on PowerShell 7.7 the switch is obsolete and
warns on every call. The rest lives in `Invoke-TestWebRequest`: with `-SkipHttpErrorCheck` (PowerShell 7)
a failed response comes back as a response and its body is read like any other; without it
(Windows PowerShell) the cmdlet throws and the body is read once from the exception's response
stream. Either way the caller gets the one shape `New-TestWebRequestError` builds - an integer
`Response.StatusCode`, a hashtable `Response.Headers` with each value one string, the body in
`ErrorDetails` - so a provider's retry loop and its `Get-<Provider>ErrorDetail` read one thing and
nothing outside Core touches a response stream. TLS 1.2 is added only where the edition needs it.
HTTP/2 is deliberately not requested: `-HttpVersion 2.0` was tried on 7 and a core-tier PingOne seed
measured 25 seconds with it and 25 without, twice each, so it is not a decision the runtime makes. A
transport failure with no response propagates untouched. The two things that are the same on both editions - bodies as UTF-8 bytes, responses
decoded from raw bytes - are in the section below and are not optional on either.

Two lessons from building it, both in the suite: a `WebHeaderCollection` assigned from an `if`
expression arrives as an array of its key names, because a statement's output is enumerated on the
way out, so it is assigned inside the branch; and Windows PowerShell rewraps a bare thrown
exception and loses a member added to it, so a test fake that needs `Response` on its exception
throws an `ErrorRecord`.

### FreeIPA sends in batches; Authentik works on a runspace pool; both keep the row as the unit

The FreeIPA seed steps for users, hosts and DNS records decide each row one at a time - the
`ShouldProcess` call, the options, the lifecycle - and send the resulting commands fifty to a
request through `Invoke-FreeIPABatch`, the realm's JSON-RPC `batch` method. The batch answers one
result per command in order, so a refusal still names its row; `IgnoreError` works per command as
it does on `Invoke-FreeIPARequest`; and a request the realm could not take fails every command in it
rather than leaving any unanswered. The unit suites mock `Invoke-FreeIPABatch` with a shim that
records each command as if it had been a call of its own, so the assertions stay about the commands.

Authentik has no batch endpoint, so `New-AuthentikUser` and the teardown's sweep run their requests
through `Core/Invoke-TestParallel.ps1`, a runspace pool whose workers import the module. A worker
has the module's functions and none of the session's state: `$script:AuthentikConnection` is `$null`
there, so the block takes the connection through `-Parameter`, and a contract test refuses any
`$script:` read inside a worker block, as it does inside a `Start-Job` body. Pester mocks do not
reach a worker either, so the Authentik suites mock `Invoke-TestParallel` with a body that runs the
block inline; a suite that forgets to would call the real instance URL from the workers and fail on
DNS rather than pass. The groups sweep asks for one worker, because a group is deleted before the
group it nests under and that order has to hold.

A job can neither ask for confirmation nor write a `What if:` line, so the AD user and device steps ask
before a job starts: `Request-ADTestNewRow` reads which rows exist, calls `ShouldProcess` for each of the
others, and the jobs get the approved ones. Nothing in a job tests `$WhatIfPreference`. `Remove-Job` and
`Stop-Job` carry `-WhatIf:$false -Confirm:$false`, because they inherit both from the step and then print
the whole script block as their target; a contract test holds every such call to it.

`New-ADEnvironment` asks `ShouldProcess` about a whole step only outside a preview. Under `-WhatIf` it runs
every step, because the step is what names its objects, so each step has to preview without a failure in a
domain that holds no seed: a unit or an account that is not there yet is no error then.

The Active Directory user and device steps stay on `Start-Job`, a process per batch, and that is
not an oversight. Moving them onto the pool was tried on 2026-09-16 and measured on the lab domain
controller: the users were created in 10 seconds instead of 28, and then 270 of 310 manager
assignments failed with "invalid enumeration context" and "a connection to the directory was
unavailable", and the device step took five and a half minutes instead of 33 seconds with 148
failures. The RSAT `ActiveDirectory` module keeps one ADWS session per process, and runspaces in
one process trample its enumeration contexts; a process per batch is what keeps them apart. The
jobs cost the marshalling through `-ArgumentList`, and they are worth it.

### Never read module scope inside `Start-Job` or a worker block

A job and a worker runspace both start without this session's state: `$script:Anything` is empty
there, and in a job the module's functions are undefined as well, and neither fails loudly. The AD
provider once did this for its prefix: a live run created 688 computers with no prefix and silently
failed to create all 296 users. Pass values through `-ArgumentList` on a job and `-Parameter` on the
pool. The same goes for the controller the AD connection pins its calls to: the pin is module scope,
so every AD job takes `$Server` and sets its own, or discovery in the job hands back a controller
that is registered and switched off. A contract test walks every `Start-Job` body for `$script:`
reads and module-function calls, and every `Invoke-TestParallel` block for `$script:` reads. Through
`Tests/Helpers/CommandAst.ps1` it reads every block a call is given, on the call or in a splatted
table whatever the key, and fails a splat whose table it cannot read as well as a call with no
block. It follows the variable along every path the source can take to the call - branches, loop
passes, a `try` that stops anywhere, a jump out, a later call of the function - and judges every
hashtable literal the variable can hold there. A key added after the literal, a table built from
another, and a path with no assignment are unreadable, because no literal shows what the call gets.
A block given to `ForEach-Object`, `Where-Object`, `.ForEach()` or `.Where()`, or dot-sourced, runs
in the scope around it, so an assignment there is one to the outer table. The module functions it
looks for are the ones the module's source defines, not a naming pattern. It counts the calls, so
adding or removing a job or a worker call means changing that count too.

### The AD commands keep a `Test` infix; the others do not

`New-ADUser`, `New-ADGroup`, `New-ADComputer` and `Get-ADDomain` are real RSAT cmdlets. A
function of the same name would be found ahead of the cmdlet for everything else in the
session, so the AD provider exports `New-ADTestUser` and friends. Entra and Okta ship no
cmdlets to collide with, so theirs are `New-EntraUser` and `New-OktaUser`. This is
collision avoidance, not taste, and it must not be "tidied".

### `ZZ-TEST-` is the prefix and `ZZ-TEST-seed` is the tag, everywhere

Defined once in the root module as `$script:TestEnvironmentDefaultPrefix`. A prefix that
differed by provider could not find this module's objects across a hybrid estate. `ZZ-`
sorts seeded objects to the bottom of a console listing; no wildcard characters, because
they need escaping in an LDAP distinguished name and are rejected in an Entra
`mailNickname`. Where the tag is *stored* differs per provider (`adminDescription`,
`description`, a custom Okta profile attribute, the free-form `attributes` of an Authentik
user or group and the bracketed tag in an Authentik application's description, and a custom
`zzTestSeedTag` user attribute on PingOne, because a PingOne user has no description field, and a
custom `zztest_seed_tag` user field on OneLogin for the same reason), but the value never does.

### The shared people's names live in one file, and bulk membership is sampled by hash

`Core/Data/SeedPeople.csv` holds the names of every person more than one provider seeds: the nine
written in other writing systems and the nine core people in common. The four seed generators read
it and keep only what is theirs - department, title, manager, population, lifecycle - so one identity
exists in every lab and a name cannot drift between providers, which is what hybrid identity matching
across them depends on. It once did: one person was Owen in two providers and Orla in two others.
The decomposed José lives there as a codepoint sequence, and `SeedPeople.Tests.ps1` pins it, checks
that every generator reads the file, and reads every provider's users file to confirm each shared
person carries exactly the shared names.

The groups nothing in the AD data decides take a sample of the population. The sample is the people
whose hash with the group sorts lowest, never an index into a pool: indexing meant that adding one
person anywhere in the AD data moved every sampled membership in every provider, so a one-row change
produced a five-hundred-line diff and a churned membership could hide a real one.

The login key, the hash and the sampling rule are `ConvertTo-Key`, `Get-StableHash` and
`Select-StableSample` in `Core/Tools/SeedGeneratorHelper.ps1`, which every generator dot-sources.
Each provider samples its own pool under its own group names, so the labs' samples differ by design;
what one rule guarantees is the property above. The helpers were once five copies and the rule three,
and nothing kept them identical: a change to one copy would have given that provider other logins,
or reshuffled its samples on the next one-row change. `SeedGeneratorHelper.Tests.ps1` pins their
values, proves a new person moves at most one member of a group, and fails a generator that defines
its own copy or sorts on a hash of its own. The root module loads only the files directly under
`Core`, so the helper never becomes module code.

Every generator writes its files through `Write-SeedCsv` in the same file: UTF-8 with a byte order
mark and CRLF, through `System.IO.File`. `Export-Csv -Encoding UTF8` writes a mark on Windows
PowerShell 5.1 and none on 7, so two generators that used it wrote different bytes on each. The
same suite regenerates every provider's data and compares it byte for byte with the committed
files, and because the suite runs on both editions, so does that comparison. A generator's path
defaults are set in its body, not its `param()` block: 5.1 leaves `$PSScriptRoot` empty while it
binds the defaults of a script run with `-File`, and a contract test refuses such a default in
any script that runs on 5.1.

### Some safety properties have no parameter, by design

A seeded Conditional Access policy is report-only or disabled and the module cannot create
an enforcing one. A seeded PIM role eligibility is eligible and never active. Both are
asserted by tests under `Tests/Unit/Providers/Entra`, and the tests exist so that adding
`-Enabled` or `-Activate` as a convenience is caught as the regression it would be.

The Authentik analogue: a seeded flow never becomes anyone's default. `New-AuthentikFlow` never
writes to the brand and never creates, edits or binds anything to a flow whose slug lacks the
seed prefix; a seeded flow is attached only to providers behind seeded applications.
`New-AuthentikFlow.Tests.ps1` asserts both and that no switch exists to change them.

The FreeIPA analogue: a rule the realm shipped with is never touched. `allow_all`,
`allow_systemd-user`, `global_policy`, the stock privileges, `ipa-http-delegation`, the Default
Trust View, the `default` automount location, the automember default groups, the stock CA ACL
`hosts_services_caIPAserviceCert` and the shipped certificate profiles are never created,
modified, enabled or disabled; every HBAC, sudo, RBAC, policy, delegation, view, automount,
automember and CA ACL request names an object with the seed prefix, and a stock service,
privilege, profile or CA may only be a *member* of a seeded one. An automember rebuild is always
scoped to the seeded users and hosts by name, never the realm. A certificate is proved by its
owner - the CA is asked what the seeded principals hold, never for a subject pattern - and is
only ever revoked, by the hex serial the CA returned, because a CA has no delete and Windows
PowerShell cannot hold the decimal serial exactly. The seed never writes into the realm's DNS
zone: its hosts live in a zone of their own under the realm's domain, with a reverse zone for a
private /16, and a zone is the seed's only by the SOA contact it wrote - a zone of the seed's
name with any other contact is refused, never modified, never adopted. That is why a seeded host
is `zz-test-web01.zz-test-lab.<domain>`; `Get-FreeIPASeedZone` is the one place the zones are
derived. The realm refuses a host whose address a record already holds, also the seed's own that
a deleted host left behind, so `Get-FreeIPAHostAddressPlan` decides from those records what is
sent. A RADIUS proxy carries the marker in its description; an external identity provider has no
description and is owned by its prefix alone, like a permission. Their secrets are generated,
sent once and never kept: nothing in the module can read one back, and a re-run never rotates
one. A seed file references a stock object solely through a `builtin:` marker from a short
allowed list, and `SeedData.Tests.ps1` refuses every other reference to one.
`New-FreeIPAHbacRule.Tests.ps1` asserts no request reaches an unprefixed rule and no switch
exists to change that.

The PingOne analogue: no seeded population is ever the environment's default, because the default
decides where every user created without a population lands, and no public client (a single-page or
native application with no secret) is created without S256 PKCE. Neither has a parameter;
`New-PingOnePopulation.Tests.ps1` and `New-PingOneApplication.Tests.ps1` assert both. PingOne's own
applications and built-in resources are matched by type, never name, and never touched.

The OneLogin analogue: nothing seeded can reach a real person and nothing real is pulled into the
seed. No mapping is created without a condition that the `zztest_seed_tag` field holds the tag, with
match all, so an enabled mapping can act on seeded people and nobody else. The Smart Hook is always
disabled and gated on a seeded role; the self-registration profile is always disabled, moderated,
lab-domain only and given no default role or group; a policy is never the default and is attached to
seeded groups only; only seeded apps are clients of seeded API servers; an app rule sits on a seeded
app, names seeded roles and has a fixed action; an MFA factor is never turned on for the account and
is enrolled verified on seeded people only; and every directory identifier a person carries is under
the prefix or the lab domain, with phone numbers in 555-0100 to 555-0199 only, so nothing joins to a
real account. None of it has a parameter, and `New-OneLoginStep.Tests.ps1` asserts each and that no
step has a parameter that could loosen it.

### The Entra connect reads the tenant's licences once, and unknown means attempt everything

`Get-EntraCapability` runs inside `Connect-EntraEnvironment` and puts `Capabilities` on the
connection: `Known`, `EntraP1`, `EntraP2`. `New-EntraEnvironment` skips Conditional Access
policies without P1, and role eligibilities without P2 or Entra ID Governance, with one message, and
the report and the verifier do not ask Graph for eligibilities that a tenant without either cannot
hold. `EntraP2` is true for both licences. The rule that keeps
this safe: `Known = $false` - the app could not read `/subscribedSkus` - means every step runs, as
it did before the probe existed. The probe may remove noise; it may never remove a step the
tenant would have run. Teardown deliberately ignores it: without a licence Graph refuses the read of the
eligibilities, and a refused read proves nothing by itself. Microsoft documents that eligible assignments
are removed when a licence expires, which was not measured, and deleting the role definitions would orphan
any that is left. So a teardown keeps the seeded role definitions on such a tenant, until #517 decides.

### Every HTTP provider handles text encoding the same way, and none of it is optional

Windows PowerShell 5.1 corrupts non-ASCII text in both directions, silently, and PowerShell 7 hides
both faults, so a provider tested only on 7 looks correct. Every HTTP call the module makes therefore
goes through `Core/Invoke-TestWebRequest.ps1`, which is the one place these four things are done. A
new provider calls it and never calls `Invoke-WebRequest` or `Invoke-RestMethod` itself; the
provider's own request function adds only the base URI, the authorization header, its paging shape
and its error and retry handling:

- **Bodies go out as UTF-8 bytes** with `charset=utf-8`, never as a string. 5.1 sends a string body as
  ISO-8859-1 when no charset is named, whatever the machine's code page. Observed against PingOne: a
  plain `é` went out as the lone byte E9 and was stored as U+FFFD, so every accented Latin name was
  corrupted, and a combining accent, a Han character and an astral pair were each stored as `?`. The
  service accepted every request.
- **Responses are decoded from `RawContentStream` as UTF-8**, never from `.Content` or through
  `Invoke-RestMethod`. 5.1 decodes by the declared charset and falls back to Latin-1; Okta declares
  none, which turned every accented name into mojibake. A service that declares UTF-8 today is not a
  reason to trust it, because the header is not this module's to control.
- **TLS 1.2 is added on the Desktop edition**, only ever adding to the enabled set, and only to a
  set that names nothing newer than TLS 1.1; a session restricted to TLS 1.3 is not loosened.
  `SystemDefault` is the value 0 and means the operating system chooses,
  so `-bor Tls12` on it gives `Tls12` alone and pins the whole session to TLS 1.2: the module did
  that on every current Windows through 1.5.0. `Core/Resolve-TestSecurityProtocol.ps1` is the one
  place the decision is made, a pure function so it is tested on both editions. PowerShell 7
  negotiates on its own, and `Get-TestRuntime` is what says which this is.
- **The progress bar is suppressed** around `Invoke-WebRequest`, which on 5.1 costs more than the calls.

FreeIPA reaches the same result through `HttpClient`: `StringContent` with UTF-8 out, and
`ReadAsByteArrayAsync` decoded as UTF-8 in. `Invoke-TestWebRequest.Tests.ps1` pins all four things
once, and the Okta, Entra, Authentik and PingOne `Invoke-*Request` suites each still pin both
directions through their own function: a test that the body reaches `Invoke-WebRequest` as UTF-8
bytes, and a test that an accented response is read correctly from the raw stream. FreeIPA's encoding
lives in `Send-FreeIPAHttpRequest`, the one function every other FreeIPA suite mocks away, so
`Send-FreeIPAHttpRequest.Tests.ps1` runs the real function over a compiled stub `HttpMessageHandler`
and pins both directions there, with no request leaving the process.

These lessons were in the code from 1.0.0 and not written down, and the PingOne provider was written
without them. It shipped a string body, and the fault was found only because the seed data carries
writing systems beyond Latin. **Verify a round trip on Windows PowerShell 5.1, and compare by codepoint
or with an ordinal `[string]::Equals`** - never by `.Length`, which three question marks standing in for
a three-unit name pass, and never with `-eq`, which is linguistic and calls a decomposed and a
precomposed name equal.

### One rule decides whether a failed request is sent again, and a failure ends outside its loop

`Core/Test-TestRequestRetry.ps1` answers for every REST provider: a 429 and a 5xx for every verb, and
a connection that dropped for a GET and a DELETE only, because a POST whose reply was lost may have
created its object. A DELETE that worked and lost its reply is answered 404 when it is repeated, so
every deletion takes a 404 as done. On Entra a 404 can also be a replica that has not caught up, so
`Invoke-EntraRequest` takes it as done only for a DELETE it has itself repeated, after the attempts
that `-RetryOnNotFound` allows.

The request functions raise their final error after the retry loop, never with a `throw` in its
`catch`, and follow it with `return`. With `-ErrorAction SilentlyContinue` from any caller and no
`try` up the stack, PowerShell steps over a `throw`: it goes on with the next statement, or, from
inside a `catch`, after the whole `try`. In the loop that was the next attempt, without end, and
after a refused next-page link it was the request to the other host. A `return` directly after a
`throw` in the `catch` does not help. Pester hides this, because it runs every `It` inside a `try`;
`RequestFailure.Tests.ps1` uses a runspace of its own, and a contract test holds every `while` loop
to the rule.

### A shared command finds the provider's command in one place, and ends with `ThrowTerminatingError`

Every command in `Public/` that hands its work to a provider asks `Core/Resolve-TestProviderCommand.ps1` for
the name of the provider's command, in `begin`, and passes its error on. The helper is why "not connected" has
one wording and one id. A contract test requires the pattern that the command asks for to be the one its
`dynamicparam` mirrors.

`Connect-TestEnvironment` has one duty more, because a script can go on after it: when it fails, no provider is
active and the earlier connection of the provider it names is gone. The component commands read
`$script:<Provider>Connection` and never the active provider, so a connection that was left there took the
writes meant for the one that was refused. It does this for every provider in one place, and a provider's own
connect command need not.

#80 replaces `throw` and `Write-Error -ErrorAction Stop` with `$PSCmdlet.ThrowTerminatingError()`, one folder
at a time. A contract test in `Module.Contract.Tests.ps1` lists the folders that are done, and each conversion
adds its own. It cannot be a search and replace: `ThrowTerminatingError` ends only the function that calls it,
so a caller that has no `try` goes on with nothing in its hand, and in a teardown that is a proof of ownership
that failed. Every call to a converted function is therefore in a `try`, or is the last thing its caller does.

### A credential goes only to the origin that was asked

`Invoke-TestWebRequest` passes `-MaximumRedirection 0` and turns a 3xx into the error
`TestWebRequestRedirectRefused`; the FreeIPA `HttpClientHandler` has `AllowAutoRedirect` off, in
the compiled handler and the plain one. Nothing follows a redirect. Measured against a local
server on both editions: with redirects on, `Invoke-WebRequest` drops the `Authorization` header
on the redirected request and turns a POST into a GET, so no authenticated call can have been
relying on one, and a refused redirect arrives as `MaximumRedirectExceeded` with no response on
the exception, so the `Location` cannot be read.

The Okta, Entra and PingOne request functions page by following an absolute link the response
names. Each calls `Test-TestSameOrigin` first and ends with an error when the link has another
scheme, host or port, before the token is sent there. Authentik pages by number and OneLogin by
cursor, so they build their own address. A new provider that follows a link from a response
needs the same check.

### The PingOne token comes from the worker's home environment

A worker application's token endpoint belongs to the environment the worker lives in, not the one it
manages. On a trial that is usually Administrators while the objects go into a sandbox, and asking
the sandbox's endpoint is refused with `invalid_client` - the same message as a disabled application
or a bad secret. The connection therefore carries `AuthEnvironmentId` separately from
`EnvironmentId`. `Invoke-PingOneRequest` is the only function that touches the management API, and
the one the tests mock; it follows the encoding rules above, and it emits paginated items one by one
rather than as a wrapped array, because a wrapped array survives `foreach` and breaks `| Where-Object`.

### OneLogin proves most objects by what they hold, and is sized to a trial

A OneLogin role, group, policy, mapping, app rule and Smart Hook have nothing but a name, or not even
that, and the provider is meant to be safe in an account real people sign in to, so
`Get-OneLoginSeededObject` proves each by its contents: a role by the prefix, no administrators, at
least one member, and nothing but proved seeded people and apps in it; a group likewise, with no
policy but a prefixed non-default one; a policy by being used by proved seeded groups alone; a
mapping by the seed-tag condition, match all, and add-role actions; an app rule by the seeded app it
sits on; a hook by the marker line first in its code. A mapping, rule or hook may name a seeded role
or one that no longer exists, and a group may name a policy that no longer exists - teardown deletes
both, and a re-run must still prove what is left - but never one that exists and is somebody else's. An empty prefixed role is refused like one holding
a real person. Group detail and hook code are read one by one, because the listings leave out
administrators and code.

That has three consequences that look like over-engineering until you know why: the seed never
creates a role, group or policy nobody in the chosen tiers will hold (`Get-OneLoginSeedScope`),
teardown proves everything before it deletes anything, and `-Keep` keeps whatever the kept type is
proved by, closed over `$script:OneLoginProofDependency`, and names what it added. The seed steps
reuse a prefixed role, group or policy only under `-AllowEmpty`, which accepts an empty one and
nothing else foreign; teardown never passes it.

OneLogin does several things without an error, each found against the live trial, and the seed data
and `SeedData.Tests.ps1` are built around them: a person is approved only while a licence is free
(a trial has twelve, the owner among them) and is otherwise made Unlicensed while the create answers
Approved; a role grant is accepted for anyone and kept only for an Approved person whose status is
1 to 5 (`$script:OneLoginRoleHolderStatus`); a rejected person is kept out of groups too;
Unactivated and Unapproved do not stay put, and nor does a Locked status sent on a create or update,
so the Locked person is created Active and locked for a year through v1 `lock_user`, which holds on a
licensed person only; and a trial allows five roles, Default among them, and five apps. So ten Core
people are Approved, the writing-system cohort and every Bulk person are Unlicensed, and roles go
only to people who can hold them. The user listing leaves out `custom_attributes`, `role_ids`, the
manager and the directory fields unless `fields=` names them, and without the custom field no seeded
user can be proved - the first live seed proved nobody for exactly that reason, so every listing
names `$script:OneLoginUserFields`. A role grant becomes visible some seconds after it is answered,
sometimes minutes, and occasionally only when sent again; `New-OneLoginUser` waits up to four minutes
and re-sends, so the teardown or verification that follows finds provable roles. A body that is a
JSON array of ids is sent pre-serialised, because a one-element array piped to `ConvertTo-Json` is
the bare number. Mappings and app rules list only enabled ones unless `enabled=false` is asked for
too; the two lists are joined with `@(& $list a) + @(& $list b)`, because a single result from
either is not an array and `+` then fails or concatenates the wrong thing - that once left a mapping
and a hook orphaned. A Smart Hook DELETE answers 202 with a plain-text body, which
`Invoke-OneLoginRequest` returns as a string rather than parsing.

An app's client secret is in the answer to its creation and in no later read, so it is dropped
unless `-SaveAppSecret` asks for it, and then kept for the two confidential clients only, one
record per app id through `Export-TestCredentialRecord`. Teardown is what stops those records
building up: it deletes each with its app and, against a listing of every app in the account,
any whose app is gone; never under `-WhatIf` or `-Keep Apps`, never another account's, never a
file whose content disagrees with its name. `OneLoginAppSecret.Tests.ps1` writes the records for
real into TestDrive, so every other OneLogin suite mocks `Get-OneLoginAppSecretRecord` and none
reads the real credential folder.

### The FreeIPA provider talks HTTP through a compiled certificate validator

A FreeIPA server presents a certificate from the realm's own CA, which the machine running the
module does not trust. `New-FreeIPAHttpClient` pins that CA from a PEM rather than turning
validation off, and the check runs in a small C# class compiled with `Add-Type` on first use,
because a PowerShell script block handed to `HttpClient` as a validation callback runs on a thread
with no runspace and fails there. That is also why the provider uses `HttpClient` directly instead
of `Invoke-WebRequest`: nothing in `Invoke-WebRequest` pins an authority on Windows PowerShell.
`Send-FreeIPAHttpRequest` is the only function that touches the network and the one the tests
mock. The seed marker `[ZZ-TEST-seed]` contains square brackets, which are wildcard characters to
`-like`; test for it with `.Contains()`, never `-like`, or the pattern is refused and ownership
discovery finds nothing.

FreeIPA expires every password an administrator sets on the spot. The bootstrap changes the
service account's password as the user immediately, pushes its expiry ten years out, and
`Connect-FreeIPAEnvironment` rotates it and rewrites the record if a realm expires it anyway, unless
the new password could not be encrypted there: then it fails before it changes the password. A
seeded user whose row says `Current` gets a temporary password and then the real one through the
change-password endpoint; `MustChange` is what an admin-set password already is.

### Everything printed goes through `Write-TestInformation`, and only the module's own `-InformationAction` silences it

The seed and teardown progress, the summaries, the console reports and the bootstrap instructions
are written by `Core/Write-TestInformation.ps1` to the information stream, as a
`HostInformationMessage` so the colour travels with the text. A contract test refuses `Write-Host`
anywhere in the shipped code, because a caller cannot silence it.

`Write-Information` is silent by default, and the lines are meant to be seen, so
`Core/Get-TestInformationAction.ps1` reads the call stack: the line is shown unless a command of
this module up the stack was given `-InformationAction`, and then the nearest one's value is passed
to `Write-Information` as it was given. It is the one place that decides. The device-code sign-in
asks it too, and refuses with `DeviceCodeSignInSilenced` before requesting a code when the answer
is `SilentlyContinue` or `Ignore`, because a person has to read that code and the sign-in would
otherwise wait out its fifteen minutes for nobody. Passing the value, rather than letting the preference variable it set be inherited, is what
keeps `-InformationAction Ignore` working on Windows PowerShell 5.1, which refuses `Ignore` as a
preference value. A preference set outside the module is not read, and cannot be: a module function
sees only its module's scope and the global one. `ActionPreference.SilentlyContinue` is 0, so the
chosen value is kept as the value and never tested for truth; a version that did showed every line.

### AD group membership rules are data, and every AD search is scoped to the seed OU

`ADSecurityGroups.csv` carries each group's rule in `MemberFilter`, `MemberSource` and
`MemberLimit`, and `Resolve-ADTestGroupMember` is the only place they are interpreted. They used to
be a 68-branch regex switch on group names inside a `Start-Job` block, searching the whole domain: a
rule of "every enabled account" put twelve real accounts, Administrator among them, into seeded
groups on the lab domain and would have added everyone on a production one, and a group whose name
matched two branches counted its members twice. Every `Get-ADUser` and `Get-ADGroup` lookup in the
seed steps now takes `-SearchBase` on the seed root; `-Identity` cannot, so a device owner is kept
only when its distinguished name sits under the root. `SeedLookupScope.Tests.ps1` parses the step
files and fails on any search that is not scoped, apart from the domain-wide check that a
sAMAccountName is free, which has to be. `Request-ADTestNewRow` is the other place that searches the
whole domain: it reads which of the seed's users and computers exist before the steps ask about the
rest, and a name that is taken anywhere is not free. A test counts its two searches.
`SeedData.Tests.ps1` refuses a row that asks for members and names no rule.

### The AD provider writes DNS, but never into the domain's own zone

Seeded computers resolve, and the records live in two Active Directory-integrated zones the seed
creates: `<prefix>lab.<domain>` and `214.10.in-addr.arpa` for 10.214.0.0/16. `Get-ADTestSeedZone`
is the one place both are derived. A DS-integrated zone is a directory object, so it takes
`adminDescription = ZZ-TEST-seed` like everything else and teardown removes a zone only when it
carries the tag; one that shares the seed's name without it is reported and left alone, never
adopted. The FreeIPA provider owns 10.213.0.0/16 for the same purpose and the two ranges are kept
apart so a hybrid estate can seed both.

`Get-ADTestSeedDnsRecord` is the one list of the records the data describes. The seed writes what is
missing from it by name, type and value, and the verifier compares with it. Each reverse record is
written by itself, never with `-CreatePtr`, which writes into whatever reverse zone covers the address,
also one the step has just refused as somebody else's.

Unconstrained delegation is never seeded on an AD service account and no parameter asks for it.
Constrained delegation is, because a review has to tell the two apart, but unconstrained is a
live weakness rather than inert test data. `SeedData.Tests.ps1` pins that the data has no column
that could express it.

### Teardown asks the container, then proves ownership

Entra teardown enumerates the administrative units the module created; AD teardown
enumerates `OU=TestData` and claims password settings objects and DNS zones by the tag, never
by their names - it used to match password policies on `EdgeCase*` alone, which would have
deleted a real policy that happened to share the name; Okta reads the seed tag, takes a
linked object definition only with the prefix on both its names and the marker on both its
descriptions, and asks `Test-OktaSeededObject` about the rest: a group, a policy and the user type by
the marker in the description, an app by the tag in its profile or an address under the seed's email
domain, an event hook, trusted origin and network zone by holding exactly what their seed row holds,
and a group rule by filling seeded groups alone (a rule whose groups are gone, by its expression). The
seed steps ask it too, through `Select-OktaSeededObject`, because reusing an object makes it teardown's
to delete, and so does `Get-OktaSchemaPath`, because the attribute step writes to a user type's schema
and teardown deletes from it; Authentik
lists the users under the seed path and requires the tag on everything that can carry one; FreeIPA
filters users and hosts on the tag in `userclass` server-side and requires the bracketed marker in
the description of everything else, and asks for staged and preserved users separately because
`user-find` lists neither; PingOne asks the populations it created for their users, falls back to the
`zzTestSeedTag` attribute only once the schema confirms that attribute exists (a filter naming a
missing attribute is refused with `REQUEST_FAILED`), requires the tag and the prefix together on
everything else, and removes the attribute last because PingOne will not delete one a user still
holds; OneLogin proves a person by the tag in its custom field and the prefix, an app by the tag in its
description and the prefix, and a role, group or mapping by what it holds (see below). Nothing is
deleted for merely matching a name pattern, and the fallback
paths that run when a container is gone still refuse objects that are not ours. `-WhatIf` beats
`-Force` on every destructive command, because `-Force` defeating `-WhatIf` was the worst defect the
AD module ever shipped. The Remove suites pin it for teardown, and a contract test refuses, in every
shipped file, a condition that decides in place of `ShouldProcess` and a guard in a form it cannot
judge. It does not see a change written in both branches of `if ($Force) { } elseif
($PSCmdlet.ShouldProcess(...)) { }`, or a variable given another value besides the answer, so a new
destructive command still needs a `-Force -WhatIf` test of its own.

### A step does the same work under Stop as under Continue

The global error preference is `Stop` in a workflow step, in a script started with `-File` that
sets it as ERR-01 asks, and in the unit suite, which `Invoke-UnitTestUnderStop` runs that way on
purpose. A module function reads that global value, and under it any report of an error ends the
function where it is written, `Write-Error` and `$PSCmdlet.WriteError()` alike: nothing after it
runs, not the rest of the block and not the next item of the loop. So the `catch` for one item of
a loop writes no error at all. It adds the entry to `Errors`, does any cleanup, and adds an
`ErrorRecord` to a list, `$passOn`. The records are written once: after the loop, after whatever
the step keeps, after the result, and outside the `try`, so that the step's own outer `catch` does
not raise a second error for one a caller made terminating. The result is written outside the
`try` as well, or an error from a command further down the caller's pipeline arrives in that
`catch` and is reported as the step's. `New-ADTestServiceAccount` called `Write-Error` first in its
per-account `catch`. Under `Stop` one refused account ended the step: the half-created account the
lines below were written to remove stayed, and the passwords of the accounts already created
reached neither the vault, the file nor the result, with no later run able to generate them again.
The group step had the same order.

The test of that path existed and passed `-ErrorAction SilentlyContinue`, which is the one
argument that hides the fault. Every failure path has a test with `-ErrorAction Stop` and one with
`-ErrorAction Continue`, and the two assert the same work. Under `Stop` the call throws, so the
work is read from the mocks or from what a pipeline received: `Should-Throw` around the call, then
`Should-Invoke` or the piped result. Further tests of the same path may pass `SilentlyContinue`
to read the result in a variable, as some in `New-ADTestServiceAccount.Tests.ps1` do, but never as
the only test of it.

An orchestrator that collects its steps' errors and passes them on at the end, as
`New-EntraEnvironment` does, writes its `-PassThru` result first. It wrote the errors first, so
under `Stop` the first one ended the command and the caller got nothing for a tenant that was
seeded. A pipeline and a variable named with `-OutVariable` receive the result before the command
ends; a variable assigned from the call is not assigned then and keeps its earlier value, and the
help says so.

A command that runs steps takes each one's result through `Invoke-TestResultCall` in `Core/`, which
reads it from the pipeline rather than assigning the call and gives back the error beside it. A step
that writes its result and then ends on its own error under `Stop` would otherwise never assign it,
and the generated passwords of the service accounts and the users went with it. `New-ADEnvironment` and
`Repair-TestEnvironment` call it themselves. The orchestrators of Authentik, FreeIPA, Okta, OneLogin and
PingOne reach it through `Invoke-TestSeedStep`.

What a step still does once it has created something, or may hold a kept error, runs in a `try` of its own
as well, whatever the preference is. A lookup that threw there ended the step before its result and before
every kept error: `New-EntraUser` lost both to the listing of the administrative units, the last thing it
does, and the group, device, application and guest steps also to the lookup of members, owners and
assignees. `Add-EntraSeedContainment` places the objects for the six Entra steps that have any to place. It
ends with one error, which the step adds to `$passOn`.

A contract test holds every AD seed command to writing its result outside the `try`, and a second one holds
every step of Entra, Authentik, FreeIPA and Okta to writing its errors in the last statement of the function.
Nothing enforces it for the steps of OneLogin and PingOne, which only warn: they keep what was refused through
`Add-TestStepFailure`, and a warning does not end a step. `New-ADTestOU`, which makes one unit, writes no
error at all: it answers with a failure record, and its caller reports that.
The Authentik, FreeIPA, Okta, OneLogin and PingOne orchestrators run each step through
`Invoke-TestSeedStep` in `Core/`, which keeps a step's failures as error records for the orchestrator to
write after its result. A step of Authentik, FreeIPA or Okta keeps what was refused through
`Add-TestStepError` in `Core/`, which adds it to the `Errors` of the result and to the list that the step
writes last.
An object is in the result as soon as it stands, and each later request about it has a `try`, a
message and an error id of its own, because "not created" of an object that exists sends a person to look for
the wrong thing. The steps of FreeIPA send two kinds of later request through a function that has the `try`
and takes the two lists: `Add-FreeIPAMember` adds members, and `Set-FreeIPARuleState` enables or disables a
rule. The second answers nothing when the realm refused, and the result then has no answer either, because a
rule that was to be disabled and is not is in force. `RefusedWrite.Tests.ps1` of each of the three providers
refuses the first write of each step, each kind of later write, and each update.

### Entra lists an object after it was deleted, so a seed step does not take the listing's word

A seed right after a teardown once reused deleted applications: the listing still had them, and the step ended
without an error with a result that named objects that were gone. A seed step therefore lists with
`-SkipDeleted`. The key resolver and the steps that read a collection by themselves, for guests, eligibilities
and authentication strengths, pass the answer through `Select-EntraLiveObject`. A contract test holds both
kinds of read to it. It leaves out service principals, which are looked up by the `appId` of an application that
was checked. Teardown does not pass the switch: a deleted object costs it a request, and one that is wrongly
left out would stay behind. It is the one command that does not: the verifier, the report and the identity
snapshot say what exists, and a verification that counted a deleted user passed.

Both halves of it are needed. `$script:EntraDeletedObject` holds the ids that a teardown of this session
deleted, because for some 10 seconds every kind of read can still have a deleted object. Measured on the lab
tenant, a unit, a role and a named location too, and the units are what a teardown deletes last and a seed
lists first. Only `$recordDeleted` writes to it: a licence taken off a group is recorded as removed under the
id of the group. An eligibility that was withdrawn is remembered too. After 10 minutes an id no longer counts, because the object can have been restored.

What another process deleted is asked for in three ways, which looks like two too many. Each is behind the
others on some copy of the directory, and a read by id answers 404 for an object that was made a moment ago as
well as for one that is gone, so a 404 is asked about again and never believed at once. The recycle bin is read
with a filter on the date of the deletion, because that of a tenant in use holds thousands of objects. A read
that is refused leaves the object in.

### A lookup that failed is not a lookup that found nothing

Where the answer to a lookup decides what is removed, kept, reused or reported, the lookup is
called with `-ErrorAction Stop` in a `try`, and the `catch` tells "not there" from everything
else: `Test-ADTestNotFoundError` for the directory, `Test-EntraNotFoundError` for Graph,
`Get-TestSecretVault` for a SecretStore vault,
and for a REST provider the status its request function reports, through `-IgnoreStatus 404` where
the function has one. `Test-OktaSeededObject` reads the status from the `HTTP 404` in the message
instead. Not there is a clean answer. For anything else a helper passes the failure on with
`ThrowTerminatingError`, and the step that called it writes a warning and an entry in `Errors`,
because the step does not know what it left behind; where the answer was a proof of ownership the
object stays. `-ErrorAction SilentlyContinue` followed by a test for `$null` gives both cases the
same answer. In the AD teardown that once read an organisational unit whose contents could not be
listed as one holding nothing foreign, which is the check that decides a recursive delete; a DNS
partition that did not answer as no seeded zone; and a SecretStore vault that could not be looked
up as no vault, which left the stored passwords behind under a result with no errors.
`SilentlyContinue` is still right for a probe whose only question is whether a command or module
exists.

The `try` is as much a part of it as the `Stop`, and it needs a `catch`: one with only a `finally` does
not help. The request functions raise their failure with `throw`, and with `-ErrorAction SilentlyContinue`
from any caller and no such `try` up the stack PowerShell steps over it, so an unguarded listing reads as
empty. The Entra seed steps then made every group, location and policy a second time, because Entra lets
two objects have one name. In a seed step, a refused listing of what exists ends the step before it writes
anything. A refused read about one object, such as the scopes of one resource, leaves that object out and
goes into the `Errors` of the result and into a warning or an error, because `Errors` leaves a step only with
`-PassThru`. The steps of OneLogin and PingOne keep every failure through `Add-TestStepFailure` in `Core/`,
which does both, and a contract test refuses an entry added to the list by itself. The teardowns of the two
go through it as well. The steps of Okta, Authentik, FreeIPA and AD use it for what they skip, a row, a parent
or a manager that is not there. For what was refused the first three use `Add-TestStepError`, which keeps the
entry and the error together, and the contract test refuses an entry of their own as well. Another names, for
every provider, the steps that write a warning themselves, because a caller that reads the result would not
see it. On FreeIPA the two say that the realm has no DNS, and that the hosts get no address because the seed's
zone is not there. A seed can skip DNS, and when the zone was refused, the step that makes the zones has that
in its `Errors`. On AD an owner who is not seeded is no failure, because `-Tier Core` leaves most owners out:
the steps for groups, service accounts and devices name the objects in `OwnersNotFound`. OneLogin does the
same for a manager whom `-Tier` or `-Username` left out, in `ManagersNotFound`.
An Entra step has no `Errors`. What the data names and the tenant does not hold is an error record there,
through `Add-EntraMissingReference`, which only warns in a preview, because a preview has seeded nothing. A
policy or an eligibility is then not made at all: one without its excluded group means something else, and no
later run puts it right, because what exists is reused. For the objects that belong in an administrative unit,
a missing one is an error of `Update-EntraContainment` alone, which runs last: the steps before it only warn,
through `Add-EntraSeedContainment`, because it places their objects again.
While `Invoke-TestSeedStep` runs a step it gives the failure to `Add-TestStepFailure` too, because a step that
ends on an error writes no result, and what it had kept until then would be lost.
Two contract tests hold every seed step and the teardown of the providers that use requests: each listing has
both the `try` and the `Stop`, and each request is in a `try`. AD has no such test.
`Providers\RefusedRead.Tests.ps1` runs each step, and the teardown, with every read it makes refused in turn,
and `Entra\RefusedListing.Tests.ps1` runs the Entra steps that list, and the Entra teardown, with a listing of
each type refused. Both use a runspace, because Pester runs a test inside a `try`.

A provider's verifier and report read without a `try` of their own where nothing can be said without the
answer. The `try` that ends them is in the dispatcher: `Test-TestEnvironment`,
`Get-TestEnvironmentReport`, the first read of `Repair-TestEnvironment`, and `Compare-TestEnvironment`. It
looks like one that does nothing, because its `catch` only passes the error on.

A teardown lists each type in a `try` of its own, goes on with the types it could read, and names the
refusal in its result and in a warning or an error. What depends on the refused type is left too: on OneLogin
what is proved by it, and what proves that, as with `-Keep`; on PingOne the populations and the attributes,
when the users could not be listed. On OneLogin an object that could not be deleted keeps what proves it in
the same way, or no later teardown could claim it. A policy is proved by its groups, so it goes before them;
one that OneLogin will not delete while a group uses it is tried again when they are gone.

A vault is looked up by name only through `Get-TestSecretVault`. Five lookups that silenced the
error themselves read a failed one as no vault, and then registered a second vault or told a
person with a vault to seed again. A listing of every vault is written `Get-SecretVault
-ErrorAction Stop`: one that had no `-ErrorAction` read a failure as no default vault, and took the
default from another module. A contract test in `Module.Contract.Tests.ps1` refuses every other form
of the call. And only the store's own configuration, read by `Get-TestSecretStoreState`, decides
whether it is configured: the AD vault step once took a listing that failed for a store nobody
had configured, and set up a shared store again that another module was using. It asks
`Test-TestSecretStoreFile` first and leaves a store without a file alone, because SecretStore 1.0.6
answers the question by prompting for the password of a new store. A locked store that is set to
prompt, as a store is by default, would prompt for its own, so `Get-TestSecretStoreConfiguration`
asks in a runspace, whose host cannot prompt: the answer is the prompt's error, and that means
locked. `Unlock-TestSecretStore` then opens the store with the caller's password or a default one, and
raises the one error that names `-VaultPassword` when it cannot, so a locked store asks nobody. An
open one still asks about a secret it cannot decrypt, when the secret is read or removed, and a
runspace does not stop that: SecretManagement keeps one of its own for the process, with the host of
the command that used it first. Any other failure of that read ends the function; it once read as a
store nobody had configured. One of them has the type of the prompt's error,
`PSInvalidOperationException`: the one SecretStore raises for a store without a password whose file it
cannot read. Its `Source` names SecretStore, and it is not a locked store: `-ResetSecretStore` would
empty it.

### Reports share one shape and one file writer; the console format is each provider's own

Every `Get-<Provider>EnvironmentReport` builds its object with `New-TestEnvironmentReport` and
writes JSON, CSV and HTML with `Export-TestEnvironmentReport`, both in `Core/`. The shape is
Provider, Target, GeneratedOn, the provider's own facts, Counts, Sections and one property per
section; `Sections` is the order the console, the CSV folder and the HTML page all follow, so the
formats cannot drift from each other or from what `-PassThru` returns. The writer is the one place
a list becomes a joined column instead of `System.Object[]`, and the one place the file encoding is
decided. It builds the bytes itself rather than through `Export-Csv`, which defaults to ASCII on
Windows PowerShell and writes a byte order mark with `-Encoding UTF8` on 5.1 and none on 7, so the
same report came out different on each. Every file is UTF-8, and the mark differs by format on
purpose: a CSV section with rows starts with one and has CRLF lines on both editions, because Excel
reads a CSV without a mark in the ANSI code page and shows the seeded names as mojibake; JSON has
none, because RFC 8259 forbids it; HTML has none, because the page names its charset; an empty
section is an empty file. One rule for every format would break one of the three. The seed side of
the same decision is `Write-SeedCsv`, in the section on the shared people's names. A section that
could not be read is given to the builder as `$null`, never as an empty array: its rows and its count
are then `$null`, and every format says unknown, in the CSV file with the one column `Unread`. One
that some rows are missing from is named in `-PartialSection`: the rows stay and the count is `$null`.
A value of a row that could not be read is `$null`, named in the row's `Unread` property, which every
row of a section with such a value has. `Write-TestUnreadWarning` says it once for each kind of read,
and `ConvertTo-TestConsoleRow` turns it into the word unknown in a console table. Every date in a
file goes through `ConvertTo-TestDateText`: `ConvertTo-Json` on 5.1 writes the one from `Get-Date` as an
object and any other as `\/Date(...)\/`, and a CSV or an HTML table has it in the culture of the session.
In the object it stays a `[datetime]`. The
three parameters are the same on every provider, `-OutputFormat`, `-OutputPath` and `-PassThru`, and
Entra keeps `-Format` and `-Path` as aliases only so an old call binds; a contract test in
`Tests/Unit/Public/Get-TestEnvironmentReport.Tests.ps1` holds every provider folder to them. The
console rendering is deliberately not shared: what a person wants to see of an Okta org and of a
FreeIPA realm are different things. Every provider that stores a credential also carries
`[Alias('UseStoredCredential')]` on its own switch for it, and the same contract test pins that.

### Verification finds objects the way teardown does, and compares names by codepoint

`Test-TestEnvironment` dispatches to `Test-<Provider>Environment`, and every one of those reads the
directory through the same ownership discovery teardown uses (`Get-<Provider>SeededObject`,
`Select-ADTestOwnedObject`), never through a name pattern of its own, so what verification calls
present is exactly what teardown would remove. The one difference is an object that is gone and that
Entra still lists: teardown asks for its deletion again, and verification does not count it. The same
goes for a membership, which is matched by the id of the member there, because a group can still list a
deleted user whose login a new one has. Expected names come from the seed data through the same rule the
seed applies - the prefix, `Resolve-FreeIPASeedName`, `Resolve-PingOneSeedName`, the UPN suffix - and the
per-provider tests build a directory from the seed files by those rules and
require a pass, so a naming rule that drifts between seed and verifier fails there. Names are
compared with `[string]::Equals(..., Ordinal)` and never `-eq`, which is the point of the feature:
a decomposed and a precomposed name are equal to `-eq` and different on the wire. Memberships are
judged on what is missing only, because dynamic groups, AD group rules and FreeIPA automember rules
add members the data never lists. The result shape is built only by `New-TestEnvironmentCheck` and
`New-TestEnvironmentVerification` in `Core/`, so one renderer prints every provider. A type that could not
be read gets a check with `-Unread` and is never left out: its `Found` is `$null`, so nobody takes it for
none, and it has no part in the verdict, because a licence or a permission can be the reason. A check that
is put together from several reads goes through `New-TestEnvironmentPartialCheck`: what a refused one would
have shown is not called missing, and the check never passes on a part of the answer. AD, Okta, Entra and
PingOne ask for memberships one group or person at a time, and AD for the DNS records one zone at a time.
An answer that the object is not there, `Test-ADTestNotFoundError` or a 404, is not a refused read: its rows
stay out of `-Unknown` and count as missing. A copy of Entra that is behind answers so right after a seed, and
a check that is Unread is not one that `-Wait` reads again. `Write-TestPartialReadWarning` words both cases.

`Repair-TestEnvironment` is verification's other half: it re-runs only the orchestrator steps that
own the failed checks, by the `$script:<Provider>RepairStep` map each provider declares in its
`Initialize.ps1` (`Step`, check name to step, and `Always`, the steps every repair needs around it),
and never removes anything - an object the module owns that the data does not describe is reported
and left for teardown. A verifier that works out its expected memberships from what exists, as AD's
does with its group rules, passes the ones that hang on a missing object, so such a map also has
`Membership`: the step that writes memberships and the steps it has to follow. `Devices` is one of
them although no computer is in a group: `Mobile Device Users` takes its members from the owners of
the mobile devices. FreeIPA needs none: its expected memberships come from the data, so a host group that
is gone fails `Hostgroup memberships` as well, and the hosts step runs after the one that makes the group.
The AD owner checks read who should own an object from the data, not from what
exists, because the directory clears `managedBy` and `manager` with the person: the first verification
then names them beside the missing person, and one repair puts both back. `Update-ADTestOwner` writes
them, for the devices, groups and service accounts steps alike, and only on an object with the tag.
`Update-ADTestPrincipalName` does the same for the principal names of a service account and for its constrained
delegation: it adds what is missing and takes nothing away, and the two checks judge what is missing only. An
account can stand without either, because it is kept when the domain refuses its delegation and version 1.0.0
made it without names. A delegation to a name that no account holds would pass a check of the delegation alone.
`Parameter` names the password options of the seed that a repair passes on. An option that the map does
not name is refused before the first verification, because ignored it would be missed only when the
accounts exist, and no later run gives those a password. Okta's map leaves out the vault options although
its seed has them: only the service app step uses them, and no check belongs to that step. A contract
test holds each map to the parameters of its seed.
`LateReadDelay`, on Entra alone, says how often and how long a check that fails right after a repair is
read again, because Graph can answer from a copy that is behind. `Test-TestEnvironment -Wait` does the same
after a seed, through the same `Invoke-TestLateVerification`; without the switch it reads once, so a person
who only looks does not wait. After a teardown the lag runs the other way, and `Verify/Invoke-LiveCycle.ps1`
uses the same pauses for objects that are gone and still listed. A check that has passed stays passed,
because the next answer can come from an older copy, unless that answer judged more: the display names,
the extension values and the guest memberships are judged on the objects that exist, so they pass while an
object is missing. Waited
for is only what time can change, which `Test-TestLateCheck` alone decides, so a stray object costs no two
minutes. `SettledBy` names for each check the error ids after which it cannot pass, such as a refused
invitation. The error can come from another step than the one that owns the check: a user who could not be
created also has no manager, membership or value. One about a tag or a unit is not among them, because it
says nothing about the check. Nor is `EntraUserUpnTaken`, although it names a user the step did not create:
the UPN is held by a user that Graph does not list yet, most likely one of the seed's own, so the check can
pass on its own. The groups step reads the same listing a moment later, so `EntraGroupMemberNotFound` and
`EntraGuestGroupNotFound` are not among them either.
`MembershipCheck` names what `-SkipMembership` leaves out. `MembershipOf` names, for a membership check
that judges only the objects found, the check that finds them: `Guest memberships` and `Guests`. When that
one is late, the memberships are read again with it. A map with the delay has all four.
`Repair-TestEnvironment.Tests.ps1` reads each verifier's source and fails a map that does not cover
every judged check, so a new check has to say which step puts it back.

`Compare-TestEnvironment` is the cross-provider half: each provider's `Get-<Provider>IdentitySnapshot`
reduces the users that verification counts to a `TestIdentity` whose `Key` is the login with that
provider's additions stripped, and `Compare-TestIdentitySnapshot` matches by key, then by display
name folded for case and Unicode normalisation, and judges only the codepoint equality of the
matched names. A display name is never compared against a name composed from parts; PingOne stores
no display name and a composed one would put the family name last for the Han and Japanese people.

### The SecretStore is shared per user, not per module

SecretStore configuration is per user. One machine has one store shared by everything that
has ever configured it, and each of the three earlier modules had its own default password.
`Core/Initialize-TestSecretVault.ps1` tries this module's default and then each legacy one,
so a store configured by any of them still opens. Removing a vault must unregister it without
resetting the store other modules share, and unregister it last, only when every secret this module
stored is gone: the registration is what the next teardown finds them by. The order looks like one
to simplify, and a vault unregistered first left the passwords behind under a result with no errors.
`Remove-ADTestSecretVault.Tests.ps1` pins both. `-Keep ServiceAccounts` leaves the vault alone, because
a password whose account exists is never generated again, and refuses `-ResetSecretStore`.

Credential records live under `~/.testenvironment`, with read-only fallbacks to the folders
the earlier modules wrote. `Core/Get-TestCredentialRoot.ps1` is the one place that folder is
created and restricted, `Export-TestCredentialRecord` and `Import-TestCredentialRecord` are the one
place a record is written and read - the protected secret or the vault pointer, the UTF-8 bytes
with no byte order mark, the folder and file restricted to the current user, a record that lies
about its protection refused - and each provider's `Export-<Provider>Credential` and
`Import-<Provider>Credential` name only the fields its record carries. The Okta version 1 record
predates the shared shape and is read by the Okta wrapper alone. `Remove-TestCredentialRecord` is the
one place a record and its vault secret are deleted, the secret first: the record is the only pointer
to the secret, so one whose secret could not be removed is kept, and so is one that cannot be
interpreted. A vault that is not registered is a secret that could not be removed: the store behind it
still holds the secret, and `Remove-TestVaultSecret` says so with an error of its own. That error names no
extension module as a fact, because a record can point into a vault of another extension, and a teardown
that looks for the secret in the wrong store takes it for gone. A record whose
account still exists is kept too, because the credential in it still works. The account that the record
itself names decides, and the caller looks it up in the `-FindAccount` block: the record is kept for each
host, so it can belong to an account of another prefix or label that the teardown never looked for, and a
failed lookup or a record that names no account keeps it as well.
`Assert-TestCredentialRecordFree` is the same rule for a bootstrap, asked before its first change: a
record of another account that still exists is never written over. Both are given the provider's
`Get-<Provider>CredentialRecordAccount` as the block, with its connection and the accounts to skip in
`-FindAccountParameter`, so the bootstrap and the teardown read a record alike and the block reads
nothing from the scope around it. `Get-<Provider>ServiceApp` asks through the same function. An Authentik
number that belongs to another name is an error there, because an instance rebuilt at the same address
gives the numbers out again and a renamed account keeps its own. The caller gives the
path, and `-VaultPassword` for a store with a password of its own, never the pointer. It reads that from the record's text and not through a provider's import, which
fetches the secret, so a locked store once read as a record with no pointer, and the Okta teardown
deleted the file. `Unlock-TestSecretStore` holds the one list of default passwords that reading,
removing and the two functions that set a vault up try, and it tries them on a locked store only:
SecretStore keeps a password it has declined, so offering one to a store its user had already opened
locks it, and one offered to a store that was never set up creates it.

A record holds a secret only where DPAPI can encrypt it, which is Windows, and not every session there:
one without a loaded user profile cannot. `Protect-TestSecret` is the one place that decides, by
encrypting. `Core/Assert-TestSecretProtection.ps1` is the guard in front of a change, and it asks
`Protect-TestSecret` with a throwaway value unless `-UseSecretStore` was given. It once compared the
platform's name instead, and a Windows session that could not encrypt then deleted the old account,
made the new one and lost its credential. A command calls the guard before it creates or rotates
anything: a secret that cannot be saved is lost, and the account that it belongs to is left behind. A
record that an earlier version wrote unprotected is still read, with a warning. A message that tells a
person to save a credential again ends with `Get-TestSecretStoreHint`, which names the switch where the
command is refused without it. The guard ends the command only where a `try` is up the stack, so a
caller without one wraps the call and raises the error again; the tests of it run in a runspace without
a `try` for that reason.

The private key of the Entra service app follows the same rule although it is never in a record. It goes
to the certificate store, which Windows encrypts with DPAPI and which .NET keeps on Linux as files that
hold their keys unencrypted, so `New-EntraServiceApp` calls the same guard. macOS is refused with
Linux: its keychain is a different store, and nothing here has been run against it. A key that an earlier
version stored there never connected, because `Get-TestCertificate` searches the `Cert:` drive, which only
Windows has; `Get-EntraStoredCredential` now ends with an error that names the replacement, and
`Get-EntraBootstrapState` suggests it. `New-EntraServiceApp` removes the old certificate and its key once
the new ones are saved, through `Remove-TestCertificate`, and only the one that the record it writes over
names, because any other in that store is somebody else's.

A record that is written over can be the only thing that names a secret in a vault, and the secret then
goes with it. `Get-TestReplacedSecret` reads the old record and answers `Overwrite`, `Remove` or `Leave`,
and `Remove-TestReplacedSecret` acts on that once the new record stands. `Export-TestCredentialRecord`
calls both for every provider, and `New-EntraServiceApp`, which writes its own record, for the key and the
password beside it. A bootstrap calls the first one before its question as well, so that the question
names the secret and a vault that cannot be looked up ends the command before its first change. The secret
of a record that does not name the same service is left and named in a warning, and so is one whose removal
failed. Whether two places are one is asked of `Test-TestSameVaultSecret`, and never decided by the vault's
name. SecretStore keeps one store for each user and ignores the name, so a secret of the same name under
another SecretStore vault is the same secret, and removing the "old" one deleted the key just stored.

### Help is compiled, and stale help beats correct help

`docs/TestEnvironment/*.md` is the source; `en-US/TestEnvironment-Help.xml` is the artifact.
After editing anything under `docs/`, run `./Build/Build-Help.ps1` and commit the rebuilt
MAML in the same change. The `help` job in `quality-gates.yml` compares a fresh build against
the committed file byte for byte, and PlatyPS is pinned to 1.0.4 there because a release that
changed the emitted XML at all would fail that comparison for a reason nobody changed.
`Build-Help.ps1` requires and imports that version exactly, so no other version ever builds the file: it
has to be installed, beside a newer one if there is one, and a session that has already loaded another
version ends with an assembly error and needs to be a new one. A contract test holds the workflows and the script to one version; move them together,
rebuild, and commit the help in the same change.

`.EXTERNALHELP` means a user is served the stale content rather than falling back to anything
correct, which is why the staleness gate is a hard failure.

### The MAML filename carries a capital H

`en-US/TestEnvironment-Help.xml`, matching every `.EXTERNALHELP TestEnvironment-Help.xml`
keyword. `Export-MamlCommandHelp` produces that name while most documentation writes
`-help.xml`. On Windows the mismatch is invisible; on a case-sensitive filesystem `Get-Help`
silently falls back to a reflected stub and every command loses its help. The Linux jobs exist
to catch exactly this, and `Build-Help.ps1` asserts the produced name rather than assuming it.

### Only exports carry `.EXTERNALHELP`; the provider commands behind them do not

Each provider's `Public/` folder holds both exported commands (`New-EntraUser`) and the
connect, seed, report and teardown commands that are reached only through the shared
dispatchers (`New-EntraEnvironment`). The dispatchers mirror those commands' parameters, but
they are not exported, PlatyPS never sees them, and they keep full comment-based help. An
exported function's comment block is `.EXTERNALHELP` plus a one-line `.SYNOPSIS` and nothing
else; the prose lives in its Markdown. `Build-Help.ps1` resolves each export to its file
rather than sweeping the folder, and `Module.Contract.Tests.ps1` pins both halves.

When adding an exported function, write full comment-based help first, run
`New-MarkdownCommandHelp` to seed the Markdown from it, and only then add `.EXTERNALHELP` and
trim the block. The other order produces empty templates with no error.

### The compatibility shims depend on a private helper's name

`ADTestEnvironment`, `EntraTestEnvironment` and `OktaTestEnvironment` survive as shims in
the repository this module was split from. Each reflects its parameters by running the
*private* `Get-TestProviderParameter` inside this module's scope. Renaming that helper, or
changing its `-CommandName` contract, does not break the shims visibly: they import cleanly,
list every command, and export parameterless signatures that fail only when somebody passes
`-TenantId`. Treat the helper's name and signature as public.

### `Tests/Stubs` is appended to `PSModulePath`, never prepended

The stubs are generated stand-ins for the RSAT and SecretManagement cmdlets the AD suites
mock. Pester cannot attach a mock to a command that does not exist, and no CI runner has all
of those modules; the table in `Tests/Stubs/README.md` says which has what. Appending means a
host that really has a module binds against the real cmdlets and exercises the true surface. The
`.psm1` files are generated by `Update-ADTestStub.ps1` on an RSAT host - do not hand-edit them.

### Never `Publish-PSResource -Path .`

This repository *is* the module root, so packaging it directly ships the working tree: the
tests, the generated stubs, `.github`, and every object under `.git`. Gallery versions can
never be deleted, only unlisted, and the `.nupkg` stays downloadable afterwards.

Always publish through `Build/Publish-Module.ps1`, which stages an **allowlist** into a
git-ignored `out/`. A new folder does not ship until it is named in `$shipFiles` or
`$shipFolders`. `Providers/` ships whole, including each `Data/` folder and the Entra
`Tools/` folder that regenerates the seed data. `en-US/` ships the compiled help and the
about topic; `docs/` and `maml/` do not ship.

### `$WhatIfPreference` is inherited by child scopes

Every staging cmdlet in `Publish-Module.ps1` is pinned `-WhatIf:$false`, or the rehearsal
copies nothing and then fails on an empty folder. `Build-Help.ps1` is called with
`$WhatIfPreference` saved and cleared, or `Export-MamlCommandHelp` compiles nothing and the
rehearsal stops verifying the very help build it exists to verify; it cannot take
`-WhatIf:$false` directly because it declares `[CmdletBinding()]` without
`SupportsShouldProcess`. Only the publish itself is gated by `ShouldProcess`. When adding a
step, decide whether it is genuinely destructive; if not, pin it. Test `-WhatIf` and
`-SkipHelpBuild` in combination, not just individually.

### Empty manifest URI keys break the pack

`IconUri = ''` is not "no icon" - the nuspec writer emits an empty `<iconUrl>` and NuGet
aborts with `IconUrl cannot be empty`. Same for `HelpInfoURI`. Omit the key entirely.
`Publish-Module.ps1` checks for this.

### Releases are tag-driven and the tag must match the manifest

`git tag v<ModuleVersion> && git push origin v<ModuleVersion>` triggers
`.github/workflows/release.yml`, which re-runs the full quality gates, verifies the tag
against `ModuleVersion`, stages, imports the staged tree in a fresh process, and publishes. It
then creates the tag's GitHub release from that version's `## [<version>]` CHANGELOG section. That
section must exist and must not be empty, or the job fails; a dry run checks it too. A release that
already exists for the tag is left as written.

A version number is consumed permanently on first publish. Bump `ModuleVersion`, update
`CHANGELOG.md`, and tag - the workflow blocks a tag that disagrees with the manifest.

The API key is the `PSGALLERY_API_KEY` repository secret, passed as an environment variable
rather than `-ApiKey`. Locally the script resolves `-ApiKey`, then `$env:PSGALLERY_API_KEY`,
then a SecretManagement secret named `PSGallery-ApiKey` in the vault `-VaultName` names, or the
default vault. The vault is always named on the call and the key stays a `SecureString` until
`Publish-PSResource`, which takes it as text.

## Targeting

Windows PowerShell 5.1 and PowerShell 7, `CompatiblePSEditions = Desktop, Core`. That rules
out the ternary and null-coalescing operators, `ForEach-Object -Parallel`, `Sort-Object -Stable`,
and anything else 7-only, anywhere in `Core/`, `Providers/` or `Public/`; a 7-only *parameter* is
used only behind a capability `Get-TestRuntime` detected, the way `Invoke-TestWebRequest` uses
`-SkipHttpErrorCheck`. The `desktop` job in `quality-gates.yml` imports the
module under 5.1 to catch it, and then runs the whole suite there, because 5.1 also differs at run
time in ways a suite run on 7 cannot see: string bodies sent as Latin-1, responses decoded by their
declared charset, a name above the basic plane measured one longer, a parameter the 7 suite passed
that 5.1 does not have. The `linux` job runs the suite as well, because the module behaves differently
there on purpose - it refuses to save a secret that it cannot encrypt, and restricts files with chmod -
and a Windows runner can only pretend. So a test says nothing about the platform unless the platform is
its subject: one that saves a credential record calls `Set-TestStandInEncryption` from
`Tests/Helpers/StandInEncryption.ps1`, one about a platform mocks `Get-TestRuntime`, and one that Windows
alone can run asks `Test-TestWindowsHost` in the same helper. A path that a mock returns and the code
under test joins or opens is under `TestDrive:`, because `Join-Path` refuses a drive that does not
exist, and Linux has no `C:`. A path that is only passed on or printed can be any text. The build script
under `Build/` is 7.6-only, which is fine: it never ships.

## Checks

```powershell
./Tests/Invoke-UnitTest.ps1             # the unit suite as CI runs it: shuffled, Result checked
./Tests/Invoke-UnitTest.ps1 -Coverage   # also measures coverage and fails below the floor
./Tests/Invoke-ScriptAnalysis.ps1       # the analyzer as CI runs it: pinned version, retried if it crashes
./Build/Build-Help.ps1                  # rebuild MAML after editing docs/
./Build/Publish-Module.ps1 -WhatIf      # full release rehearsal, publishes nothing
./Build/Measure-CommandStyle.ps1        # counts aliases and positional arguments (STY-14), changes nothing
./.github/scripts/Invoke-CredentialScan.ps1 -Scanner gitleaks   # the credential scan; downloads gitleaks
```

The credential scan reads every branch and tag, so it refuses a shallow clone. `CONTRIBUTING.md` under
Pull requests says what to do with a finding.

The analyzer run also holds every file outside `Tests/` to the layout rules in
`Tests/LayoutRules.psd1`: braces, indentation and white space as the standards set them. The test
suites are left out until #100 lays them out. `Invoke-Formatter -Settings ./Tests/LayoutRules.psd1`
fixes most findings, but not a statement continued on the next line: the formatter moves that line
to the column the rule reads, which can make it look like an argument of the call above. Rewrite such
a statement by hand, in parentheses or with a variable first, as STY-03 asks.

The unit suite has a time budget in place of TST-47's 30 seconds, which a suite of more than 8,000
tests cannot meet: 0.21 seconds for each test that ran on PowerShell 7 and 0.25 on Windows
PowerShell, which is 1,785 and 2,125 seconds for 8,500 tests. That is the slowest of the CI jobs
from 2026-12-27 to 2027-01-02, with 6,925 to 8,520 tests: 231 jobs on 7.6 with coverage took 0.079
to 0.210 seconds a test, median 0.129, and 232 on 5.1 took 0.090 to 0.249, median 0.156. The Linux
job has the budget of PowerShell 7 and took at most 0.098. The figures before, 0.18 and 0.20 from
2026-12-13 to 2026-12-17, had 23 and 52 of those jobs over the budget with every test passing, and
the slowest on 5.1 ended just below the 0.25 at which it would have failed. The suite itself also
got slower over those days: the fastest run of a day went from 0.079 to 0.099 seconds a test. About
half of the added time is the suites that run every step with each read and each write refused,
`RefusedRead`, `RefusedListing` and `RefusedWrite`, which took 98 seconds on a fast runner where
they took 8 before; most of the rest is the suite of the PingOne verifier and the contract tests.
The contract suite parses each file once and shares the trees, and the rest of its time is spent
walking every shipped file, so it grows with the source rather than with its own tests. Its tests walk
a file with `Find-TestAstNode` from `Tests/Helpers/AstNode.ps1`, which has .NET compare the type of
each node: a script block given to `FindAll()` runs for every node, and took most of their time. The
edge-case file of AD spends its time on per-test mocks, which the decision recorded on #389 kept
under TST-24. `Invoke-UnitTest.ps1` warns over the budget and fails a quarter over it;
`-DurationBudget 0` turns that off on a slower workstation, and a run of part of the suite, by
`-Path` or `-TagFilter`, has no budget unless one is passed. A budget for each test grows with the
suite, but only tests that cost about as much as the others leave the figure right: tests of a
second or more raise the time for a test, as those above did, and the figure then has to be measured
again or the tests made faster. #587 made the slow ones of these days faster: an import of the module
costs seconds on a slow runner, so the cases of `RefusedRead` and `RefusedListing` share a runspace
instead of importing it for each. The figure is from before that, and can be lowered once the CI jobs
of several days have been read again. The time a job takes
varies by more than two to one with the runner it lands on, so the budget is set at about the
slowest run and catches a large slowdown, not every one. Measure over enough days to meet a slow
runner: 0.1 seconds on 7.6 came from three days without one, and 0.12 and 0.15, and then 0.18 and
0.20, from five days whose slowest runner was not as slow as later ones. The figure is Pester's own
duration, the `in S seconds` line the script prints in each test job, not the step time on the
Actions page, which adds the import and the coverage report and is about 50 seconds longer on 7.6. A
change that makes each test slower raises the time for a test in `Tests/Helpers/UnitTestGate.ps1`
and here, the two places that state it, measured the same way; look first for a test that has become
slow, with the durations the test jobs print.

The suite reaches no tenant, no domain, no org, no instance, no realm and no environment.
`New-EntraEnvironment.Tests.ps1` carries a backstop that fails loudly if any step escapes the
mocks, because the Okta module's suite once made real network calls for a while after a step was
added without one.

Nor does it reach the profile of the person who runs it. `Invoke-UnitTest.ps1` runs itself again
in a new process of the same PowerShell, through `Invoke-UnitTestInStandInProfile`, with
`USERPROFILE`, `HOME`, `HOMEDRIVE`, `HOMEPATH`, `LOCALAPPDATA` and `APPDATA` of that process naming a
folder under the temporary path. On Windows the folder holds the empty `AppData` and `Documents`
folders every profile has, because Windows resolves those under `USERPROFILE` and Windows PowerShell
answers an empty path for one that does not exist: the SecretStore file path lost its root and
`Start-Job` found no persistence path. PowerShell takes `$HOME` from those when it starts, and so does
every runspace, job and process the tests start, an `Invoke-TestParallel` worker among them, so nothing
has to assign `$HOME`, which STY-13 forbids. That process also gets `POWERSHELL_TELEMETRY_OPTOUT`,
because an empty profile has no telemetry ID, and PowerShell 7 makes one under a mutex that every
process of the user shares: runs side by side waited for each other, and one that never ended kept
every later run from starting. The process that started the run fails it through
`Get-UnitTestProfileFailure` when anything was written into that folder, apart from the folders
PowerShell keeps its own startup and module cache files in and the one PowerShellGet makes when it is
loaded, or when the folder could not be removed. The new process starts in the caller's
current location, so a relative `-Path` names the same tests in both. The parameters reach it
serialized in its environment, because a command line given to `-File` cannot carry an array such
as `-TagFilter`, and `-PassThru` returns a deserialized copy of the result. The module derives
`~/.testenvironment`, and the legacy folders beside it, from `$HOME`, and the folder holds a
person's credential records. Before the backstop each suite that reached a credential path stubbed
`Get-TestCredentialRoot` itself, and one that forgot created the real folder on a fresh runner and
read it on a workstation (#401). The stubs stay, because a suite run alone through `Invoke-Pester`
has no backstop.

Several runs may be started side by side, and they share nothing: the telemetry mutex, Pester's
registry key and the coverage file were each shared once. PowerShell's telemetry is off in the new
process; `Get-UnitTestConfiguration` turns off the TestRegistry plugin, which makes the keys of every
run under the one key `HKCU:\Software\Pester`, so no test may use the `TestRegistry:` drive; and it
gives each coverage report a name of its own, which the runner removes when the run ends.

No test prints a `WARNING:` line, and `Invoke-UnitTest.ps1` fails a run in which one does, through
`Get-UnitTestWarningFailure` in `Tests/Helpers/UnitTestGate.ps1`; the runner's own over-budget
warning is not a test's and does not count. A test whose warning is the behaviour under test
captures it with `-WarningVariable` and `-WarningAction SilentlyContinue` together and asserts it,
because `-WarningVariable` alone still lets it reach the stream; any other call that warns passes
`-WarningAction SilentlyContinue`, so a warning nobody expected fails the run instead of scrolling
past among four hundred. A warning that comes from a gap in the fixture, such as a lookup the mocks
answer with nothing, is fixed in the fixture rather than silenced. `Invoke-UnitTestRun` in the same
helper reads the warnings from the stream with `3>&1`, not with `-WarningVariable`, which also
records the ones a test silenced. `What if:` lines stay, about three thousand of them:
`ShouldProcess` writes them to the host itself, and no redirection, `*>&1` or `*> $null`, captures
them on either edition, so the only way to silence them would be to stop testing `-WhatIf`.

No test prints an error record either, and the runner fails a run in which one reaches the console,
through `Get-UnitTestErrorFailure` beside the warning gate. An error a test provokes on purpose reads
as a failure in a run that passed and hides a real stray one, so the test captures it and asserts
it: with `2>&1` into the output it reads, which also shows whether the result came before the
errors, or with `-ErrorAction SilentlyContinue` and `-ErrorVariable`. A test of the path under
`Continue` uses `2>&1`, because `SilentlyContinue` would stop exercising it. `Invoke-UnitTestRun`
merges the error stream with `2>&1` and prints each record it keeps as an `ERROR:` information line,
with the test file and line that wrote it; it does not write the record again as an error, which
under the runner's preference of `Stop` would end the run at the first one.

The suite does not mock `Write-Verbose` and `Write-Information` at module level, which TST-20
asks for. The verbose stream is silent unless a caller asks for it, so that mock would hide nothing,
and a module-level mock of `Write-Information` would hide what the commands print from the tests
that read it. A suite that only needs the console quiet mocks `Write-TestInformation`, the one
function that prints.

A new test that guards a rule - a contract test, or a test that a fix holds - is run once against
the fault before it is trusted: take the guarded line out, or put the old one back, and watch the
test fail. Reviews in December 2026 kept finding tests that passed with the code they were written
for removed, most often because a mock, a preference or an argument on the call kept the path
from running. `Invoke-UnitTest.ps1` throws on a failed run, so the restore goes in a
`finally`, never in a command chained after it.

A change made to meet a length limit keeps what the text said. A synopsis cut to 80 characters
that has lost its noun, or a suppression's justification shortened until it no longer says why
the rule does not apply, meets the limit and breaks DOC-05 or the reason the attribute is there.
Reword the whole sentence, and for a justification wrap the line instead of shortening it.
