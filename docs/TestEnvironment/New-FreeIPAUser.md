---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: ''
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 10 2026
PlatyPS schema version: 2024-05-01
title: New-FreeIPAUser
---

# New-FreeIPAUser

## SYNOPSIS

Creates the seeded FreeIPA users, in their groups and lifecycle states

## SYNTAX

### __AllParameterSets

```
New-FreeIPAUser [[-UserName] <string[]>] [[-Tier] <string[]>] [[-AccountPassword] <securestring>]
 [-SkipGroups] [-ShowProgress] [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

A user whose authentication type is radius or idp is linked to the seeded RADIUS proxy or identity
provider the row names, by its realm name, with the login the user has there; the proxies and
providers are created by New-FreeIPAIdentityProvider ahead of this step. Once the users exist,
the member managers the groups file names by login are added to their groups, for the users
this run processed.

Creates around three hundred and fifty users in two tiers. The Core tier is twenty-one hand-designed
rows chosen to be awkward: accented names, a disabled account that keeps every membership, a hire who has not
started and is staged, a leaver who was preserved, a contractor whose Kerberos principal expired
while the account stayed enabled, a user whose authentication type demands a token, a user with no
private group, a service account with no shell, a user with two public keys, one with certificate
mapping data, and nine people whose names are written in other writing systems. The Bulk tier is the AD provider's people and service accounts mapped across with
their titles, org units, employee numbers, addresses and manager chains.

FreeIPA has four states a user can be in and the seed creates each as its row says. Active is a
plain add; Disabled is an add followed by user-disable, which keeps every membership; Staged is an
add into the staging container, where the entry is invisible to user-find and cannot hold a
membership until it is activated; Preserved is an add, the memberships, and then a preserving
delete, which strips every membership and keeps the entry for the audit trail. Managers are created
before the people who report to them, so the chain is real all the way up.

Passwords are set only when -AccountPassword is supplied. A row whose PasswordState is MustChange
gets the password as an administrator sets it, which FreeIPA marks expired on the spot; a row that
says Current gets a temporary one and then changes it as the user, which is the only way to a
password that is not. The strictest seeded password policy applies to some of those users once
New-FreeIPAPasswordPolicy has run, so the password should satisfy twenty characters of four classes.

Every user carries the seed tag in its userclass beside its class, and membership is applied after
every user exists, one call per group. A re-run updates the attributes of a user that exists and
leaves a preserved one preserved.

## EXAMPLES

### Example 1: Creates every seeded user in every lifecycle state, in their groups

```powershell
New-FreeIPAUser
```

Output: None

Use case: Called by New-TestEnvironment with FreeIPA the connected provider, after the groups step

### Example 2: Creates the twenty-one designed users with passwords

```powershell
New-FreeIPAUser -Tier Core -AccountPassword $password -PassThru
```

Output: The result object with twenty-one users and the passwords set

Use case: A fast rebuild for testing sign-in behaviour

### Example 3: Shows what the disabled and the preserved user would be created as

```powershell
New-FreeIPAUser -UserName talvarez, rokafor -WhatIf
```

Output: One WhatIf line per user and per state change

Use case: Confirming the lifecycle handling before seeding a shared realm

## PARAMETERS

### -AccountPassword

A password to set on the seeded users whose row asks for one. Without it no password is set and
nobody can log in.

```yaml
Type: System.Security.SecureString
DefaultValue: ''
SupportsWildcards: false
Aliases: []
ParameterSets:
- Name: (All)
  Position: 2
  IsRequired: false
  ValueFromPipeline: false
  ValueFromPipelineByPropertyName: false
  ValueFromRemainingArguments: false
DontShow: false
AcceptedValues: []
HelpMessage: ''
```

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

### -SkipGroups

Creates the users without placing them in groups.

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

Creates only Core rows (the twelve designed edge cases) or only Bulk rows (the volume mapped from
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

### -UserName

Creates only the named users, by their Username column. Defaults to all of them.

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

### FreeIPAUserResult

Only when -PassThru is supplied: TotalUsers, CreatedUsers, UpdatedUsers, StagedUsers, PreservedUsers, DisabledUsers, PasswordsSet, MembershipsApplied, one entry per user under Users with its login, name, lifecycle, class and memberships, and Errors. Nothing is written to the pipeline otherwise.

Groups of a user holds the keys of the groups that this run put the user in, or found them in. It is empty with -SkipGroups, for a staged user, and for a preserved one, who loses every membership.

Each request that the realm refused is an entry in Errors and, after the result, an error with one of these ids:

- FreeIPAUserNotCreated: the user could not be created or updated. They are not in the result.
- FreeIPAUserPasswordNotSet: the user was created and is in the result, with a password that nobody knows. A later run leaves the password of a user that exists alone.
- FreeIPAUserNotCompleted: the user stands and is in the result, without their certificate mapping data, or was to be disabled and is not. A later run sends it again.
- FreeIPAUserMemberNotAdded: the users stand and are in the result, and are not in one of their groups.
- FreeIPAUserManagerNotAdded: the users stand, and do not manage the members of a group that they are to manage.
- FreeIPAUserNotPreserved: the user stands and is in the result, and is not preserved. They keep their memberships.

## NOTES

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-FreeIPAGroup]()
- [New-TestEnvironment]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
