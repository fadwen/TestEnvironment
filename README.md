# TestEnvironment

[![PowerShell Gallery Version](https://img.shields.io/powershellgallery/v/TestEnvironment?label=PowerShell%20Gallery&color=blue)](https://www.powershellgallery.com/packages/TestEnvironment)
[![PowerShell Gallery Downloads](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Ffadwen%2FTestEnvironment%2Fbadges%2Fdownloads.json&color=blue)](https://www.powershellgallery.com/packages/TestEnvironment)
[![Quality Gates](https://github.com/fadwen/TestEnvironment/actions/workflows/quality-gates.yml/badge.svg)](https://github.com/fadwen/TestEnvironment/actions/workflows/quality-gates.yml)
[![PowerShell 5.1 and 7](https://img.shields.io/badge/PowerShell-5.1%20%7C%207-blue)](https://github.com/PowerShell/PowerShell)
[![Platforms](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-lightgrey)](#-installation)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

> Seeds a realistic identity test environment in **Entra ID**, **Active Directory**, **Okta**,
> **Authentik**, **FreeIPA**, **PingOne SSO** or **OneLogin**, and tears it down again cleanly, proving ownership of every object
> before deleting it.

## 📖 Purpose

**TestEnvironment** seeds a realistic identity environment you can point scripts at, and tears
it down again cleanly. One module, several directories: you name the provider once, at connect
time, and everything afterwards reads the connection rather than being told again.

```powershell
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -CertificateThumbprint $thumbprint
New-TestEnvironment
Get-TestEnvironmentReport
Test-TestEnvironment -Wait
Remove-TestEnvironment -Force
```

**Seven providers.**

| Provider | Connecting needs | Seeds |
|---|---|---|
| [`Entra`](Providers/Entra/README.md) | a certificate, or a one-off device-code bootstrap | ~500 objects across twelve types, held in administrative units |
| [`AD`](Providers/AD/README.md) | nothing — the caller's own Windows identity | ~1,160 objects across nine types, held in `OU=TestData`, resolving in DNS zones of their own |
| [`Okta`](Providers/Okta/README.md) | an OAuth service app, bootstrapped once from an API token | ~65 objects across eleven types, seed-tagged |
| [`Authentik`](Providers/Authentik/README.md) | a service account token, bootstrapped once from an API token | ~490 objects across seventeen types, under a user path of their own |
| [`FreeIPA`](Providers/FreeIPA/README.md) | a service account password, bootstrapped once from an administrator's credential | ~1,010 objects across thirty-three types, seed-tagged, in DNS zones of their own |
| [`PingOne`](Providers/PingOne/README.md) | a worker application's client id and secret | ~350 PingOne SSO objects: populations, users, groups, custom user attributes, resources and applications, held in populations of their own |
| [`OneLogin`](Providers/OneLogin/README.md) | an API credential's client id and secret | ~350 objects: users in every lifecycle state OneLogin keeps, roles, groups, policies, apps, app rules, API authorizations, user mappings, a Smart Hook, a sign-up profile and custom user fields, proved by what they hold |

Each provider has its own README, linked above, covering what it seeds, how it connects, what it
needs, and the things about that directory that are only learnable by running against it. This
page covers what every provider shares.

**What every provider guarantees:**

- ✅ **Ownership is proven** — teardown asks the container it created, or the tag it wrote, and nothing is deleted for merely looking like test data
- ✅ **Safe in a directory you care about** — a seeded Conditional Access policy is never enforcing, a seeded role eligibility is never active, a seeded Authentik flow is never anyone's default, a FreeIPA rule the realm shipped with is never touched, a seeded OneLogin mapping can act on seeded people only and its hook and sign-up page are always off, and none of those states is a parameter
- ✅ **`-WhatIf` beats `-Force`** — on every destructive command, pinned by tests
- ✅ **Idempotent** — a re-run reuses what exists rather than duplicating it
- ✅ **One prefix and one tag everywhere** — `ZZ-TEST-` on names and `ZZ-TEST-seed` where the directory can store it, so seeded objects can be found across a hybrid estate with one filter
- ✅ **No dependencies** — no SDKs, no gallery installs, works on a stock 5.1 host; the AD provider imports RSAT at connect time and says so when it is absent
- ✅ **Shared people** — the AD, Entra, Authentik, FreeIPA, PingOne and OneLogin providers seed the same people, so hybrid identity matching is testable, and `Compare-TestEnvironment` proves two of them agree
- ✅ **Verifiable** — `Test-TestEnvironment` checks the seeded estate against the seed data and names what is missing, what is extra and which name came back wrong

## 📦 Installation

From the [PowerShell Gallery](https://www.powershellgallery.com/packages/TestEnvironment):

```powershell
Install-PSResource -Name TestEnvironment

# Or, on a host that still only has PowerShellGet v2:
Install-Module -Name TestEnvironment -Scope CurrentUser
```

Requires Windows PowerShell 5.1 or PowerShell 7, and nothing else: `RequiredModules` is empty
and a contract test keeps it that way. The AD provider needs RSAT's `ActiveDirectory` and
`GroupPolicy` modules, which it imports at connect time and names clearly when they are absent.
Windows PowerShell 5.1 is kept because a freshly built domain controller has nothing else; the
REST providers are better served by PowerShell 7.6, and the module detects which it is running
on once, at import, and uses what that PowerShell can do. `Get-TestEnvironmentRuntime` shows the
decision.
The Entra, Okta, Authentik, FreeIPA, PingOne and OneLogin providers need nothing beyond a stock host, on any platform.

From a clone:

```powershell
git clone https://github.com/fadwen/TestEnvironment.git
Import-Module .\TestEnvironment\TestEnvironment.psd1
```

## 🚀 Quick Start

Every session is the same four steps, and only the connect line differs by provider. The first
run against a tenant or org bootstraps the credential the module uses from then on; each provider
README says how.

```powershell
Import-Module TestEnvironment

Connect-TestEnvironment -Provider Entra -TenantId $tenantId -CertificateThumbprint $thumbprint
Connect-TestEnvironment -Provider AD                                     # the caller's own identity
Connect-TestEnvironment -Provider Okta -OrgUrl https://trial-123456.okta.com -ServiceApp
Connect-TestEnvironment -Provider Authentik -BaseUrl https://auth.example.com -ServiceAccount
Connect-TestEnvironment -Provider FreeIPA -BaseUrl https://ipa.example.com -ServiceAccount
Connect-TestEnvironment -Provider PingOne -EnvironmentId $environmentId -ClientId $clientId -UseStoredSecret
Connect-TestEnvironment -Provider OneLogin -Subdomain contoso -UseStoredCredential
# ...or, for any provider that has stored its credential, the one name they all answer to,
# after that provider's own connection parameters:
Connect-TestEnvironment -Provider PingOne -EnvironmentId $environmentId -ClientId $clientId -UseStoredCredential

New-TestEnvironment -WhatIf          # see what it would do
New-TestEnvironment -ShowProgress    # do it
Get-TestEnvironmentReport            # see what you got
Test-TestEnvironment -Wait           # prove it matches the seed data, name by name
Repair-TestEnvironment               # put back whatever that found missing
Remove-TestEnvironment -WhatIf       # see what teardown would remove, then drop -WhatIf
```

`-Wait` is for a verification right after a seed: Entra can take minutes to show what was just written, so
failed checks are read again for up to two minutes. It changes nothing on the other providers.

`Get-TestEnvironmentProvider` lists the providers that were discovered and which one is active.

## 🔐 Credentials

The Entra, Okta, Authentik and FreeIPA providers bootstrap a service identity once and connect as
it from then on. The record of what to connect with lives under `~/.testenvironment/`, outside any
working tree. The private key of an Entra certificate is never in it: the certificate goes to
`Cert:\CurrentUser\My` on Windows, or to a SecretStore vault with `-UseSecretStore`. The secrets of the
other providers, an Okta private key, an Authentik token or a FreeIPA password, are in the record,
DPAPI-protected on Windows, or in the vault with `-UseSecretStore`. Linux and macOS have no such
encryption, for the certificate store either, so saving any of them there without the switch is refused
before anything is created. [SECURITY.md](SECURITY.md) says more.

The users that an AD or an Okta seed creates share one password, which the seed generates. To sign in
as one of them, pass `-ExportPasswordFile` to the seed or the repair that creates them, which writes it
as plain text to a file in the current folder that only you can read, or choose the password yourself
with `-AccountPassword`. On AD the same file holds the passwords of the service accounts. A run that
finds a user leaves its password alone, on every provider.

SecretStore is shared in two ways that are not obvious. Its configuration is **per user, not per
vault**, so a store that anything else has already configured keeps that password, and this
module's default will not open it: pass `-VaultPassword` with the existing one, to a teardown that
removes stored secrets as well, and to a `New-TestServiceApp` or a `Connect-TestEnvironment -SaveSecret`
that replaces a record whose secret is in the vault. That secret is removed once the new record is
written, also without `-UseSecretStore`. The module says so when the password is the problem rather than
only repeating SecretStore's own message. And two vault names registered against the store are two
*names* for one store, not two containers, so every secret this module writes is namespaced.
`SecretManagement` and `SecretStore` are never required; they are installed on demand, to
`CurrentUser` scope, only under the explicit `-UseSecretStore`.

## 💡 Core functions

The provider-agnostic surface. Each of these reads the active connection and forwards to the
provider's own command, mirroring its parameters, so tab completion and binding errors come from
the real command rather than from a pass-through that accepts anything.

### Connection
- **`Connect-TestEnvironment`** — `-Provider` first, then whatever the provider's connect needs; reads the directory back rather than trusting the parameter, so a connection to the wrong one is visible immediately
- **`Disconnect-TestEnvironment`** — clears the credential without unloading the module
- **`Get-TestEnvironmentProvider`** — the providers discovered at import, and which is active
- **`Get-TestAccessToken`** — the token in use and what it carries
- **`New-TestServiceApp`** — bootstraps the identity the module authenticates as from then on, and hands over to it
- **`Get-TestServiceApp`** — what is stored, and whether the credential still works

### Environment
- **`New-TestEnvironment`** — the orchestrator: every step in dependency order, each attempted, recorded and followed by the next
- **`Remove-TestEnvironment`** — teardown, proving ownership before deleting
- **`Get-TestEnvironmentReport`** — Console, JSON, CSV or HTML, with the same `-OutputFormat`, `-OutputPath` and `-PassThru` and the same report shape for every provider
- **`Test-TestEnvironment`** — compares the directory with the seed data: every object present and found the way teardown finds it, nothing extra, every name equal by codepoint, every membership in place; one result object for every provider
- **`Compare-TestEnvironment`** — compares the people two connected providers hold, by login key and then by name, and judges the one thing a hybrid identity match trips over: a name that differs by codepoint between two directories
- **`Repair-TestEnvironment`** — re-runs only the seed steps that own what verification found missing, then verifies again; what the data does not describe is reported and left for teardown
- **`Update-TestContainment`** — reconciles container membership where the provider has containers

### Components

Each provider also exports the commands that build one object type at a time, so a single type
can be rebuilt without re-seeding everything: `New-Entra*`, `New-ADTest*`, `New-Okta*`,
`New-Authentik*`, `New-FreeIPA*`, `New-PingOne*` and `New-OneLogin*`. The provider READMEs list them, and `Get-Help` describes each.

### Errors in a script

A command that every provider shares, such as `New-TestEnvironment`, ends with a terminating error as a cmdlet
does, and the script that called it goes on with its next line. Set the preference at the top of an unattended
script, so that it stops there instead:

```powershell
$ErrorActionPreference = 'Stop'
```

`-ErrorAction Stop` on the call does not do that. Each error of a shared command has an id, such as
`TestEnvironmentNotConnected`, in `$_.FullyQualifiedErrorId`, and the help of the command lists its own. A command
of one provider, such as `New-OktaGroup`, can still end the script by itself and give an error without an id.

## 🧹 Teardown

```powershell
Remove-TestEnvironment -WhatIf                    # always worth running first
Remove-TestEnvironment -Force
Remove-TestEnvironment -Keep Users, Groups -Force # rebuild everything above the directory
```

**Teardown asks the container, then proves ownership.** Entra enumerates the administrative
units it created, AD enumerates `OU=TestData`, Okta reads the seed tag and proves
a zone, origin, hook or group rule by what it holds, Authentik lists the
users under the seed path, FreeIPA filters on the tag in `userclass` and requires the marker in a
description, PingOne asks the populations it created before falling back to a custom attribute
carrying the tag, and OneLogin proves a person by the tag in a custom field and a role, group or
mapping by holding seeded people and nothing else. Nothing is deleted for merely matching a name, and the fallback paths
that run when a container is gone still refuse objects that are not ours.

**Rights are judged before anything is attempted.** A layer the identity cannot delete is set
aside with one warning rather than attempted and refused object by object; the
[Entra README](Providers/Entra/README.md) describes how that judgement is made.

**`-WhatIf` beats `-Force`.** Somebody passing both is asking what would happen, not asking to be
spared the question. `-Force` defeating `-WhatIf` was the worst defect an earlier module ever
shipped, and every Remove suite pins it.

Each provider's README covers the order its directory forces and what happens after a delete.

**What a command prints goes to the information stream.** The progress lines, summaries, console
reports and bootstrap instructions are shown by default. The `-InformationAction` value given to the
command decides, so `-InformationAction SilentlyContinue` or `Ignore` runs a seed or teardown quietly,
and `-InformationVariable` captures the lines either way. A device-code sign-in
(`Connect-TestEnvironment -Provider Entra -Interactive`) has to show its code, so it refuses to start
when silenced. Nothing is printed to the output a caller assigns.

## 📖 Command help

`Get-Help` on any exported command reads compiled help, and `about_TestEnvironment` covers what no
single command owns: the provider model, the prefix and seed tag, the safety properties with no
parameter, and how teardown proves ownership.

```powershell
Get-Help New-TestEnvironment -Full
Get-Help about_TestEnvironment
Get-Help New-EntraGroup -Online          # the same page on GitHub
```

The source is the Markdown under `docs\TestEnvironment\`; editing help means editing that and
running `./Build/Build-Help.ps1`, which the project instructions describe.

## 🧪 Tests

More than 8,000 Pester tests, with every Graph call, RSAT cmdlet, Okta, Authentik, FreeIPA, OneLogin and
PingOne request mocked, so the suite reaches no tenant, no domain, no org, no instance and no realm, and
is safe to run on a workstation. On a GitHub-hosted runner it takes 5 to 35 minutes; the
[Checks section of CLAUDE.md](https://github.com/fadwen/TestEnvironment/blob/main/CLAUDE.md#checks)
gives the measured times.

```powershell
.\Tests\Invoke-UnitTest.ps1
```

That script is what CI runs: it shuffles the order, prints the seed, and fails unless Pester's
result is `Passed`. It also fails when the tests take more than a quarter longer than their time
budget, 0.21 seconds for each test that ran on PowerShell 7 and 0.25 on Windows PowerShell; a run of
part of the suite, by `-Path` or `-TagFilter`, has no budget. Pass `-DurationBudget 0` on a
workstation slower than the runners. Add `-Coverage` for the coverage of each area and the floor CI
enforces.

[Tests/README.md](https://github.com/fadwen/TestEnvironment/blob/main/Tests/README.md) lists
what each suite pins, the tag filters for the contract, safety and teardown subsets, and the
regressions the suite exists to catch.

## 🏛️ Architecture

```
TestEnvironment/
├── Core/                 shared by every provider: SecretStore, certificates,
│                         password generation, secure strings, base64url,
│                         progress, credential paths
├── Providers/
│   ├── AD/               README.md Private/ Public/ Data/ + Initialize.ps1
│   ├── Entra/            README.md Private/ Public/ Data/ Tools/ + Initialize.ps1
│   ├── Okta/             README.md Private/ Public/ Data/ + Initialize.ps1
│   ├── Authentik/        README.md Private/ Public/ Data/ Tools/ + Initialize.ps1
│   ├── FreeIPA/          README.md Private/ Public/ Data/ Tools/ + Initialize.ps1
│   ├── PingOne/          README.md Private/ Public/ Data/ Tools/ + Initialize.ps1
│   └── OneLogin/         README.md Private/ Public/ Data/ Tools/ + Initialize.ps1
├── Public/               the provider-agnostic surface, which dispatches
└── Tests/Unit/           Core/, Public/, Build/, Providers/<name>/, and the
                          module-wide contract and gates
```

Providers are discovered from the `Providers` folder at import, not listed in code: a new one
appears by existing. What every provider shares lives in `Core`; what genuinely differs keeps its
own name. [docs/Architecture.md](https://github.com/fadwen/TestEnvironment/blob/main/docs/Architecture.md)
has the rationale, where each directory stores the seed tag, and how the three modules this one
replaced still work.

## 📊 Module information

- **Author**: Jeffrey Stuhr
- **PowerShell**: 5.1+ (Desktop/Core compatible); PowerShell 7.6 gets the faster HTTP paths, detected at import
- **Dependencies**: none
- **Providers**: Entra, Active Directory, Okta, Authentik, FreeIPA, PingOne, OneLogin
- **Module GUID**: c4e91b7d-5a63-4f28-9d10-8b2e6f3a71c5

## 📝 Blog posts

The [TestEnvironment series](https://www.techbyjeff.net/series/testenvironment/) on techbyjeff.net, oldest first:

- [Active Directory Test Data That Doesn't Suck](https://www.techbyjeff.net/active-directory-test-data-that-doesnt-suck/)
- [From Plain Text Passwords to PowerShell SecretStore: Securing Your AD Test Environment](https://www.techbyjeff.net/from-plain-text-passwords-to-powershell-secretstore-securing-your-ad-test-environment/)
- [Seeding an Okta Test Tenant When You Only Get Ten Users](https://www.techbyjeff.net/seeding-an-okta-test-tenant-when-you-only-get-ten-users/)
- [Test Data That Breaks Scripts on Purpose](https://www.techbyjeff.net/test-data-that-breaks-scripts-on-purpose/)
- [Active Directory Test Data, a Year and Six Providers Later](https://www.techbyjeff.net/ad-test-data-that-still-doesnt-suck/)
- [Seeding Entra ID When There Is Nothing to Paste](https://www.techbyjeff.net/seeding-entra-id-when-there-is-nothing-to-paste/)
- [Eight Okta Users, and Everything That Changed Around Them](https://www.techbyjeff.net/eight-okta-users-and-everything-around-them/)
- [Seeding Authentik, Where the Directory Is Only the Floor](https://www.techbyjeff.net/seeding-authentik-directory-is-only-the-floor/)
- [Seeding FreeIPA, Where Teardown Starts Revoking](https://www.techbyjeff.net/seeding-freeipa-where-teardown-starts-revoking/)
- [A Directory Full of Question Marks: Seeding PingOne](https://www.techbyjeff.net/a-directory-full-of-question-marks-pingone/)
- [A Role With Nothing but a Name: Seeding OneLogin](https://www.techbyjeff.net/a-role-with-nothing-but-a-name-onelogin/)

## 📞 Support & contributing

- **Bugs and feature requests**: the [issue tracker](https://github.com/fadwen/TestEnvironment/issues)
- **Pull requests**: [CONTRIBUTING.md](CONTRIBUTING.md) covers the conventions, the checks to run,
  and what a pull request should say about what was run against a real directory
- **Security**: [SECURITY.md](SECURITY.md) — report privately, not in an issue

- **Author**: Jeffrey Stuhr
- **Blog**: https://www.techbyjeff.net
- **LinkedIn**: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## 🔗 Source

[github.com/fadwen/TestEnvironment](https://github.com/fadwen/TestEnvironment)

## 📄 License

Copyright (c) 2026 Jeffrey Stuhr. Released under the [MIT License](LICENSE). It comes with no
warranty, which is worth reading literally for a tool that creates and deletes directory objects:
point it only at a tenant, domain or org you can afford to reseed.
