# The Entra provider

Part of [TestEnvironment](../../README.md). Seeds roughly 500 objects into a tenant, held in
administrative units so teardown can ask the container what it created rather than guessing from
names, and tears them down again proving ownership first.

```powershell
# First run against a tenant: sign in once, and the module creates the app it uses from then on
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -Interactive
New-TestServiceApp

# Every run afterwards is app-only, with no human involved
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -ClientId $clientId `
    -CertificateThumbprint $thumbprint

New-TestEnvironment -WhatIf          # see what it would do
New-TestEnvironment -ShowProgress    # do it
Get-TestEnvironmentReport            # see what you got
Test-TestEnvironment -Wait           # verify it, giving Entra time to show what was just written
```

```
Prefix ENTRALAB- on contoso.onmicrosoft.com

  Users                      322
  GuestsByUserType             3
  GuestsByExternalUpn          3
  GuestsPendingAcceptance      3
  Groups                     104
  Devices                      0
  Applications               8
  ServicePrincipals          7
  NamedLocations             6
  ConditionalAccessPolicies 11
  AuthenticationStrengths    3
  DirectoryRoles             3
  RoleEligibilities            3
  RoleAssignments              0
  DirectoryExtensions       10
```
## ⏱️  Seed: ~7 minutes.  Teardown: ~2 minutes.  Report: ~30 seconds.


**Volume, contained in a container.** Roughly 500 objects, held in administrative
units, so teardown can say exactly what it created by asking the container rather than guessing
from names.

| | Count | Why it is there |
|---|---|---|
| Administrative units | 4 | The containers. Entra's nearest equivalent to an OU |
| Users | 318 | 18 designed edge cases, 300 for volume |
| External identities | 4 | B2B guests and a local one, arranged so no single property separates insiders from outsiders |
| Groups | 104 | 14 designed shapes, 90 for volume with real nesting |
| Devices | 0 | The data describes 694, 6 designed states and 688 for volume, but Graph lets only Microsoft's own applications create a device; see [Devices](#devices-694--6-core--688-bulk) |
| Applications | 8 | The direct-vs-group assignment split access reviews miss, plus reply URLs |
| Service principals | 7 | Distinct from their applications, because people conflate them |
| Named locations | 6 | The network-zone equivalent: IPv4, IPv6, trusted, single-host, country |
| Directory extensions | 10 | Custom schema attributes across six data types and three object classes |
| Auth strengths | 3 | Named credential-combination bars |
| Custom roles | 3 | Least-privilege role definitions, created but never assigned |
| Role eligibilities | 3 | PIM schedules over those roles — **eligible, never active**, so `roleAssignments` returns nothing for any of them |
| CA policies | 11 | Ten control shapes report-only plus one deliberately **disabled**; this module can never create an enforcing policy |

**Key differentiators:**

- ✅ **Contained, not just named** — every object lives in an administrative unit, so teardown asks the container rather than guessing from names
- ✅ **Ownership is proven** — nothing is deleted for merely looking like test data
- ✅ **Safe in a tenant you care about** — a seeded CA policy is report-only or disabled, never enforcing; a seeded role eligibility is eligible, never active; neither state is a parameter
- ✅ **Nothing leaves the tenant** — the four guests are invited with `sendInvitationMessage` false on RFC 2606 reserved domains, and there is no parameter that makes the module send mail
- ✅ **Batched** — ~500 objects in minutes, not an hour
- ✅ **Idempotent** — a re-run reuses what exists rather than duplicating it
- ✅ **No Graph SDK** — the client assertion is signed with in-box .NET types and every call goes through `Invoke-WebRequest`

## 🔑 Bootstrapping, and why there is nothing to paste

Entra has **no long-lived personal API key** a human can generate and hand to a script. So the
bootstrap credential is the human, signed in for exactly as long as it takes to create an
application that can act on its own.

The human can also be enough on their own. `-Interactive -FullAccess` asks for the delegated form
of every permission the service app is granted, so a Global Administrator who would rather not
leave an application registration behind can seed and tear down as themselves; see
[Running interactively, without a service app](#running-interactively-without-a-service-app).

```powershell
# Once, as a Global Administrator
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -Interactive
New-TestServiceApp

#   Sign in to authorise the bootstrap:
#     1. Open https://microsoft.com/devicelogin
#     2. Enter the code: F7Q2KXPNL
#     3. Sign in as a Global Administrator of this tenant
#
#   Bootstrap complete. From now on, connect app-only:
#     Connect-TestEnvironment -Provider Entra -TenantId <tenant> `
#         -ClientId 0efd9e3e-... `
#         -CertificateThumbprint E64EBA34...
```

Every run after that is app-only, and the human is never needed again.

**Device code flow** is used rather than a browser redirect because it needs no listener, no
reply URL, and no application of its own — it works over SSH, in a container, and on a machine
with no browser. The bootstrap client is Microsoft Graph PowerShell's first-party application,
which is pre-consented in every tenant, so there is no chicken-and-egg problem of registering an
application in order to register an application.

### What actually happens

1. An RSA key pair is generated locally. **Only the public half is ever sent** — the private key
   stays on this machine and Entra never sees it. A unit test decodes the uploaded blob and
   asserts `HasPrivateKey` is false on it.
2. The application is created and the public key attached as a credential.
3. Its service principal is created.
4. **Admin consent is granted.** Consent for an application permission *is* an
   `appRoleAssignment` on the Microsoft Graph service principal — which is why this needs a
   Global Administrator and is the one step the application cannot do for itself.
5. **The handover is proved before success is reported.** The new application must acquire a
   token with its own certificate first; an application that exists, is consented, and cannot
   authenticate is the worst of the three outcomes because it fails later and elsewhere.

On Windows the certificate goes into `Cert:\CurrentUser\My` and a record of what to connect with goes to
`~/.testenvironment/<tenant>.serviceapp.json`, outside the repository — a path inside the
module folder would sit in a working tree, one `.gitignore` mistake away from being pushed. The
private key is not in that file; it is in the certificate store. On Linux and macOS the bootstrap
needs `-UseSecretStore`, and the key goes into a vault: see
[Where the private key lives](#where-the-private-key-lives).

```powershell
Get-TestServiceApp -TestCredential   # what am I meant to connect as, and does it still work
```

That checks the three things independently, because they fail apart: the record on disk, the
application in the tenant, and the private key in the store. Any one can be missing while the
others look fine. An empty answer means that it is not known, and a warning gives the reason. Only
`False` means that the application is gone, that no usable key is in the certificate store, or that the
credential was refused. `CredentialWorks` is empty as well when it was not tested.

### Running interactively, without a service app

```powershell
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -Interactive -FullAccess
New-TestEnvironment
Get-TestEnvironmentReport
Remove-TestEnvironment -WhatIf
```

Plain `-Interactive` asks for `.default`, whatever the client is already consented for, which is
all a bootstrap needs and asks the person to consent to nothing new. `-FullAccess` asks instead
for the delegated form of every permission in `Data\EntraServiceAppPermissions.csv`,
so the first sign-in shows one consent screen listing exactly what the module needs, and the
session holds those scopes from then on. Two names differ from the application permissions: `Device.ReadWrite.All`
exists only for applications, so the session asks for `Directory.AccessAsUser.All`; and where the
service app is deliberately limited to `Application.ReadWrite.OwnedBy`, the session asks for
`Application.ReadWrite.All`, which is what lets a person remove applications the service app
refuses. `-Scope` names an explicit list and wins over both defaults.

What you trade for not having an application: the token is yours, so it expires with your
session, is subject to your own Conditional Access, and every deletion is audited as you. The
service app exists to avoid all three, which is why the next-step banner still offers to create it.

### Where the private key lives

Two options, and the record on disk is the authority on which is in use — so
`Connect-TestEnvironment` looks in the right place rather than guessing.

| `-UseSecretStore` | Key lives in | Encrypted at rest | Dependencies |
|---|---|---|---|
| **not passed** (Windows only) | `Cert:\CurrentUser\My` | ✅ DPAPI, for the current user | none |
| **passed** | A SecretStore vault | ✅ AES, password-protected | 2 gallery modules, installed on demand |

The certificate store is the right default on Windows. On Linux .NET keeps it as files that hold
their keys unencrypted, so off Windows **`New-TestServiceApp` is refused without `-UseSecretStore`**,
before anything is created. A key that an earlier version stored there is not read, and
`-CertificateThumbprint` works on Windows only. Connect with `-Interactive` and run
`New-TestServiceApp -Force -UseSecretStore`: it replaces the app, keeps the new key in the vault and
removes the old certificate with its key.

On Windows too, a bootstrap removes the certificate that the old record names, with its key, once the
new record is written: with `-Force`, which replaces the app, and without it when that app is already
gone from the tenant. An app deleted in the portal can be restored for 30 days and would need that key,
so the question and `-WhatIf` name the certificate.

A key that the old record keeps in a vault is named in the question too. With `-UseSecretStore` the new
key is written over it, also under another `-VaultName`, because SecretStore has one store for each user
and two vault names are two names for it. When the new key goes to the certificate store, the old key
and the password that unwraps it are removed from their vault; so they are when one of the two vaults
belongs to another extension than SecretStore. If your SecretStore has a password of its own, pass
`-VaultPassword` for that removal too, also without `-UseSecretStore`.

```powershell
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -Interactive
New-TestServiceApp -UseSecretStore

