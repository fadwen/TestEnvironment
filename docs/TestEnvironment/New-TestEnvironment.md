---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-TestEnvironment.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-TestEnvironment
---

# New-TestEnvironment

## SYNOPSIS

Seeds the complete test environment through the active provider

## SYNTAX

### __AllParameterSets

```
New-TestEnvironment [-WhatIf] [-Confirm]
```

## DESCRIPTION

Dispatches to the provider the session is connected through, which was fixed by
Connect-TestEnvironment. The provider is deliberately not a parameter here: naming it again on every
call is how a script ends up seeding one directory and tearing down another, and the connection
already knows the answer.

The provider's own parameters are mirrored onto this function at binding time, so provider-specific
switches keep working through it with tab completion and validation intact, and a parameter the
provider does not have fails at binding rather than being quietly dropped.

## EXAMPLES

### Example 1: Runs against the connected provider

```powershell
New-TestEnvironment
```

Output: The provider's own result

Use case: The normal path, after Connect-TestEnvironment

### Example 2: Seeds everything except the pieces that need licences or enforce policy

```powershell
New-TestEnvironment -Skip Licenses, ConditionalAccessPolicies -ShowProgress
```

Output: A progress bar per phase and a summary at the end.

Use case: A tenant with no spare SKUs. -Skip takes the Entra provider's phase names when Entra is
active, and the AD or Okta names otherwise.

### Example 3: Previews the whole seed without creating anything

```powershell
New-TestEnvironment -WhatIf
```

Output: One WhatIf line per object that would be created. On Active Directory an edge case is one line,
whatever it consists of and whether or not it is there.

Use case: The first run against any directory that also holds real work.

## PARAMETERS

### -Confirm

Prompts you for confirmation before running the cmdlet.

```yaml
Type: System.Management.Automation.SwitchParameter
DefaultValue: ''
SupportsWildcards: false
Aliases:
- cf
ParameterSets:
- Name: (All)
  Position: Named
  IsRequired: false
  ValueFromPipeline: false
  ValueFromPipelineByPropertyName: false
  ValueFromRemainingArguments: false
DontShow: false
AcceptedValues: []
HelpMessage: ''
```

### -WhatIf

Runs the command in a mode that only reports what would happen without performing the actions.

```yaml
Type: System.Management.Automation.SwitchParameter
DefaultValue: ''
SupportsWildcards: false
Aliases:
- wi
ParameterSets:
- Name: (All)
  Position: Named
  IsRequired: false
  ValueFromPipeline: false
  ValueFromPipelineByPropertyName: false
  ValueFromRemainingArguments: false
DontShow: false
AcceptedValues: []
HelpMessage: ''
```

### CommonParameters

