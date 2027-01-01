---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: ''
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 10 2026
PlatyPS schema version: 2024-05-01
title: New-AuthentikGroup
---

# New-AuthentikGroup

## SYNOPSIS

Creates the seeded Authentik groups, nested as the seed data describes

## SYNTAX

### __AllParameterSets

```
New-AuthentikGroup [[-GroupName] <string[]>] [[-Tier] <string[]>] [-ShowProgress] [-PassThru]
 [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates around a hundred groups in two tiers. The Core tier is nine hand-designed rows: a
three-deep nesting chain from All Staff down through a department to a team, two sibling
departments, a contractor population outside the chain, a site group with a non-ASCII name, a
deliberately empty group, and a group named like an administrator group that is never a superuser
group. The Bulk tier is the AD provider's groups mapped across with their own nesting, which is a
graph rather than a tree: some groups have more than one parent, and the seed hands a child every
one of them.

Authentik expresses nesting through a group's parents, and a child cannot name a parent that does
not exist yet, so the rows are created in order of depth rather than CSV order. Membership is not
assigned here: an Authentik user carries its group list, so New-AuthentikUser places each user as it
creates them, which also means the users step can run against groups that already exist.

Every group carries the seed tag in its attributes alongside its CSV key, its category and its
description. The tag is what teardown proves ownership by; the key is what lets the users step find
a group by the name the CSV uses rather than the prefixed name Authentik shows.

An object that Authentik refuses does not end the command: the others are still made. Every error is
written once the work and the result are done, so under -ErrorAction Stop the first one ends the
command only then. A pipeline or -OutVariable has the result by that time, while a variable assigned
from the call is not assigned.

## EXAMPLES

### Example 1: Creates every seeded group in depth order

```powershell
New-AuthentikGroup
```

Output: None

Use case: Called by New-TestEnvironment with Authentik the connected provider, as its first step

### Example 2: Rebuilds just the nesting chain

```powershell
New-AuthentikGroup -GroupName All-Staff, Dept-Engineering, Team-Platform -PassThru
```

Output: The three group objects, each with its parent

Use case: Testing transitive membership against a chain of known depth

### Example 3: Lists the groups that would be created without creating them

```powershell
New-AuthentikGroup -WhatIf
```

Output: One WhatIf line per group

Use case: Confirming the prefix and display names before seeding a shared instance

### Example 4: Creates the nine designed groups and none of the volume

```powershell
New-AuthentikGroup -Tier Core
```

Output: None

Use case: A fast rebuild when the thing under test is behaviour rather than scale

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

### -GroupName

Creates only the named groups, by their Name column. Defaults to all of them. A parent that is not
in the selection and does not already exist leaves the child unparented, with a warning and an entry
in Errors.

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

### -ShowProgress

Draws a progress bar, one step per row. Worth having at three hundred users.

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

### -Tier

Creates only Core rows (the ten designed edge cases) or only Bulk rows (the volume mapped from
the AD provider). Defaults to both.

```yaml
Type: System.String[]
DefaultValue: ''
SupportsWildcards: false
Aliases: []
ParameterSets:
- Name: (All)
  Position: 1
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

### AuthentikGroupResult

Only when -PassThru is supplied: TotalGroups, CreatedGroups, UpdatedGroups, one AuthentikGroup per group under Groups with its primary key, CSV key, name and parent, and Errors. Nothing is written to the pipeline otherwise. Parent names the parents that the group was put under, separated by semicolons, and not one that does not exist.

Each request that Authentik refused is an entry in Errors and, after the result, an error with one of these ids:

- AuthentikGroupNotCreated: the group could not be created, or not updated when it existed. It is not in the result.

## NOTES

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-AuthentikUser]()
- [New-TestEnvironment]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