# Afterwards, the tenant id is the only thing you type
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -UseSecretStore
```

The client id and thumbprint come from the record; the key comes from the vault. The PFX is
reconstituted in memory and loaded with `EphemeralKeySet`, so reading the credential does not
quietly install it into the certificate store as a side effect. The vault is checked *before*
anything is created, so a store it cannot open never leaves an orphaned application behind. How
the SecretStore is shared, and what `-VaultPassword` is for, is in the
[module README](../../README.md#-credentials).

### Two things worth knowing

> **The bootstrapped app is excluded from teardown, always.** It carries the seed prefix and the
> seed tag like everything else, so without an explicit exclusion `Remove-TestEnvironment`
> would delete the credential it is authenticating with, halfway through, stranding whatever had
> not been deleted yet. Removing it is opt-in via `-RemoveServiceApp` and nothing else.

> **`RoleManagement.ReadWrite.Directory` is privileged.** It is granted by default because the
> module seeds custom directory roles, and it also permits *assigning* directory roles — an
> escalation path. Pass `-Scope` without it, and skip the `DirectoryRoles` seeding step, if that
> is not a trade you want. Everything else the app is granted is scoped to what it creates:
> note `Application.ReadWrite.OwnedBy` rather than the tenant-wide `.All`, which a contract test
> enforces.

## 📋 Prerequisites

| Requirement | Minimum | Notes |
|---|---|---|
| **PowerShell** | 5.1 | Desktop and Core; developed on pwsh 7.6 |
| **Entra tenant** | Any | Dynamic groups and Conditional Access policies need Entra ID P1; role eligibilities need P2 or Governance. The connect reads the tenant's plans once, and the seed skips a step the tenant cannot hold with one message; everything else works without a licence |
| **App registration** | Certificate credential | Created for you by `New-TestServiceApp`, or supply your own |
| **Permissions** | Directory writes | See below — the token does not tell you the whole story |
| **Modules** | none | Deliberately zero dependencies |

The client assertion is signed with the in-box .NET crypto types and every call goes through
`Invoke-WebRequest`. That is a deliberate constraint: a lab module that first requires you to
install 46 SDK sub-modules is one more thing to get working before you can start.

### Permissions, and why the token understates them

The app needs `User.ReadWrite.All`, `Group.ReadWrite.All`, `Device.ReadWrite.All`,
`Application.ReadWrite.OwnedBy`, `AdministrativeUnit.ReadWrite.All`,
`Policy.ReadWrite.ConditionalAccess`, `Policy.Read.All`, `Directory.Read.All` and
`Organization.Read.All`; `Data\EntraServiceAppPermissions.csv` is the
authority and says why each is there.

`OwnedBy` has a consequence for teardown worth knowing in advance. The service app can delete
only applications it owns, which is every application it created itself. Seeded applications
created by another identity - a human signed in with `-Interactive`, or a service app that has
since been replaced - have no owner it can claim, and `Remove-TestEnvironment` reports them as
skipped with an insufficient-privileges error rather than deleting them. Remove those with the
identity that created them, or from the portal.

But **the token's `roles` claim is not the whole story, and reading it as a safety limit is a
mistake.** A service principal also inherits whatever *directory roles* it has been assigned, and
those do not appear in the token at all. The tenant this was developed against holds an app whose
Graph permissions are almost entirely `*.Read.All` — and which creates and deletes users, groups,
devices and applications perfectly happily, because the service principal is a Global
Administrator.

Scopes say which APIs may be called; directory roles say which objects may be touched. An app can
be over-privileged through the second while looking read-only through the first.

## 🗂️ Containment

This is the part worth understanding, because everything else follows from it.

Entra has no organisational units, but it has **administrative units**, and they are close
enough to be the primary containment mechanism here. Four are created, one per object class:

```
ENTRALAB-Users          322 members
ENTRALAB-Groups         104 members
ENTRALAB-Devices          0 members
ENTRALAB-Applications     8 members
```

Teardown asks each container what it holds. That is authoritative in a way a name match never
is: an object is in the unit because this module put it there.

Three properties of an AU differ from an OU and all three shape the design:

- **They do not nest.** Verified against a live tenant: adding one AU to another is refused with
  *"The reference target ... of type 'AdministrativeUnit' is invalid for the 'members'
  reference"*. So the containers are four siblings rather than a tree.
- **They are containers, not parents.** Deleting a unit does not delete its members — verified
  live, all members survived. So the units are removed *last*, after their contents, and they
  exist to identify what to delete rather than to do it.
- **Membership is not exclusive.** An object can be in several units or none, and it lives in the
  tenant root regardless. Membership proves this module created something; it is not a location.

### The fallback, and why it still exists

A name prefix and a second marker are still checked, as a fallback, for two reasons: some objects
**cannot** belong to an administrative unit at all, and deleting the container would otherwise
strand everything it held.

| Object | In a unit? | Fallback marker | Fallback proof required |
|---|---|---|---|
| **Users** | ✅ | Prefixed UPN on the seed domain, `extensionAttribute15` | **Either** |
| **Groups** | ✅ | `displayName` prefix + seed tag in `description` | **Both** |
| **Applications** | ✅ | `displayName` prefix + seed tag in `tags` | **Both** |
| **Devices** | ✅ | `displayName` prefix | Name alone |
| **Service principals** | ❌ | `displayName` prefix + seed tag in `tags` | **Both** |
| **Named locations** | ❌ | `displayName` prefix | Name alone |
| **CA policies** | ❌ | `displayName` prefix | Name alone |

Every claimed object carries a `SeedProof` property recording which routes found it — `unit`,
`unit+upn+tag`, `name+description` — so a report can show whether the container or the name did
the work.

> **The marker cannot simply be queried.** Verified live: `employeeType`, `companyName` and every
> `extensionAttribute` are **writable but not filterable**. Graph rejects all of them in `$filter`
> with `Request_UnsupportedQuery`, even with `ConsistencyLevel: eventual`. Only
> `startswith(userPrincipalName, ...)` works server-side for users, and
> `startswith(displayName, ...)` for everything else.

The prefix is validated to end in a separator (`-` or `_`), which is what stops `ENTRALAB-` from
matching a genuine object called `ENTRALABORATORY`.

Seeded users are created on the tenant's **initial `onmicrosoft.com` routing domain**, identified
by `isInitial` rather than by suffix match — a tenant can hold several `onmicrosoft.com` domains
and only one is the routing domain. That domain accepts no external mail, so a seeded account
cannot reach a real recipient.

### `Update-TestContainment`

Placement is the one part of seeding that fails without anything else being wrong. The references
are added seconds after the objects are created, so they lose races with replication, and a batch
that exhausts its retries leaves objects that exist, work, and are simply not in their container.
Nothing looks broken until teardown falls back to names.

`Update-TestContainment` reconciles the difference. It runs as the last step of
`New-TestEnvironment`, and it is idempotent, so it is safe to run again whenever you want:

```powershell
Update-TestContainment -PassThru
```

```text
ObjectType   AdministrativeUnit    Seeded AlreadyContained Missing Placed
----------   ------------------    ------ ---------------- ------- ------
Users        ENTRALAB-Users           322              322       0      0
Groups       ENTRALAB-Groups          104              104       0      0
Applications ENTRALAB-Applications      8                8       0      0
```

A type without seeded objects has no row. Graph lets this module create no device, so on a new tenant there
is none for the devices.

It reconciles in one direction only. An object in a unit that this module cannot otherwise
account for is reported and left alone, never removed.

## ⚡ Batching

Everything that can go through Graph's `$batch` endpoint does, in chunks of twenty — verified
live, a twenty-first is refused with *"Number of requests inside batch exceed the limit"*.

At this volume that is the difference between a seven-minute run and an hour-long one. Three
properties of `$batch` are worth knowing, because none behaves like a normal call:

- **The outer call returns 200 even when every request inside it failed.** The real status is per
  response, so a caller checking only the outer result sees success while nothing was created.
- **Responses come back in arbitrary order.** They are correlated by the id sent with each
  request, never by position.
- **Throttling appears per response as a 429.** Those individual requests are retried in a fresh
  batch rather than the whole chunk being resent, so one throttled request does not duplicate the
  nineteen that succeeded.

### Two Graph rules the seed data records

Both cost a live 400 to discover, and both are recorded in the `ca-user-risk` row's `Purpose`
so the next person changing that data does not rediscover them:

- **1066** — `passwordChange` is refused unless combined with a strong-auth control using the
  `AND` operator, e.g. `mfa;passwordChange`.
- **1092** — a policy carrying `passwordChange` must apply to **all** client app types, not a
  named subset.

## 🛡️ Conditional Access policies never enforce

Ten of the eleven are report-only and one is deliberately `disabled`, because real tenants
keep retired policies and an inventory script must not count one as active. Disabled is quieter
than report-only, which still logs. What can never appear is `enabled`: the state is not a
parameter, a row asking for anything but those two values is refused rather than trusted, and a
contract test asserts both halves.

Every seeded policy is created in `enabledForReportingButNotEnforced`, and **there is no parameter
to change that.** A contract test asserts the function exposes no `-State`, `-Enabled` or
`-Enforce` parameter.

This is the single most consequential decision in the module and it is deliberately not
configurable. A report-only policy is fully evaluated and fully logged — it appears in sign-in
logs, What If returns it, `CaOutcome` can fold it — but it never denies anything. That is the
whole value for none of the risk.

Policies are scoped to seeded groups only, never to all users. A policy that resolves no groups is
**refused rather than created**, because an unscoped Conditional Access policy applies
tenant-wide.

## 💡 Entra commands

`New-TestEnvironment`, `Remove-TestEnvironment` and `Get-TestEnvironmentReport` mirror the Entra
provider's own parameters once it is connected. `-Skip` takes the names of the steps, in the order in
which they run: `AdministrativeUnits`, `Users`, `Groups`, `GuestUsers`, `Licenses`, `Devices`,
`Applications`, `DirectoryExtensions`, `DirectoryRoles`, `RoleEligibilities`, `NamedLocations`,
`AuthenticationStrengths`, `ConditionalAccessPolicies`, `Containment`. `-Keep` takes the same names apart
from `GuestUsers`, `DirectoryExtensions` and `Containment`, which are no layer of their own in the teardown:
guests go with `Users`, directory extensions with `Applications`.

`-Skip AdministrativeUnits` puts the objects into the units of an earlier run. On a tenant that has none, skip
`Containment` as well, which reports each object type without its unit as an error. Where the tenant has Entra
ID P2 or Entra ID Governance, the one role eligibility that is scoped to a unit is then refused with an error
too, unless `RoleEligibilities` is skipped.

```powershell
# Directory only - no policy objects at all
New-TestEnvironment -Skip NamedLocations, ConditionalAccessPolicies

