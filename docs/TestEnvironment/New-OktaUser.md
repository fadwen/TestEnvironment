---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-OktaUser.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-OktaUser
---

# New-OktaUser

## SYNOPSIS

Creates the seeded Okta users from Data\OktaUsers.csv

## SYNTAX

### __AllParameterSets

```
New-OktaUser [[-UserCount] <int>] [[-AccountPassword] <securestring>] [[-Tier] <string[]>]
 [-SkipLifecycleStates] [-PassThru] [-ExportPasswordFile] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates eight users, which is not an arbitrary number: the Okta Integrator Free Plan licenses ten
active users and your own admin account is one of them, so eight is what fits with a slot left over
for a colleague or a second admin.

Because there are only eight, each one has to earn its place. They differ from each other along the
axes that actually break scripts:

- Three carry non-ASCII names (José Niño, Zoë Müller, Tomás Álvarez) while their logins stay
  ASCII, which is what a real directory looks like. Windows PowerShell writes CSV as ASCII unless
  told otherwise and silently replaces those characters with question marks, so without them that
  data loss is invisible.
- Three lifecycle states: active, suspended and staged. A staged user has never signed in and has
  no established credentials, but it still counts against the tenant's active user licence and it
  is still evaluated by group rules. Both of those were verified against a real tenant, and both
  are the opposite of what people assume.
- Two contractors with an end date, and six permanent staff without one, so empty
  optional attributes are represented rather than assumed away.
- A manager chain three deep, so a script that resolves managers has something to
  resolve.

The function is re-runnable. An existing login is updated rather than duplicated, which matters when
a seed run fails partway and you want to fix the cause and run it again rather than tear down first.

Every user of a run gets the same password. Without -AccountPassword the run generates it, a
different one each time. It is written to a file under -ExportPasswordFile and is in the result
under -PassThru, in GeneratedPassword. A run with neither warns that the password was not kept.

## EXAMPLES

### Example 1: Creates all eight users in their CSV-defined lifecycle states

```powershell
New-OktaUser
```

### Example 2: Creates four uniformly active users, leaving six licence slots free

```powershell
New-OktaUser -UserCount 4 -SkipLifecycleStates -PassThru
```

### Example 3: Seeds the users with a password you choose

```powershell
$password = Read-Host 'Lab password' -AsSecureString
New-OktaUser -AccountPassword $password
```

### Example 4: Creates the users and writes the password they share to a file

```powershell
New-OktaUser -ExportPasswordFile
```

The file is TestAccountPW-<timestamp>.txt in the current location, restricted to the current user. A
warning names its path.

## PARAMETERS

### -AccountPassword

The password every user of this run is created with, as a SecureString. Without it the run generates
one that holds no part of any seeded user's login or name. A password given here is neither written to
a file nor returned. A user that exists already keeps the password it has.

A password is always set, even on the staged user, because creating an Okta user without credentials
makes Okta send a real activation email to the address on the profile.

```yaml
Type: System.Security.SecureString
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

### -ExportPasswordFile

Write the password that the run generated as plain text to a file in the current location, named
TestAccountPW-<timestamp>.txt and restricted to the current user. Anyone who can open the file can
read the password. Without this switch nothing is written to disk. A file that cannot be restricted to
the current user is not written, and nor is one for a run that only updated users.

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

### -SkipLifecycleStates

Create every user active, ignoring the Suspended and Staged states in the CSV. Useful when you want
eight uniformly usable accounts and not the awkward ones.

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

Create only the Core users or only the Bulk users. Every Okta user is Core, because eight
designed people leave no room for volume, so -Tier Bulk creates nobody and -Tier Core is the
default; the parameter exists so a script written for one provider runs on all of them.

```yaml
Type: System.String[]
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

### -UserCount

How many users to create, taken from the top of the CSV. Lower it if the tenant is already holding
users you want to keep.

```yaml
Type: System.Int32
DefaultValue: 8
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

### OktaUserResult

Only when -PassThru is supplied: a summary with TotalUsers, CreatedUsers, UpdatedUsers, Users and Errors. Each entry in Users is an OktaUser. Nothing is written to the pipeline otherwise. This command places nobody in a group: the Members of each group are in the result of New-OktaGroup.

Each request that Okta refused is an entry in Errors and, after the result, an error with one of these ids:

- OktaUserNotCreated: the user could not be created or updated. They are not in the result.
- OktaUserNotSuspended: the user stands and is in the result, and was to be suspended and is not.

## NOTES

Author: Jeffrey Stuhr

The custom attributes these users carry must exist first. Run New-OktaProfileAttribute,
or let New-TestEnvironment order it for you.

## RELATED LINKS

- [New-OktaProfileAttribute]()
- [New-OktaGroup]()
- [New-TestEnvironment]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
