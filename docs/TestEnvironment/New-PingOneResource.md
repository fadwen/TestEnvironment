---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-PingOneResource.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 12 2026
PlatyPS schema version: 2024-05-01
title: New-PingOneResource
---

# New-PingOneResource

## SYNOPSIS

Creates the seeded custom resources and the scopes on them

## SYNTAX

### __AllParameterSets

```
New-PingOneResource [[-Key] <string[]>] [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

A resource is an API PingOne issues access tokens for, and its scopes are what an
application is granted.
Together they are what an access review is actually reviewing:
not whether a person can sign in to an application, but which permissions that
application ends up holding on their behalf.

Every environment ships two resources of its own, the PingOne API and openid, and this
module never touches either.
They are recognised by type rather than by name, because a
name can be edited in the console and a type cannot.

The two seeded resources are deliberately unalike: one carries three scopes and an
hour-long token, the other a single scope and a fifteen-minute token, so a report that
treats resources as interchangeable has to be wrong about at least one.

The tag goes in the resource's description.
A scope has no field of its own the seed
could claim, so it is owned through the resource it belongs to, and deleting the
resource removes its scopes with it.

Re-running is safe: a resource that already exists is reused, and a scope already on it
is left alone.

## EXAMPLES

### Example 1: Create both seeded resources

```powershell
New-PingOneResource
```

DESCRIPTION: Creates both seeded resources and their scopes
OUTPUT: None
USE CASE: Run for you by New-TestEnvironment, before the applications that are granted them

### Example 2: Create the Reports API alone

```powershell
New-PingOneResource -Key reports-api -PassThru
```

DESCRIPTION: Creates the Reports API resource and its single scope
OUTPUT: A result object naming the resource and its scopes
USE CASE: Recreating a resource that was deleted by hand

### Example 3: Preview the resources and scopes

```powershell
New-PingOneResource -WhatIf
```

DESCRIPTION: Lists the resources and scopes it would create
OUTPUT: One What if line per resource and scope, and nothing created
USE CASE: Checking the resource step before seeding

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

### -Key

Create only the named resources.
All of them by default.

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

Return a result object describing what was created.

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

### PingOneResourceResult

Only when -PassThru is supplied: a summary with TotalResources, CreatedResources, ReusedResources, ScopesCreated, Resources and Errors. Each entry in Resources is a PingOneResource with Key, Name and Id, whether this run created the resource or found it already present. Nothing is written to the pipeline otherwise.

## NOTES

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/


## RELATED LINKS

- [New-PingOneApplication]()