# Rebuild just the access layer over an existing directory
New-TestEnvironment -Skip Users, Groups, Licenses
```

### Components

Each runs standalone, and the orchestrator runs them in the order listed — the only order that
works, because each depends on the last.

- **`New-EntraAdministrativeUnit`** — the four containers. First, because nothing can be placed in a container that does not exist
- **`New-EntraUser`** — the users, their manager chain and their containment
  - `UserKey[]`, `Tier`, `SkipManagers`, `ShowProgress`, `PassThru`
- **`New-EntraGroup`** — the groups, their membership and the nesting
  - `GroupKey[]`, `Tier`, `SkipMembership`, `ShowProgress`, `PassThru`
- **`New-EntraGuestUser`** — the invited external identities. After the groups, because a guest joins its groups and is not listed by them
  - `GuestKey[]`, `SkipGroups`, `ShowProgress`, `PassThru`
- **`Set-EntraLicense`** — group-based and direct licence assignment
- **`New-EntraDevice`** — the registered owners and containment of seeded devices that exist; Graph lets no caller but Microsoft's own applications create a device, so it creates none
  - `DeviceKey[]`, `Tier`, `SkipOwners`, `ShowProgress`, `PassThru`
- **`New-EntraApplication`** — applications, service principals and app role assignments
- **`New-EntraDirectoryExtension`** — the custom attributes, the application that owns them, and their values on users, groups and devices
  - `ExtensionKey[]`, `SkipValues`, `ShowProgress`, `PassThru`
- **`New-EntraDirectoryRole`** — the custom role definitions
- **`New-EntraRoleEligibility`** — who may activate those roles, eligible and never active. After the roles, groups and units it names; it needs Entra ID P2 or Entra ID Governance
- **`New-EntraNamedLocation`** — the IP and country locations policies condition on
- **`New-EntraAuthenticationStrength`** — the custom strengths. Before the policies, which fall back to a built-in one when theirs is not there
- **`New-EntraConditionalAccessPolicy`** — the report-only policies
- **`Update-TestContainment`** — places what a replication race left outside its unit. Last, once everything exists

### `-Tier`, for a fast rebuild

The seed data has two halves, and `-Tier` selects between them. `Core` is the hand-designed rows —
eighteen users, fourteen groups, six devices — chosen to be awkward in ways that break scripts. `Bulk`
is the volume.

```powershell
# The designed edge cases only. Seconds rather than minutes.
New-EntraUser -Tier Core
New-EntraGroup -Tier Core
New-EntraDevice -Tier Core
```

Volume does not make any of the designed cases more likely to be found, so when the thing under
test is behaviour rather than scale, `-Tier Core` is the faster loop.

## 📊 Test data inventory

### Users (318 = 18 core + 300 bulk)

Source: `Data\EntraUsers.csv`. Each core row differs along an axis that breaks scripts.

| Key | Name | Department | State | Why this one |
|---|---|---|---|---|
| `awhitfield` | Ada Whitfield | Executive | Active | Top of the chain, **no manager** — the null that breaks recursive walks |
| `jnino` | José Niño | Engineering | Active | **Non-ASCII** display name with an ASCII UPN |
| `zmueller` | Zoë Müller | Engineering | Active | Non-ASCII, and an employeeId of **`0007`** |
| `mbell` | Marcus Bell | Sales | **Disabled** | Still licensed and still in groups — the half-finished offboarding |
| `praghunathan` | Priya Raghunathan | Finance | Active | Holds the same licence **directly and by group** |
| `talvarez` | Tomás Álvarez | IT | Active | In **two** departments' groups at once |
| `hkobayashi` | 小林 花 | HR | Active | No manager, no groups, no licence — every empty case at once, and the **kanji** name Okta borrows |
| `ofitzgerald` | Owen Fitzgerald | Sales | Active | **No usageLocation**, so licence assignment fails on purpose |
| `svcreporting` | Reporting Service | IT | Active | **No given or surname**, which name-splitting assumes exists |
| `jjiang` | 姜　俊誉 | Engineering | Active | **Han**, family name first, with an **ideographic space** that is not U+0020 |
| `tyoshida` | 𠮷田 太郎 | Engineering | Active | A surname **above the basic plane** — one character, two UTF-16 units |
| `dvolkov` | Дмитрий Волков | IT | Active | **Cyrillic** homoglyphs a duplicate check made by eye cannot see |
| `gpapadopoulos` | Γιώργος Παπαδόπουλος | Finance | Active | **Greek** final sigma, so upper-casing and lower-casing does not round-trip |
| `malahmad` | محمد الأحمد | IT | Active | **Right-to-left**, stored in one order and displayed in another |
| `jmarchetti` | José Marchetti | Marketing | Active | The same José as `jnino` to the eye, stored **decomposed** |
| `iisik` | Irmak Işık | HR | Active | **Turkish** dotted and dotless i, which lower-case differently by culture |
| `jweiss` | Jürgen Weiß | Sales | Active | **Eszett**, which upper-cases into two characters |
| `schaudhary` | सुनीता चौधरी | Engineering | Active | **Devanagari** combining vowel signs, so characters and marks differ in number |

The other 300 carry departments, titles and manager chains, so a report that works on eighteen
users is proved on three hundred. Nine of the eighteen exist for writing systems alone: every key
stays plain ASCII, because the key becomes the mailNickname and the UPN, and the script lives in
the display name, which is where a real directory keeps it.

- **Non-ASCII names, ASCII logins.** Windows PowerShell writes CSV as ASCII unless told otherwise
  and silently replaces those characters with `?`, so without them that data loss is invisible.
- **An employeeId of `0007`.** Any numeric cast turns it into `7`, and nothing says so.
- **A disabled user who still holds a licence.** Disabling an account does not release its licence.
- **A user with no usageLocation.** Entra accepts the user and then refuses every licence
  assignment for it. The seeding step reports it and continues rather than treating it as fatal.

### Groups (104 = 14 core + 90 bulk)

Source: `Data\EntraGroups.csv`.

| Category | Groups |
|---|---|
| Organisational | **All Staff** — contains only other groups |
| Department | Engineering, Sales, Finance, IT |
| Nesting | **Nested Tier 1 → Tier 2 → Tier 3**, three deep |
| Dynamic | Dynamic Engineering, Dynamic Disabled Accounts |
| Microsoft 365 | Collaboration Workspace |
| Licensing | Licence Power BI — carries the group-based licence |
| Privileged | Role Assignable Support — `isAssignableToRole` |
| Lifecycle | Offboarding Hold — **deliberately empty** |

The 90 bulk groups carry real nesting, which is what makes transitive expansion genuinely
expensive rather than a two-element chain:

```
ENTRALAB-All Employees          direct=17   transitive=87
ENTRALAB-File Share Users       direct=11   transitive=54
ENTRALAB-Test Domain Admins     direct=6    transitive=42
```

- **All Staff contains no users at all.** If direct and transitive ever match, either the nesting
  failed or whatever produced the report only expanded one level.
- **The nesting is three deep in the core.** One level is satisfied by any implementation that
  expands members once; three is what separates transitive from recursive.
- **The empty group is the point.** An empty group and a failed query look identical in most
  reports.

> **Only two of Entra's four group flavours can be created here.** Verified live: Graph refuses
> **distribution lists and mail-enabled security groups** outright — *"Cannot Create a mail-enabled
> security groups and or distribution list"* — whatever combination of `mailEnabled`,
> `securityEnabled` and `groupTypes` is sent. Exchange Online PowerShell is the only route.

> **Every dynamic rule is scoped to the seed prefix, and the module refuses one that is not.** The
> first live run used `(user.userType -eq "Guest")`, and Entra immediately put **two real external
> accounts** into a seeded group. A seeded group silently containing real people is precisely the
> blast radius this module exists to avoid.

### External identities (4)

Source: `Data\EntraGuestUsers.csv`. Four rows arranged so that **no single property separates the
insiders from the outsiders** — which is exactly what most access-review scripts assume there is.

| Key | Name | How it is made | `userType` | UPN carries `#EXT#` | `externalUserState` |
|---|---|---|---|---|---|
| `gpending` | Nadia Sorensen | Invitation | Guest | ✅ | **PendingAcceptance** |
| `gmember` | Rafael Ortiz | Invitation | Guest | ✅ | PendingAcceptance |
| `gconverted` | Ingrid Halvorsen | Invitation | **Member** | ✅ | PendingAcceptance |
| `glocal` | Bartek Nowak | Direct `POST /users` | Guest | ❌ | *(none)* |

