---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: ''
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 10 2026
PlatyPS schema version: 2024-05-01
title: New-AuthentikPolicy
---

# New-AuthentikPolicy

## SYNOPSIS

Creates the seeded Authentik policies and binds them to applications

## SYNTAX

### __AllParameterSets

```
New-AuthentikPolicy [[-PolicyName] <string[]>] [-SkipBinding] [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates seven policies of five types from Data\AuthentikPolicies.csv. Three are expression
policies bound to applications: one that denies anyone carrying the contractor attribute, one that
admits only the finance department by group membership, and a business-hours policy bound but
disabled, so a report has to tell bound from enforced. The other four are the typed policies
Authentik ships: a password policy bound to nothing, a reputation policy and a GeoIP country
allowlist on the intranet, and an event-matcher policy that New-AuthentikBinding attaches to a
notification rule so the rule fires on a failed sign-in.

A policy governs nothing until a binding attaches it to a target, and the target of an application
binding is the application's policy-binding-model UUID rather than its own primary key. That is
resolved from the seeded applications by slug, so the CSV names its target by the same Slug column
the applications file uses, or leaves it empty to create the policy unbound. An expression that
refers to a seeded group writes {prefix} where the prefix goes, and a literal `n where a line break
goes, because a CSV cell cannot hold either as typed. A typed policy carries its settings in one
Settings cell as key=value pairs separated by semicolons, with | separating the items of a list,
and each value is sent typed: TRUE and FALSE as booleans, whole numbers as integers.

Each type has its own endpoint for create and update, so a re-run updates a policy at the endpoint
its type owns and refuses to turn an existing policy into a different type.

Policies have no attributes and no description, so the seed prefix on the name is the only evidence
of ownership they can carry.

An object that Authentik refuses does not end the command: the others are still made. Every error is
written once the work and the result are done, so under -ErrorAction Stop the first one ends the
command only then. A pipeline or -OutVariable has the result by that time, while a variable assigned
from the call is not assigned.

## EXAMPLES

### Example 1: Creates every seeded policy and its binding

```powershell
New-AuthentikPolicy
```

Output: None

Use case: Called by New-TestEnvironment with Authentik the connected provider, after the applications step

### Example 2: Creates only the contractor policy, bound to payroll

```powershell
New-AuthentikPolicy -PolicyName 'Deny Contractors' -PassThru
```

Output: The policy with its binding's order and enabled flag

Use case: Testing an access report against a single denial

### Example 3: Lists the policies that would be created, bound to nothing

```powershell
New-AuthentikPolicy -SkipBinding -WhatIf
```

Output: One WhatIf line per policy

Use case: Reviewing the expressions before they govern anything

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

### -PolicyName

Creates only the named policies, by their Name column. Defaults to all of them.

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

### -SkipBinding

Creates the policies without binding them to anything.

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

### AuthentikPolicyResult

Only when -PassThru is supplied: TotalPolicies, CreatedPolicies, UpdatedPolicies, BindingsCreated, one AuthentikPolicy per policy under Policies with its primary key, name, type, the slug of the application that its row names once it is bound to that, whether it is bound to anything, the order and the enabled flag that its row gives the binding, and Errors. A policy whose binding was refused is under Policies too, because it exists. Nothing is written to the pipeline otherwise.

Each request that Authentik refused is an entry in Errors and, after the result, an error with one of these ids:

- AuthentikPolicyNotCreated: the policy could not be created, or not updated when it existed. It is not in the result.
- AuthentikPolicyNotBound: the policy stands and is in the result, and is not bound to its application by this run.

## NOTES

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-AuthentikApplication]()
- [New-AuthentikGroup]()
- [New-TestEnvironment]()
- [about_TestEnvironment]()
