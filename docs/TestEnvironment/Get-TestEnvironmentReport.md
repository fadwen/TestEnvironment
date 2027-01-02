---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/Get-TestEnvironmentReport.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: Get-TestEnvironmentReport
---

# Get-TestEnvironmentReport

## SYNOPSIS

Reports what is currently seeded through the active provider

## SYNTAX

### __AllParameterSets

```
Get-TestEnvironmentReport
```

## DESCRIPTION

Dispatches to the provider the session is connected through, which was fixed by
Connect-TestEnvironment. The provider is deliberately not a parameter here: naming it again on every
call is how a script ends up seeding one directory and tearing down another, and the connection
already knows the answer.

Every provider's report takes the same three parameters. -OutputFormat is Console, JSON, CSV or
HTML; -OutputPath is the file to write, or for CSV the folder, and is required for anything but
Console; -PassThru returns the report object as well. A file format puts nothing on the pipeline
without -PassThru. The Entra provider still answers to -Format and -Path, the names it had before.

Every provider returns the same shape: Provider, Target and GeneratedOn, then the facts about the
estate as a whole that only that provider has - a prefix, a licence ceiling, a UPN suffix - then
Counts, one number per section, Sections, the section names in the order they are rendered, and
one property per section holding its rows. A section that could not be read has `$null` for its
count and its rows, so it is not taken for an empty one, whose count is 0. A section that could be
read in part keeps its rows and has `$null` for its count. The file formats are written by one writer
for every provider, as UTF-8 and with every date as ISO 8601 text with its offset from UTC: JSON is the
whole object, CSV is a folder with one file per section named <Provider>Lab<Section>.csv, and HTML is
one page with a heading and a table per section. The console format stays each provider's own, because what a person wants to see differs by directory.

Entra goes on listing an object for a while after it was deleted. The report leaves such an object out, as
Test-TestEnvironment does.

The provider's own parameters are mirrored onto this function at binding time, so provider-specific
switches keep working through it with tab completion and validation intact, and a parameter the
provider does not have fails at binding rather than being quietly dropped.

## EXAMPLES

### Example 1: Runs against the connected provider

```powershell
Get-TestEnvironmentReport
```

Output: The provider's console report

Use case: The normal path, after Connect-TestEnvironment

### Example 2: Writes an HTML report of the seeded estate

```powershell
Get-TestEnvironmentReport -OutputFormat HTML -OutputPath ./test-environment.html
```

Output: The file named, and nothing on the pipeline.

Use case: Handing a picture of the seeded estate to whoever is writing the report the estate exists
to test. The same command works for every provider.

### Example 3: Captures the report as JSON for comparison later

```powershell
$ErrorActionPreference = 'Stop'
$report = Get-TestEnvironmentReport -OutputFormat JSON -OutputPath ./test-environment.json -PassThru
$report.Counts
```

Output: The report object, and the same content written to the file. The first line makes a script end when
the directory refuses a read, because $report would then keep the report it had before.

Use case: Diffing the estate before and after a change. Counts has one entry per section for every
provider, so a script that checks it does not care which directory is connected. An entry is a
number, or `$null` for a section that could not be read, which says nothing about a change.

## PARAMETERS

### CommonParameters

This cmdlet supports the common parameters: -Debug, -ErrorAction, -ErrorVariable,
-InformationAction, -InformationVariable, -OutBuffer, -OutVariable, -PipelineVariable,
-ProgressAction, -Verbose, -WarningAction, and -WarningVariable. For more information, see
[about_CommonParameters](https://go.microsoft.com/fwlink/?LinkID=113216).

## INPUTS

### None

This command does not accept pipeline input.

## OUTPUTS

### ADEnvironmentReport

The AD report, when -PassThru is supplied: Provider, Target, GeneratedOn, the provider's own facts, Counts, Sections, and one property per section. A section whose listing the directory refused is `$null`, and so is its count. The MemberCount of a group whose members could not be read is `$null`, the Unread property of its row names it, and GroupMembers has a row for that group and no count. An organizational unit that does not exist gives an empty section. Without -PassThru the report is written to the console or to the file named, and nothing reaches the pipeline.

### AuthentikEnvironmentReport

The Authentik report, when -PassThru is supplied: Provider, Target, GeneratedOn, the provider's own facts, Counts, Sections, and one property per section. Who an application or entitlement is granted to and what triggers a notification rule is `$null` when its bindings could not be read, and the Unread property of the row names it. What every policy is bound to is then `$null` as well, because the target that was not read can be one of its own. Without -PassThru the report is written to the console or to the file named, and nothing reaches the pipeline.

### EntraEnvironmentReport

The Entra report, when -PassThru is supplied: Provider, Target, GeneratedOn, the provider's own facts, Counts, Sections, and one property per section. A manager, licence list, member count or app assignment that Graph refused to give is `$null`, and the Unread property of its row names it. When the role eligibilities could not be read, the RoleEligibilities section, its entry in Counts and RoleEligibilityCount are `$null`, and not empty or 0. Without -PassThru the report is written to the console or to the file named, and nothing reaches the pipeline.

### FreeIPAEnvironmentReport

The FreeIPA report, when -PassThru is supplied: Provider, Target, GeneratedOn, the provider's own facts, Counts, Sections, and one property per section. Without -PassThru the report is written to the console or to the file named, and nothing reaches the pipeline.

### OktaEnvironmentReport

The Okta report, when -PassThru is supplied: Provider, Target, GeneratedOn, the provider's own facts, Counts, Sections, and one property per section. The members of a group, and the groups and users of an app, are `$null` when Okta refused the read, and the Unread property of the row names them. A user type whose schema could not be read has a row in CustomAttributes that says so, and that section has no count. Without -PassThru the report is written to the console or to the file named, and nothing reaches the pipeline.

### OneLoginEnvironmentReport

The OneLogin report, when -PassThru is supplied: Provider, Target, GeneratedOn, the provider's own facts, Counts, Sections, and one property per section. Without -PassThru the report is written to the console or to the file named, and nothing reaches the pipeline.

### PingOneEnvironmentReport

The PingOne report, when -PassThru is supplied: Provider, Target, GeneratedOn, the provider's own facts, Counts, Sections, and one property per section. Without -PassThru the report is written to the console or to the file named, and nothing reaches the pipeline.

## NOTES

The command's own errors have these ids:

- TestEnvironmentNotConnected: the session is not connected to a provider.
- TestEnvironmentCommandNotImplemented: the provider has no command for this.

Each of these ends the command. A script goes on after it unless it sets `$ErrorActionPreference` to
`Stop` or makes the call in a `try`. -ErrorAction Stop on the call does not end the script.

A read that is refused, and without which there is no report, ends the command with a terminating error and no
report, whatever -ErrorAction says. A script goes on after it unless it sets `$ErrorActionPreference` to
`Stop` or makes the call in a `try`. A refused read of one section leaves that section unknown instead.

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-TestEnvironment]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