Read the last two rows together, because they are the point:

- Filter on `userType eq 'Guest'` and you miss **`gconverted`** — a genuine external identity that
  was converted to a member, which is what happens to every long-running contractor. A headcount
  built that way counts an outsider as staff.
- Filter on `#EXT#` in the UPN and you miss **`glocal`** — `userType` is Guest on an otherwise
  ordinary cloud account with an in-tenant UPN and no external mail at all.
- Filter on `externalUserState` and you see only the invitations nobody has redeemed.

`gpending` carries the case that catches the most reports: it is **enabled and cannot sign in**.
The invitation was never redeemed, so anything counting active accounts by `accountEnabled`
counts it, and anything looking for disabled accounts to clean up never finds it.

`gmember` sits in `dept-engineering`, one level down the nesting chain, so `all-staff` reaches an
external identity **transitively** without holding one directly. Its department also satisfies the
`dyn-engineering` rule, so Entra adds it to a dynamic group whose author never considered guests.

`Test-TestEnvironment` checks that each guest who is in the tenant is in the group that the `Groups` column
of `EntraGuestUsers.csv` names. The dynamic group and what a guest reaches transitively are not checked.

Two of the four are left with **no `usageLocation`**, which is the default state of every
invitation and the state in which licence assignment fails.

#### The guest step needs the tenant's permission as well as Graph's

