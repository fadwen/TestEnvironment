---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-ADTestSecurityGroups.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-ADTestSecurityGroups
---

# New-ADTestSecurityGroups

## SYNOPSIS

Creates Active Directory test security groups from CSV data

## SYNTAX

### __AllParameterSets

```
New-ADTestSecurityGroups [-SkipMemberAssignment] [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates the security groups in ADSecurityGroups.csv, nests them as the file says, and fills each
one from the membership rule its row carries.

A row with AutoAssignment set is populated by its rule, in three columns:

- MemberFilter  an Active Directory filter, as Get-ADUser -Filter takes it, run over the users
                in the seed OU: "Department -eq 'Sales' -and Title -like '*Manager*'"
- MemberSource  blank for users; DeviceOwner to run the filter over the seeded computers and take
                the people they are managed by
- MemberLimit   a number, to take only the first so many by account name

The rules are data, so adding a group is a change to the file and never to the code, and a row
that asks for members and names no rule fails a test rather than ending up quietly empty. Every
search is scoped to the seed OU: a real account of the same name as a seeded person, or an
enabled account elsewhere in the domain, is never added to a seeded group. A person a rule matches
twice is added once. The accounts New-ADTestEdgeCase makes under OU=EdgeCases are left out of every
rule, before MemberLimit is applied, so a rule such as every enabled account holds only the
ordinary seeded people.

The CSV also drives four attributes that scripts operating on the directory expect to find
populated, and which an environment built only from names cannot exercise:

- Mail          the local part of a mail address; the domain is appended at run time
- Info          free-text notes, the attribute group inventory reports surface
- ManagedBy     a display name, resolved to the owner's distinguished name inside the seed OU
- MemberOfGroup groups this group is nested into, semicolon separated

A group that exists is not created again, but it is given the owner in the data when it has another
or none: the directory clears ManagedBy when the person is deleted. A new group whose owner is not in
the seed, as after a seed with -Tier Core, is created without one and named in OwnersNotFound.

-Confirm asks about each group, each nesting that is missing and, once for each group, the members it
lacks. A group whose creation is declined is neither nested nor filled. -WhatIf names the same changes.
Where the group or the people are not there yet, as in a domain without a seed, it names the rule that
decides in place of the number of members.

A row is not created when its organizational unit is not there, or when the unit, the group or the
owner could not be looked up. It is in Errors, and the next run creates it.

A group the domain refuses does not stop the run: the remaining groups are created, nested and
filled. The error for it is written last, after the result -PassThru returns, so under
-ErrorAction Stop it ends the command only once the rest of the work is done.

## EXAMPLES

### Example 1: Creates all groups from ADSecurityGroups.csv with automatic membership

```powershell
New-ADTestSecurityGroups
```

### Example 2: Previews every group, nesting and membership without creating anything

```powershell
New-ADTestSecurityGroups -WhatIf
```

### Example 3: Creates all groups and returns results for further processing

```powershell
$results = New-ADTestSecurityGroups -PassThru
```

### Example 4: Creates and nests the groups without populating them

```powershell
New-ADTestSecurityGroups -SkipMemberAssignment
```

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

Returns a PSCustomObject with creation results and statistics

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

### -SkipMemberAssignment

Creates groups but skips automatic member assignment. This also skips group-into-group nesting from
the MemberOfGroup column, since that is member assignment too.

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

### ADTestSecurityGroupsResult

Only when -PassThru is supplied: one object for the whole run. CorrelationId identifies the run. CreatedGroups and SkippedGroups count the groups made and those that already existed, of TotalGroups; a group that could not be made is in Errors and in neither. OwnersUpdated is how many of the existing ones were given the owner in the data. OwnersNotFound names the groups that were created without one because the person is not seeded, which is not an error. MembersAdded and GroupsNested count the members added and the groups nested into others, and both are 0 with -SkipMemberAssignment. Errors holds one message for each group, member or nesting that could not be written, and none for the nesting and the members of a group that is in it already; the step succeeded when it is empty.

## NOTES

Author: Jeffrey Stuhr

## RELATED LINKS

- [New-ADTestUser]()
- [New-ADTestOUStructure]()
- [New-TestEnvironment]()
- [about_TestEnvironment]()
