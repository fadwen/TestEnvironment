---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-ADTestUser.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-ADTestUser
---

# New-ADTestUser

## SYNOPSIS

Creates Active Directory test user accounts from CSV data

## SYNTAX

### __AllParameterSets

```
New-ADTestUser [[-BatchSize] <int>] [[-ThrottleLimit] <int>] [[-AccountPassword] <securestring>]
 [[-Tier] <string[]>] [[-ExportFilePath] <string>] [-IncludePhotos] [-PassThru] [-ExportPasswordFile] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates user accounts in Active Directory based on data from ADUsers.csv. Users are placed in
appropriate department OUs and configured with photos, manager relationships, and other attributes.

A user whose department has no OU under the seed OU is not created, and no manager is set for that
user. Errors names the user and the OU, and so does a warning. A later run creates the user once
New-ADTestOUStructure has made the OU.

The command first reads which of the users exist, and ends when it cannot. -WhatIf names each user that
it would create, also in a domain that has no OU yet, and gives one line for the managers, with the number
of users who would get one. CreatedUsers stays 0. -Confirm asks about each of them, and once about the
managers. A user who was declined is not created, gets no manager and is nobody's manager.

A user that lost the connection to the directory while it was created, or while its manager was set,
is tried once more after the batches. What still failed is in Errors.

Every user of a run gets the same password. Without -AccountPassword the run generates it, a
different one each time. It is written to a file under -ExportPasswordFile and is in the result
under -PassThru, in GeneratedPassword. A run with neither warns that the password was not kept. A user
that exists already is skipped and keeps the password it has.

## EXAMPLES

### Example 1: Creates all users from ADUsers.csv

```powershell
New-ADTestUser
```

### Example 2: Creates users in batches of 20 with maximum 3 concurrent batches

```powershell
New-ADTestUser -BatchSize 20 -ThrottleLimit 3
```

### Example 3: Shows what users would be created

```powershell
New-ADTestUser -WhatIf
```

### Example 4: Creates users in batches of 10 and returns results object

```powershell
$results = New-ADTestUser -PassThru -BatchSize 10
```

### Example 5: Creates users and writes the password they share to a file

```powershell
New-ADTestUser -ExportPasswordFile
```

The file is TestAccountPW-<timestamp>.txt in the current location, restricted to the current user. A
warning names its path.

### Example 6: Creates users with a password of your own

```powershell
$password = Read-Host 'Lab password' -AsSecureString
New-ADTestUser -AccountPassword $password
```

## PARAMETERS

### -AccountPassword

The password every user of this run is created with, as a SecureString. Without it the run generates
one that holds no part of any seeded user's name, because Windows password complexity refuses such a
password. A password given here is neither written to a file nor returned.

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

### -BatchSize

Number of users to process in each batch. Default is 15. Larger batches improve performance but may
consume more resources.

```yaml
Type: System.Int32
DefaultValue: 15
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

### -Confirm

Asks for confirmation before each user is created, and once before the managers are set.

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

### -ExportFilePath

The file to write the password to under -ExportPasswordFile, or to add it to when the file is there.
A whole seed passes one path to this command and to New-ADTestServiceAccount, so that one file holds
every password. The file is restricted to the current user before anything is written. Without this
parameter a new file is created.

```yaml
Type: System.String
DefaultValue: ''
SupportsWildcards: false
Aliases: []
ParameterSets:
- Name: (All)
  Position: 4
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
the current user is not written, and nor is one for a run that found every user there already.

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

### -IncludePhotos

Include user photos from Data/UserImages folder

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

### -ThrottleLimit

Maximum number of concurrent batch operations. Default is 4. Adjust based on your domain
controller's capacity.

```yaml
Type: System.Int32
DefaultValue: 4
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

### -Tier

Create only the Core users, the eleven people every provider holds, written in other writing
systems, or only the Bulk users, the three hundred generated for volume. Both by default.
The same words the other providers use, so -Tier Core means the same people everywhere. A
manager left out by the tier is not set, rather than looked for and reported missing.

```yaml
Type: System.String[]
DefaultValue: ''
SupportsWildcards: false
Aliases: []
ParameterSets:
- Name: (All)
  Position: 3
  IsRequired: false
  ValueFromPipeline: false
  ValueFromPipelineByPropertyName: false
  ValueFromRemainingArguments: false
DontShow: false
AcceptedValues: []
HelpMessage: ''
```

### -WhatIf

Names each user that would be created, and says how many would get a manager, and makes no change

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

### ADTestUserResult

Only when -PassThru is supplied: one object for the whole run. CreatedUsers and SkippedUsers count
the accounts made and those that already existed, of TotalUsers; ManagersSet and PhotosAdded count
the managers and photos written. Errors holds one message for each user, manager or photo that
could not be written, and for each user whose OU does not exist; the step succeeded when it is empty.
CorrelationId identifies the run, and BatchesProcessed, BatchSize and ThrottleLimit record how the
users were divided among the jobs.

## NOTES

Author: Jeffrey Stuhr

REQUIREMENTS:
- OU structure must exist (run New-ADTestOUStructure first)
- ADUsers.csv must be present in Data folder

## RELATED LINKS

- [New-ADTestOUStructure]()
- [New-ADTestSecurityGroups]()
- [New-TestEnvironment]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