Verified live, and it is the one prerequisite that is not a Graph permission. `POST /invitations`
is refused with **403 "Guest invitations not allowed for your company"** whenever the tenant's
`allowInvitesFrom` restricts who may invite — `adminsAndGuestInviters` is enough to block it — and
that happens even though `User.ReadWrite.All` is granted and consented, because the setting
governs *who invites* rather than *what the app may call*. An app-only principal does not count as
an admin for this unless it holds a directory role that says so.

Two plausible readings of that message are both wrong, and both were tested live rather than
reasoned about:

- **It is not `User.ReadWrite.All` missing.** That was granted, consented, and present in the
  token's `roles` claim. Microsoft documents it as sufficient for the endpoint, and it is — for the
  *permission* check. `allowInvitesFrom` is a separate gate that it does not open.
- **It is not the Guest Inviter directory role either.** Assigning it to the service principal and
  re-acquiring the token so that `95e79109-…` appeared in the token's `wids` changed nothing: the
  same 403 came back. Worth knowing while testing this, because an app-only token carries its
  directory roles *in* the token — retrying with the token already in hand can never pick up a new
  role, however long you wait.

What is left is **`User.Invite.All`**, the permission built for this, which the module now requests
as an optional permission. Drop it and skip the `GuestUsers` step; keep it and the invitations
work. The seed app asks for it separately rather than relying on `User.ReadWrite.All` precisely
because the documented coverage turned out not to survive a tenant that restricts invitations.

Without it the step writes one error for each invitation that was refused, naming the setting and the
permission. `glocal` and the rest of the environment are still seeded, also under `-ErrorAction Stop`: the
errors are written after the work, so the command ends there with the tenant seeded.
`-Skip GuestUsers` opts out of the errors, not of the check: `Test-TestEnvironment` compares with the
whole of the data, so `Guests` fails either way.

> A Global Administrator role is **not** a substitute for the Graph permission on the endpoints
> that check scopes explicitly. Verified against an app-only token whose service principal was a
> Global Administrator but held neither permission: `POST /invitations` answered 401, and
> `POST /roleEligibilityScheduleRequests` answered 403 `PermissionScopeNotGranted`.

#### Nothing ever leaves the tenant

An invitation names a real mailbox and Entra will mail it, so this is the one object in the module
that could reach a person who never agreed to be in a lab. Three things prevent it, and a contract
test pins each:

- `sendInvitationMessage` is **false and is not a parameter**. There is no `-SendInvitationMessage`,
  no `-Notify`, and no way to make this module send mail.
- Every address is on **`example.com`**, which RFC 2606 reserves and nobody can register — the same
  rule the named locations follow with RFC 5737 documentation ranges.
- The redemption redirect points at the same reserved domain.

#### The prefix goes in the local part, and that is load-bearing

Entra derives a B2B UPN by replacing the `@` in the invited address:

```
ENTRALAB-gmember@example.com  ->  ENTRALAB-gmember_example.com#EXT#@contoso.onmicrosoft.com
```

So the prefix survives into the UPN **only from the local part**. Put it in the domain instead and
every guest stops matching `startswith(userPrincipalName, 'ENTRALAB-')`, which is the query
teardown finds users by. A contract test asserts the prefix token is anchored at the start.

One related detail in `Get-EntraSeededObject`: a B2B UPN always lands on the tenant's **initial**
`onmicrosoft.com` domain, never on a custom one. Requiring the seed suffix would leave every guest
unclaimed whenever `-UpnSuffix` names a verified domain, so a `#EXT#` UPN carrying the prefix is
accepted on any domain. The `#EXT#` marker is minted by Entra and cannot be typed by hand, which
is what makes widening it safe.

### Licensing

The one shape reporting scripts consistently get wrong: **Priya holds the same SKU twice**, once
inherited from the licence group and once assigned directly.

Graph reports both identically in `assignedLicenses` — the same `skuId`, once. Only
`licenseAssignmentStates` distinguishes them, where the inherited entry carries the group's object
id in `assignedByGroup`. A script that reads `assignedLicenses` and stops there cannot tell
"remove this user from the group" from "remove the licence from this user".

```
ENTRALAB-Priya Raghunathan
    FLOW_FREE (Direct)
    FLOW_FREE (Inherited from ENTRALAB-Licence Power BI)
ENTRALAB-Marcus Bell
    FLOW_FREE (Inherited from ENTRALAB-Licence Power BI)
```

