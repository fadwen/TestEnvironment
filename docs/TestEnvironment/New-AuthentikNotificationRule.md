---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: ''
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 10 2026
PlatyPS schema version: 2024-05-01
title: New-AuthentikNotificationRule
---

# New-AuthentikNotificationRule

## SYNOPSIS

Creates the seeded notification rules and the webhook transports they deliver to

## SYNTAX

### __AllParameterSets

```
New-AuthentikNotificationRule [[-RuleName] <string[]>] [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates two notification rules from Data\AuthentikNotificationRules.csv, each with a webhook
transport of its own: a warning-level rule and an alert-level rule with send-once set. The webhooks
point at a host that answers nothing, which is deliberate: the objects exist for an inventory to
find, and a delivery that fails is a truer shape than one that was never attempted.

A rule references its transports by primary key, so the transport is created first and reused on a
re-run. Neither type has attributes or a description, so the seed prefix on the name is the
ownership evidence for both.

An object that Authentik refuses does not end the command: the others are still made. Every error is
written once the work and the result are done, so under -ErrorAction Stop the first one ends the
command only then. A pipeline or -OutVariable has the result by that time, while a variable assigned
from the call is not assigned.

## EXAMPLES

### Example 1: Creates both rules and their transports

```powershell
New-AuthentikNotificationRule
```

Output: None

Use case: Called by New-TestEnvironment with Authentik the connected provider, after the policies step and before the bindings that make the rules fire

### Example 2: Creates only the alert rule

```powershell
New-AuthentikNotificationRule -RuleName 'Alert Relay' -PassThru
```

Output: The rule, its severity and its transport

Use case: Testing a report that has to show the send-once flag

### Example 3: Lists the rules and transports that would be created

```powershell
New-AuthentikNotificationRule -WhatIf
```

Output: One WhatIf line per object

Use case: Checking the webhook URLs before anything can try to deliver to them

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

### -RuleName

Creates only the named rules, by their Name column. Defaults to all of them.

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

### AuthentikNotificationRuleResult

Only when -PassThru is supplied: TotalRules, CreatedRules, UpdatedRules, TransportsCreated, one AuthentikNotificationRule per rule under Rules with its primary key, name, severity and transport, and Errors. Nothing is written to the pipeline otherwise.

Each request that Authentik refused is an entry in Errors and, after the result, an error with one of these ids:

- AuthentikNotificationRuleNotCreated: the rule could not be created, or not updated when it existed. It is not in the result. A transport that this run had made for it is named in the message, and a new run takes it.

## NOTES

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-TestEnvironment]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
