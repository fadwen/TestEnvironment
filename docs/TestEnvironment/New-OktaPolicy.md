---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-OktaPolicy.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-OktaPolicy
---

# New-OktaPolicy

## SYNOPSIS

Creates the seeded sign-on and password policies, with their rules

## SYNTAX

### __AllParameterSets

```
New-OktaPolicy [[-PolicyName] <string[]>] [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Policies are where an identity environment stops being a list of objects and starts having
behaviour. Three are created, chosen so that precedence and scoping are both observable:

- Admin-Session, scoped to the administrators group, whose rule only permits sign-in
  from the Corporate-Egress network zone.
- Standard-Session, scoped to everyone, allowing sign-in from anywhere with a longer session. Two
  overlapping sign-on policies is the interesting part: a user in both groups is governed by the
  higher-priority one, and a report that lists policies without their order tells you nothing
  about what actually applies.
- Contractor-Password, scoped to the rule-driven contractors group, with a longer
  minimum length and a shorter maximum age than the org default.

Okta assigns priority by creation order, newest first, so the order of the CSV rows is the order of
precedence. That is worth knowing before wondering why a policy seems to be ignored.

Password policies carry their settings on the policy itself. Sign-on policies carry almost nothing
useful until a rule is added, which is why each sign-on row here also defines one - a sign-on policy
with no rules is inert, and inert-but-present is a confusing thing to find in a lab.

Each policy's description ends with the seed marker, which teardown proves it by. A re-run reuses a
policy of its name only when it carries the marker. Any other policy of that name is left as it is
and reported as an error.

The rule of Admin-Session is made for ANYWHERE when its network zone is not there or is not proved to be
the seed's, and the step says so on that run and on each later one. A re-run with the zone in place writes
the rule again as the seed has it, also when the zone was deleted and made again. Otherwise a rule that is
there is left as it is, and so are the groups that an existing policy is scoped to.

## EXAMPLES

### Example 1: Creates every policy and its rules, returning the results

```powershell
New-OktaPolicy -PassThru
```

### Example 2: Previews one policy without creating it

```powershell
New-OktaPolicy -PolicyName Admin-Session -WhatIf
```

### Example 3: Creates only the password policy

```powershell
New-OktaPolicy -PolicyName Contractor-Password -PassThru
```

Output: The policy and its rule.

Use case: Testing a password-policy report without creating the sign-on policies, which govern real
sign-in behaviour for the groups they name.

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

Return the detailed result object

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

Restrict the operation to these CSV policy names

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

### OktaPolicyResult

Only when -PassThru is supplied: a summary with TotalPolicies, CreatedPolicies, ExistingPolicies, RulesCreated, RulesUpdated, Policies and Errors. Each entry in Policies is an OktaPolicy. Nothing is written to the pipeline otherwise.

Groups of a policy holds the keys of the groups that the policy is scoped to, and not one that does not exist. For a policy that existed they are read from Okta, and a group that is not one of the seed's is named by its id.

Rule of a policy is empty for one whose rule could not be created, and for one whose rules could not be read.

Each request that Okta refused is an entry in Errors and, after the result, an error with one of these ids:

- OktaPolicyNotCreated: the policy could not be created, or one of its name was not created by the seed. It is not in the result.
- OktaPolicyRuleNotCreated: the policy stands and is in the result, without its rule. A later run creates the rule.
- OktaPolicyRuleNotUpdated: the policy and its rule stand, and the rule still does not name its network zone. A later run tries again.
- OktaPolicyRuleNotRead: the policy stands and is in the result. Its rules could not be read, so whether it has its rule is not known, and none was created.

## NOTES

Author: Jeffrey Stuhr

Needs the groups it scopes to and the zones its rules reference, so run
New-OktaGroup and New-OktaNetworkZone first.

These policies govern real sign-in behaviour for the groups they name. On a shared
tenant that is not a hypothetical: an admin who is only in the administrators group and
is not on a listed IP range will be denied.

## RELATED LINKS

- [New-OktaNetworkZone]()
- [New-OktaGroup]()
- [New-TestEnvironment]()
- [about_TestEnvironment]()