The SKU is chosen at run time from what the tenant has spare, preferring the no-cost ones.

### Devices (694 = 6 core + 688 bulk)

Source: `Data\EntraDevices.csv`. Compliant, non-compliant, unmanaged, mobile, **orphaned** (no
registered owner — what a departed user leaves behind) and disabled. The bulk devices carry a
deterministic mix of platforms and compliance states derived from a stable hash of their own name.

> **The seed cannot create these any more.** Graph creates a device only for Microsoft's own
> applications. Asked by the service app with `Device.ReadWrite.All`, or by a signed-in Global
> Administrator with `Directory.AccessAsUser.All`, `POST /devices` answers 403 "Only first-party
> applications can write alternative security identifiers on devices", and without that required
> property 400. `New-TestEnvironment` therefore skips the missing devices with one warning, keeps
> the owner and unit of any seeded device that already exists, and `Test-TestEnvironment` judges
> devices only on ones the data does not describe. The counts in this README are what the data
> describes.

> **These are directory objects, not registered devices.** A real device object is created by a
> device actually joining, which produces a certificate and a hardware identity. One created
> through Graph has neither. It is enough to be found by a report, counted in an inventory, owned
> by a user and named by a membership rule. It is **not** enough to sign in from, so a Conditional
> Access evaluation will never see one as the device in play.

> **`trustType` and `profileType` are not settable.** Verified live: both are accepted in the
> create body and silently come back empty. `isCompliant`, `isManaged` and `accountEnabled` stick.

### Applications (8)

| App | Service principal | Assignment shape it creates |
|---|---|---|
| Expense Portal | ✅ | A group **and** a user already in it — a naive union double-counts |
| Engineering Wiki | ✅ | Group only — the control case |
| **Payroll Console** | ✅ | **A direct assignee in no assigned group** |
| Legacy Reporting Tool | ✅ | **Nobody at all** — what access reviews exist to find |
| Hidden Utility | ✅ | Carries `HideApp` — absent from My Apps, present in every audit |
| Dashboard SPA | ✅ | SPA reply URLs, which are the nearest thing Entra has to a CORS allowlist |
| Unconsented Integration | ❌ | **An application with no service principal** |
| `<prefix>Schema` | ✅ | The eighth, created by the directory extensions step rather than the seed data, so that deleting one application removes all ten attributes |

Marcus is assigned to the Payroll Console directly and belongs to no group that has it, so a report
that expands group assignments and stops there misses him entirely.

### Named locations (6) and Conditional Access policies (11)

All IP ranges are IANA documentation blocks, reserved by RFC 5737 and, for the IPv6 one, by
RFC 3849 so they cannot belong to anybody. A lab location containing a real routable range is a policy that could really lock
somebody out; a contract test enforces it.

Four of the six are IP ranges — two of them trusted, one IPv6, one a single address written as a
/32 — and two are country lists, the second of which also matches a sign-in Entra cannot
geolocate at all.

| Policy | What it demonstrates |
|---|---|
| Require MFA for Seeded Staff | The ordinary baseline, with a break-glass style exclusion group |
| Require Compliant Device | **Unsatisfiable** for anyone on a non-compliant device |
| Block Legacy Authentication | Legacy clients cannot satisfy any grant, so this blocks regardless |
| Block Outside Permitted Countries | The **inverted** condition — everywhere except these |
| Require MFA on Elevated Sign-in Risk | Conditions on risk, so it applies to only a subset |
| Limit Unmanaged Browser Session | **Session controls only, no grant control** |
| Require Phishing Resistant MFA | An authentication **strength** rather than a plain MFA grant |
| Require MFA And Compliant Device | An **AND**, where satisfying one control is not enough |
| Require Trusted Location For Finance | The only one that **includes** locations rather than excluding them, and the only consumer of the trusted locations |
| Require Password Change On User Risk | **User** risk rather than sign-in risk, and the record of Graph rules 1066 and 1092 |
| Retired Pilot Policy | **Disabled**, not report-only — what an inventory script must not count as active |

These are the inputs a Conditional Access evaluation tool such as `CaOutcome` exists to evaluate.

## ☁️ The cloud IdP layer

Beyond the directory objects, the seed covers the features that shape a sign-in rather than a
record: named locations (6), directory extensions on a schema application (10), reply URLs on the
applications (`web` for redirects, `spa` for CORS), dynamic groups (2), Conditional Access
policies (11), custom directory roles (3, definitions only) and authentication strengths (3). What
cannot be seeded, and why, is at the end of this section.

### Directory extensions: the custom-attribute story

Ten attributes on a dedicated `ENTRALAB-Schema` application, chosen for **type coverage rather
than realism**, because a schema of nothing but strings will not tell you that your export
flattened a binary value or that a 64-bit integer lost precision through a double.

| Attribute | Type | Target | What it exercises |
|---|---|---|---|
| `labSeedTag` | String | User | A **filterable** marker — see below |
| `labBadgeId` | String | User | A predictable shape for pattern matching |
| `labClearanceLevel` | String | User | A value with a fixed set of answers that the schema cannot validate |
| `labIsContractor` | Boolean | User | The non-string branch |
| `labRiskScore` | Integer | User | **Zero is falsy**, so `if ($value)` drops it |
| `labHeadcount` | LargeInteger | User | 64-bit, loses precision through a double |
| `labContractEndDate` | DateTime | User | A real date type |
| `labBadgePhoto` | Binary | User | Breaks anything assuming a profile is printable |
| `labCostCentre` | String | **Group** | An attribute on a group, not a user |
| `labAssetTag` | String | **Device** | An attribute on a device |

Three things make these different from the `extensionAttribute1-15` used as the seed tag:

- **They are filterable.** Verified live: `$filter=extension_..._labSeedTag eq 'ENTRALAB-seed'`
  returned all 305 users the seed held at the time, where `extensionAttribute15`, `employeeType` and `companyName` are all
  rejected with `Request_UnsupportedQuery`. A directory extension is the only writable, queryable
  marker on a user.
- **They target more than users** — two of the ten sit on groups and devices.
- **They are namespaced to the owning application**, as `extension_<appId>_<name>`. Deleting that
  application takes the attributes and every value stored in them with it, which is why teardown
  of the schema is a single operation.

What they cannot do: there is **no enum type** and **no multi-valued type**.

