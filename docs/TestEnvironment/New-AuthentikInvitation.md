---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: ''
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 10 2026
PlatyPS schema version: 2024-05-01
title: New-AuthentikInvitation
---

# New-AuthentikInvitation

## SYNOPSIS

Creates the seeded enrolment invitations from Data\AuthentikInvitations.csv

## SYNTAX

### __AllParameterSets

```
New-AuthentikInvitation [[-InvitationName] <string[]>] [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates three invitations: a live single-use one with the enrolment fields filled in, a reusable one,
and a single-use one with a year to run, still valid long after the hire it was made for fell through.
An invitation is a credential in everything but name, and the three states are what an onboarding
report has to tell apart. None is seeded already expired, because Authentik hides and purges an
expired invitation, and one that cannot be listed cannot be reported on or torn down.

The Flow column says which flow can redeem an invitation. The reusable one is tied to the seeded
enrolment flow that only refuses, so its link admits nobody. The two single-use ones are tied to no
flow, and any enrolment flow of the instance that asks for an invitation can redeem them. The seed
makes no such flow.

When the flow that a row names does not exist, a new invitation is made without one, so any enrolment
flow can redeem it, and an existing one keeps the flow it has. Errors says which of the two it is, and
so does a warning. Create the flow with New-AuthentikFlow and run the command again to tie it.

The fixed data an invitation carries is written into the enrolment prompt, and the seed tag is added
to it, which together with the slug prefix on the name is the evidence teardown proves ownership by.

An object that Authentik refuses does not end the command: the others are still made. Every error is
written once the work and the result are done, so under -ErrorAction Stop the first one ends the
command only then. A pipeline or -OutVariable has the result by that time, while a variable assigned
from the call is not assigned.

## EXAMPLES

### Example 1: Creates every seeded invitation

```powershell
New-AuthentikInvitation
```

Output: None

Use case: Called by New-TestEnvironment with Authentik the connected provider, as its last step

### Example 2: Creates the long-lived invitation only

```powershell
New-AuthentikInvitation -InvitationName forgotten-offer -PassThru
```

Output: The invitation object with its expiry a year out

Use case: Testing a report that has to flag invitations that outlive their purpose

### Example 3: Lists the invitations that would be created

```powershell
New-AuthentikInvitation -WhatIf
```

Output: One WhatIf line per invitation

Use case: Confirming the names before seeding a shared instance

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

### -InvitationName

Creates only the named invitations, by their Name column. Defaults to all of them.

```yaml
Type: System.String[]
DefaultValue: ''
SupportsWildcards: false
Aliases: []
ParameterSets:
- Name: (All)
  Position: 0
  IsRequired: false
  ValueFromPipeline: false
  ValueFromPipelineByPropertyName: false
  ValueFromRemainingArguments: false
DontShow: false
AcceptedValues: []
HelpMessage: ''
```

### -PassThru

Returns the result object.

```yaml
Type: System.Management.Automation.SwitchParameter
DefaultValue: False
SupportsWildcards: false
Aliases: []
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

### AuthentikInvitationResult

Only when -PassThru is supplied: TotalInvitations, CreatedInvitations, UpdatedInvitations, one AuthentikInvitation per invitation under Invitations with its primary key, CSV key, name, expiry, whether it is single use and the flow it is tied to, and Errors. The flow is the name from the CSV; for an invitation that existed and keeps another flow it is the primary key that Authentik has, and it is empty for one that any flow redeems. An update never takes a flow away from an invitation. Nothing is written to the pipeline otherwise.

Each request that Authentik refused is an entry in Errors and, after the result, an error with one of these ids:

- AuthentikInvitationNotCreated: the invitation could not be created, or not updated when it existed. It is not in the result.

## NOTES

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-AuthentikUser]()
- [New-TestEnvironment]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