This cmdlet supports the common parameters: -Debug, -ErrorAction, -ErrorVariable,
-InformationAction, -InformationVariable, -OutBuffer, -OutVariable, -PipelineVariable,
-ProgressAction, -Verbose, -WarningAction, and -WarningVariable. For more information, see
[about_CommonParameters](https://go.microsoft.com/fwlink/?LinkID=113216).

## INPUTS

### None

This command does not accept pipeline input.

## OUTPUTS

### ADEnvironmentResult

The AD seed result, when -PassThru is mirrored through and supplied: CorrelationId, StartTime, EndTime, Duration, Summary with the operation counts, and Operations with each step's Attempted, Success and Results. Nothing is written to the pipeline without -PassThru.

Every step is run under -ErrorAction Stop as it is under Continue, unless the domain controller stopped answering. A step that wrote its result and then failed keeps that result in Operations, so the passwords it generated for users or service accounts are there, and the deny-logon policy still follows it. The seed's own error for each failed step is written after the result. Under Continue a step also writes its own error for each object as it runs, so a failed object is named there and again in the seed's error. The same rule about -OutVariable and a pipeline applies as for EntraEnvironmentResult below.

### AuthentikEnvironmentResult

The Authentik seed result, when -PassThru is mirrored through and supplied: CorrelationId, BaseUrl, Prefix, StartTime, EndTime, Duration, Summary with the operation counts, and Operations with each step's Attempted, Success and Results. Nothing is written to the pipeline without -PassThru.

Every step is run, also under -ErrorAction Stop, and an error for each failure of a step is written after the result. A step goes on past an object it cannot create, under Stop as well, so its result is in Operations with what it could do and an entry in Errors for each failure. Under Continue a step also writes its own error for each such object when it is done, so a failed object is named there and again in the seed's error. The same rule about -OutVariable and a pipeline applies as for EntraEnvironmentResult above.

### EntraEnvironmentResult

The Entra seed result, when -PassThru is mirrored through and supplied: TenantId, TenantName, Prefix, UpnSuffix, TotalCount, and Steps, where each step has Step, Status, Count, Items, Error, Errors, ErrorId and Reason. Nothing is written to the pipeline without -PassThru.

The result has one entry per step, and a step's Count is the number of objects it wrote: the objects it found already present as well as those it created, so a re-run over a seeded tenant reports the same counts as the first run.

The result is written before the errors the steps passed on. Under -ErrorAction Stop the first of those errors ends the command, so a command further down the pipeline has received the result by then, while a variable assigned from the call is not assigned and keeps whatever it held before, which in a retry loop is the result of the previous run. To stop and still have the result, name a variable with -OutVariable, which is filled before the error ends the command, or pipe the call to the command that reads it. -ErrorAction Continue gives the result and the errors both and does not stop.

### FreeIPAEnvironmentResult

The FreeIPA seed result, when -PassThru is mirrored through and supplied: CorrelationId, BaseUrl, Prefix, StartTime, EndTime, Duration, Summary with the operation counts, and Operations with each step's Attempted, Success and Results. Nothing is written to the pipeline without -PassThru.

Every step is run, also under -ErrorAction Stop, and an error for each failure of a step is written after the result. A step goes on past an object it cannot create, under Stop as well, so its result is in Operations with what it could do and an entry in Errors for each failure. Under Continue a step also writes its own error for each such object when it is done, so a failed object is named there and again in the seed's error. The same rule about -OutVariable and a pipeline applies as for EntraEnvironmentResult above.

### OktaEnvironmentResult

The Okta seed result, when -PassThru is mirrored through and supplied: CorrelationId, OrgUrl, Prefix, StartTime, EndTime, Duration, Summary with the operation counts, and Operations with each step's Attempted, Success and Results. Nothing is written to the pipeline without -PassThru.

Every step is run, also under -ErrorAction Stop, and an error for each failure of a step is written after the result. A step goes on past an object it cannot create, under Stop as well, so its result is in Operations with what it could do and an entry in Errors for each failure. Under Continue a step also writes its own error for each such object when it is done, so a failed object is named there and again in the seed's error. The password that the users step generated is only in the result, and under Stop a variable assigned from the call does not receive it: use -OutVariable or -ExportPasswordFile. The same rule about -OutVariable and a pipeline applies as for EntraEnvironmentResult above.

### OneLoginEnvironmentResult

The OneLogin seed result, when -PassThru is mirrored through and supplied: CorrelationId, Subdomain, Prefix, StartTime, EndTime, Duration, Skipped, Summary with the step counts, and Steps, where each step has Name, Attempted, Success, Result and Errors. Nothing is written to the pipeline without -PassThru.

Every step is run, also under -ErrorAction Stop, and an error for each failure of a step is written after the result. The same rule about -OutVariable and a pipeline applies as for EntraEnvironmentResult above.

### PingOneEnvironmentResult

The PingOne seed result, when -PassThru is mirrored through and supplied: CorrelationId, EnvironmentId, EnvironmentName, Prefix, StartTime, EndTime, Duration, Summary with the step counts, and Steps, where each step has Name, Attempted, Success, Result and Errors. Nothing is written to the pipeline without -PassThru.

Every step is run, also under -ErrorAction Stop, and an error for each failure of a step is written after the result. The same rule about -OutVariable and a pipeline applies as for EntraEnvironmentResult above.

## NOTES

The command's own errors have these ids:

- TestEnvironmentNotConnected: the session is not connected to a provider.
- TestEnvironmentCommandNotImplemented: the provider has no command for this.

Each of these ends the command. A script goes on after it unless it sets `$ErrorActionPreference` to
`Stop` or makes the call in a `try`. -ErrorAction Stop on the call does not end the script.

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

SupportsShouldProcess is declared but ShouldProcess is never called here. Both halves are
deliberate. Declaring it is what makes -WhatIf and -Confirm bind at all: they are optional
common parameters, so a wrapper that omits it rejects "-WhatIf" as an unknown parameter
rather than forwarding it - which is how a dispatch layer silently takes -WhatIf away from
every command behind it. Not calling it is what keeps the prompt in one place: the
provider function does the work, knows what it is about to touch, and carries its own
ConfirmImpact. A wrapper that prompted as well would ask twice for one action.

## RELATED LINKS

- [Connect-TestEnvironment]()
- [Get-TestEnvironmentReport]()
- [Remove-TestEnvironment]()
- [Update-TestContainment]()
- [about_TestEnvironment]()