> **Four constraints, all verified live and none documented on the request.**
>
> 1. **An extension is unusable until the owning application has a service principal.** Without
>    one the definitions are created, appear on the application, and every PATCH naming them is
>    refused with *"The following extension properties are not available"* — indefinitely, not as
>    a delay. Ten attributes sat unusable until a service principal existed.
> 2. **Existing and being writable are different states**, minutes apart.
>    `getAvailableExtensionProperties` is the authoritative signal and is polled; until an
>    attribute appears there, writes fail. One answer that names an attribute can come from a copy of
>    the directory that is ahead of the one that takes the write, so three in a row are asked for. An
>    attribute that is still not available is named in an error, because no object then has a value for
>    it. **Run the command again**: the number in a value is the object's row in the seed data, so it
>    writes the same values to the same objects.
> 3. **Directory extensions can only be written to Windows devices.** A PATCH against a macOS,
>    iOS or Android device object is refused with *"Properties other than AccountEnabled and
>    ExtensionAttribute1..15 can be modified only on windows devices"*, so non-Windows devices are
>    filtered out rather than left to fail.
> 4. **A 201 does not mean the attribute was kept.** Ten created in a row on a new application left one
>    to five, with every answer a success, whether they were sent one by one or in one batch, and
>    pauses of five seconds between them left five to eight. The lost ones never came back, neither in
>    a listing nor by their id. The command therefore lists them until the answers agree and creates the
>    lost ones again, round by round. One that Graph refuses to create again is an error with the reason,
>    and answering No to creating one again is taken for the rest of the run.

### Authentication strengths

Three custom strengths — hardware-backed only, passwordless, and deliberately permissive. The
permissive one exists because of a finding from `CaOutcome`: **a custom strength is editable**, so
widening one weakens every policy referencing it with no policy document changing. A baseline
watching only Conditional Access policies will not notice.

> **Two constraints.** The `displayName` is capped at **30 characters**, and the seed prefix counts
> toward it — the module checks before sending, because the failure names a length rather than the
> prefix that caused it. And a single allowed combination is *itself* comma-joined
> (`password,sms` is one value), so the seed data separates combinations with semicolons.
> `microsoftAuthenticatorPush` is **not** valid alone; Entra rejects it unless paired with
> `password`.

### Custom directory roles

Three definitions: read-only, narrow write, and one spanning two resource types.

**Definitions only — nothing is assigned to anybody.** A role definition is inert until assigned
to a principal at a scope, so creating one is safe in a tenant in real use, while assigning one is
a privilege grant that should be a deliberate human decision. The seeded role-assignable group
exists if you want to exercise that path yourself.

> Not every action is permitted in a custom role. `microsoft.directory/users/allProperties/read`
> is rejected with *"not supported for Custom Role creation"*, so the seeded write role uses
> `basic/update` and `manager/update` instead.

### Role eligibilities never activate

The counterpart rule to *CA policies never enforce*, and it strikes the same bargain. Three PIM
schedules are created over the three custom roles — all **eligible**, none active. An eligible
schedule confers nothing until a human signs in and activates it, so like a report-only policy it
is fully visible to every privilege report and grants nothing at all.

**The state is not a parameter.** There is no `-Active`, no `-AssignmentType`, no `-Permanent`,
and a contract test asserts their absence — the same test the CA policies have for `-State`. A
second test asserts that nothing is ever posted to `roleAssignmentScheduleRequests`, the endpoint
that would make an assignment standing.

| Key | Role | Principal | Scope | What it breaks |
|---|---|---|---|---|
| `elig-groupreader-user` | Lab Group Reader | Tomás Álvarez | Directory | The plain case — see below |
| `elig-userwriter-au` | Lab User Attribute Writer | Hana Kobayashi | **Administrative unit** | A report reading `roleDefinitionId` and ignoring `directoryScopeId` calls this tenant-wide |
| `elig-appreader-group` | Lab Application Reader | `role-support` **group** | Directory | The humans who can activate are one membership expansion away |

The plain case is the whole point: **`GET /roleManagement/directory/roleAssignments` returns
nothing for any of these roles.** A standing-privilege report that reads that endpoint and stops —
which is most of them — concludes the custom roles are held by nobody, while three principals are
one click away from holding them. The absence is the finding. `Get-TestEnvironmentReport` prints
`RoleEligibilities` and `RoleAssignments` side by side, and the second number is *measured*, not
assumed — if it is ever non-zero, somebody made a standing assignment by hand.

Three safety properties, none configurable:

1. **Only seeded custom roles.** The role is resolved through `Get-EntraSeededObject`, which
   returns prefixed custom definitions and refuses built-ins. A row naming a role that does not
   resolve that way is refused with an error rather than guessed at, so there is no path from seed data to
   eligibility for Global Administrator. A contract test asserts every `RoleKey` in the CSV
   resolves to a row in `EntraDirectoryRoles.csv`.
2. **An AU-scoped row whose unit is missing is refused with an error, never widened.** Falling back to `/`
   would silently turn a deliberately narrow grant into a directory-wide one.
3. **Each schedule expires on its own** — `afterDuration`, thirty days, rather than
   `noExpiration`. A lab nobody ever tore down stops offering the activation.

At teardown these are **withdrawn rather than deleted**: a schedule has no `DELETE`, so the removal
is a second request posted with `action: adminRemove`. It runs before the role definitions, because
a definition with a live eligibility pointing at it cannot be deleted, and before the users and
groups, because deleting a principal strands its eligibility.

Verified against a live tenant that held five real eligibilities of its own, one of them **Global
Administrator**: creating the three seeded schedules left `roleAssignments` returning **zero** for
all three custom roles, discovery claimed exactly the three and none of the five, and the teardown
withdrew exactly the three and left the tenant back at five. Two details worth knowing from that
run — Graph rewrites an `afterDuration` expiry into `afterDateTime` with a concrete `endDateTime`,
and the id to keep is `targetScheduleId` off the request rather than the request's own `id`, which
addresses a different object at a different endpoint.

> **Needs Entra ID P2 or Entra ID Governance.** Without either the create is refused and the step warns and continues; the
> custom roles still exist and nothing is eligible for them. Skip it with
> `-Skip RoleEligibilities`. The permission is the same `RoleManagement.ReadWrite.Directory` the
> role definitions already need, so no re-consent is required.

### What cannot be seeded, and why

- **Event hooks / change notification subscriptions.** Graph performs a validation handshake at
  creation: it POSTs to the `notificationUrl` and requires a `200 OK` echoing a token within
  seconds. There is nothing to answer it, so creation fails with *"Subscription validation request
  failed"*. It needs a real listener and cannot be faked.
- **Custom security attributes.** These would give the enum and multi-valued types directory
  extensions lack, but they need the **Attribute Definition Administrator** role, which a Global
  Administrator does **not** hold by default — verified live, the create is refused with
  `Authorization_RequestDenied`. Assign that role to the app and they become possible.
- **Terms of use agreements.** Need `Agreement.ReadWrite.All`, which is not covered by directory
  roles.
- **The authentication methods policy and cross-tenant access settings.** Both are tenant-wide
  singletons rather than objects, so seeding them would mean editing live configuration that
  applies to real users. They are deliberately read-only here.

## 🔄 Regenerating the seed data

`Tools\New-EntraTestSeedData.ps1` rebuilds the users, groups and devices files, mapping the bulk
tier from the AD provider's seed data in this repository so the same people exist in both, and
taking the names of the people every provider shares from `Core\Data\SeedPeople.csv`, so a name
cannot drift between providers. It is an authoring tool: the module never calls it.

```powershell
.\Tools\New-EntraTestSeedData.ps1 -Verbose
```

The hand-designed core rows are written into the tool and preserved verbatim; only the bulk is
generated. Everything derived — compliance state, usage location, platform — comes from a stable
SHA-256 hash of the object's own key rather than `Get-Random`, so regenerating produces
**byte-identical files** and a diff shows real changes rather than churn.

## 🧹 Teardown order, and the recycle bin

The shared teardown rules - ownership proven first, rights judged before any delete, `-WhatIf`
beating `-Force` - are described in the [module README](../../README.md#-teardown). What is
specific to Entra is the order, and what happens after a delete.

The order is forced by Entra's own dependencies. Three steps are not obvious and none is inferable
from the API surface:

1. **Conditional Access policies**, then **named locations** — and a trusted location is
   **un-marked as trusted first**, because Entra refuses to delete one while it is trusted.
2. **Licences are removed from the group before the group is deleted**, because Entra refuses to
   delete a group that still holds one.
3. **Administrative units go genuinely last**, after their contents, because deleting a container
   first would discard the authoritative record of what to delete.

Users, groups and devices are deleted in batches, for the same reason they are created in them.

### Soft delete, and why `-PurgeRecycleBin` exists

Users, groups and applications with their service principals go to the directory recycle bin for thirty
days, and **they behave differently there**:

- A deleted **user** has its UPN rewritten to `<id-without-dashes><original-upn>`, freeing the
  original for reuse. Entra needs a while to catch up. A create with the UPN is refused at first;
  measured on a tenant, it was free 10 and 19 seconds after the deletion.
- A deleted **group keeps** its `displayName` and `mailNickname` reserved for the full thirty days.

So a re-seed collides on groups for thirty days, and on users only until Entra has caught up.

A deleted object can still be listed for a while: for up to 10 seconds as a rule, and a user sometimes for
minutes. A seed does not reuse one, and the verification, the report and the comparison do not count one. What a
teardown of the same session deleted, they know. For what another session deleted, they ask the recycle bin
and then for the other objects by id, which covers users, groups, devices, applications and administrative
units. For about 10 seconds after a deletion those answers can be behind as well, and for some 20 the login of
a deleted user is refused, so wait half a minute after a teardown before seeding again.

`-PurgeRecycleBin` removes the deleted users, groups, applications and service principals permanently, which is
irreversible and is why it is not the default. A service principal is purged by itself, because a purge of its
application leaves it in the bin.

Two more kinds are kept for thirty days whether the switch is given or not, and neither keeps a name reserved.
Administrative units go to the same recycle bin, and Graph
[cannot delete one permanently](https://learn.microsoft.com/graph/api/directory-deleteditems-delete). Named
locations and Conditional Access policies have a recycle bin of their own in the Entra admin center, which the
teardown does not empty. Devices, authentication strengths and custom role definitions are not soft-deleted at
all.

The purge only ever touches objects matching the prefix.

## 🔍 Gotchas worth knowing

Every one of these actually happened while building this, against a real tenant.

**Replication lag is real, reproducible, and reported three different ways.** A `DELETE`, `PATCH`
or `$ref` POST issued seconds after a create returns **404**. Creating a service principal for a
just-created application returns **400** — *"The appId does not reference a valid application
object"* — which is indistinguishable from a malformed request by status code alone, or **403** —
*"backing application of the service principal being created must in the local tenant"*, or
*"Insufficient privileges to complete the operation. Request principal is not the owner."* about an
application the caller has just created — which reads as a refusal. All three answers about a
service principal are retried on their message, by the seed and by `New-EntraServiceApp`. The one about the
owner is retried as well for the other writes to such an application, the extension attributes and the
certificate of the service app, although it has not been seen there. A caller that really is not the
owner, as of a schema application that another identity created, gets the error after the last attempt
for the first attribute and at once for the others. And a
**read** lags too: immediately after placing 305 users in an administrative unit, the unit
reported 72 members, then 684, then all of them. That last one matters most, because a report run
too early looks like a failure that never happened.

The same lag runs the other way after a **teardown**, and it is the one most likely to be
mistaken for a defect. A user listing taken immediately after a successful teardown returned 45
seeded users that had already been deleted; the identical query minutes later returned none, with
nothing else having run in between. Teardown's own summary is the authority on what happened,
because it reports the result of each `DELETE`. Never treat a count taken straight afterwards as
evidence that objects were left behind — re-query before concluding anything, and expect a
deleted user to keep appearing in `/users` for a while.

**Deleting a user that belongs to a live role-assignable group is refused** with
`Authorization_RequestDenied`, whatever permissions the caller holds. Deleting the group lifts
it, which is why groups are removed before users, but the lift is not immediate: measured live,
the same delete succeeds roughly twenty seconds after the group is soft-deleted, and no
recycle-bin purge is needed. `Remove-EntraEnvironment` retries that one refusal once after a
pause rather than leaving the account behind.

**`onPremisesExtensionAttributes` cannot be set on create.** Graph rejects it on `POST /users` and
accepts it on `PATCH`. Every seeded user therefore takes two calls.

**Graph reports a duplicate administrative unit membership differently from a duplicate group
member.** It is *"A conflicting object with one or more of the specified property values is
present in the directory"*, not the *"already exist"* wording used elsewhere. Matching only the
latter made a fully successful placement report zero placed and 305 failed.

**Conditional Access reports every body it dislikes as one generic error.** Error 1007, *"Incoming
ConditionalAccessPolicy object is null or does not match the schema"*, names no field. The real
cause was that `includeLocations = if (...) { $ids } else { @('All') }` **unrolled the
single-element array to a bare string**, so the request carried `"includeLocations":"All"` instead
of `["All"]`. A PowerShell trap, not a Graph one. The seeding function dumps the constructed body
to the verbose stream so the next one is diagnosable in one run, and it is deliberately **not**
retried — 1007 is not transient.

**`continue` inside a `switch` does not continue the enclosing `foreach`.** It breaks out of the
switch. A guard written as a `default` branch rejecting an unsupported group kind therefore fell
straight through and created the group anyway. Found by a unit test, not by a run.

**Batched requests need their own headers.** A `$count` segment needs `ConsistencyLevel: eventual`
and a body needs `Content-Type`, and the outer batch call's headers reach neither.

**`Uri.ToString()` renders a URI in its *unescaped* form.** A test asserting a query value was
escaped will read a literal space where the request really carries `%20`. `AbsoluteUri` preserves
it.

**Graph pages with an absolute URL, and will hand back one pointing at the page you just
fetched.** Following it without comparing against the current URL is an infinite loop that presents
as a slow tenant.

**A token's `roles` claim understates what an app can do.** Directory roles assigned to the service
principal grant permissions that never appear in the token.
