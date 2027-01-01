---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-ADTestServiceAccount.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-ADTestServiceAccount
---

# New-ADTestServiceAccount

## SYNOPSIS

Creates Active Directory test service accounts from CSV data

## SYNTAX

### __AllParameterSets

```
New-ADTestServiceAccount [[-VaultName] <string>] [[-VaultPassword] <securestring>]
 [[-ExportFilePath] <string>] [-PassThru] [-UseSecretStore] [-GlobalVault] [-ExportPasswordFile]
 [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates service accounts in Active Directory based on data from ADServiceAccounts.csv. Service
accounts are created with secure passwords, configured for non-interactive use.

A password is generated for each account that is created. Nothing is written to disk unless you
ask for it: the passwords go to a SecretStore vault under -UseSecretStore, to a plain-text file
under -ExportPasswordFile, and to both when both are given. With neither switch they exist only in
the result that -PassThru returns, and the command warns that they were not kept. A vault that
refuses the passwords is reported with a warning; no file is written in its place. A vault that
takes only some of them is reported with the accounts it did not take and the reason for each.

Both switches work only on the run that creates the accounts. A later run skips the accounts that
exist and generates no password, so adding a switch then stores and writes nothing. When the
passwords of a run were kept nowhere, remove the seed with Remove-TestEnvironment and seed again
with one of the switches, or reset the passwords of the accounts.

An account that exists is given the manager in the data when it has another or none: the directory
clears the manager when the person is deleted. OwnersUpdated in the result counts them. A new account
whose manager is not in the seed, as after a seed with -Tier Core, is created without one and named in
OwnersNotFound.

A row is not created when its organizational unit is not there, or when the unit, the account or the
manager could not be looked up. It is in Errors, and the next run creates it.

A constrained delegation that the domain refused is in Errors too, and the account is kept. An account
that exists and carries the seed tag is given the service principal names and the delegation targets in
the data that it lacks, and keeps the others that it has. So the next run sets a delegation that was
refused, and gives a name to an account that lost it or that an earlier version of the module created
without one. What the domain refuses then is in Errors. PrincipalNamesUpdated and DelegationsUpdated in the result count the
accounts that were given one.

An account the domain refuses does not stop the run. Whatever it left behind is removed, when it
carries the seed tag, so that the next run can make it again, and the remaining accounts are still
created. The error for it is written last: after the passwords of the accounts that were created
have gone to the vault or the file, and after the result -PassThru returns. Under -ErrorAction Stop
that error ends the command, so a command further down the pipeline has received the result by
then. A variable assigned from the call is not assigned: it keeps whatever it held before, which
in a retry loop is the result of an earlier run, with that run's passwords and not this one's. A
variable named with -OutVariable is filled before the error ends the command, and is the way to
stop and still hold the result. Ask for -UseSecretStore or -ExportPasswordFile where the passwords
must survive in any case; -ErrorAction Continue gives the result and the errors and does not stop.

## EXAMPLES

### Example 1: Creates all service accounts from ADServiceAccounts.csv and displays summary

```powershell
New-ADTestServiceAccount
```

### Example 2: Creates service accounts and stores passwords securely in the ADTestEnvironment vault

```powershell
New-ADTestServiceAccount -UseSecretStore
```

### Example 3: Creates service accounts and returns results object with password data

```powershell
$results = New-ADTestServiceAccount -PassThru
```

### Example 4: Creates service accounts and writes their passwords to a plain-text file

```powershell
New-ADTestServiceAccount -ExportPasswordFile
```

The file is TestAccountPW-<timestamp>.txt in the current location, restricted to the current
user. A warning names its path.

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

### -ExportFilePath

The file to write the passwords to under -ExportPasswordFile, or to add them to when the file is there.
A whole seed passes one path to New-ADTestUser and to this command, so that one file holds every
password. The file is restricted to the current user before anything is written. Without this parameter
a new file is created.

```yaml
Type: System.String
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

### -ExportPasswordFile

Write the generated passwords as plain text to a file in the current location, named
TestAccountPW-<timestamp>.txt and restricted to the current user. Anyone who can open the file
can read every password in it. Without this switch nothing is written to disk. A file that cannot
be restricted to the current user is not written. The switch has an effect only on the run that
creates the accounts, because an account that already exists is skipped and gets no new password.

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

### -GlobalVault

Has no effect, and writes a warning. SecretStore has no vault for all users of a computer: the vault
is always that of the current user. Kept so that an existing call still binds.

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

Returns the results object instead of displaying summary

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

### -UseSecretStore

Use PowerShell SecretManagement/SecretStore modules to store passwords in a secure vault. When
specified, triggers SecretStore orchestration after account creation.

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

### -VaultName

Name of the secret vault to use when UseSecretStore is specified. Defaults to "ADTestEnvironment"

```yaml
Type: System.String
DefaultValue: ADTestEnvironment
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

### -VaultPassword

The password of the SecretStore, with -UseSecretStore. It opens a store that is locked, and a store
that was never set up gets it as its password. Without it the default passwords of this module and
the ones before it are tried on a locked store, and a new store has no password. Nothing prompts: a
store that neither opens ends the step with an error. A store that exists without a password does not
get one.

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

### ADTestServiceAccountResult

Only when -PassThru is supplied: creation results and statistics. Its PasswordData holds one entry for each account that was created, with ServiceAccountName, Password (a SecureString), CreatedDate and Description. The entries are there whether or not the passwords also went to the vault or the file, so treat the object accordingly. CreatedAccounts and SkippedAccounts count the accounts made and those that already existed; one that could not be made is in Errors and in neither. PasswordsKept is true only when every password went to the vault or to the file, and PasswordsStored is how many the vault took. OwnersUpdated counts the existing accounts that were given the manager in the data, OwnersNotFound names the new ones whose manager is not seeded, PrincipalNamesUpdated counts the existing accounts that were given a service principal name they lacked, DelegationsUpdated those that were given a delegation target, and Errors holds one message for each row, set of names or delegation that failed.

## NOTES

Author: Jeffrey Stuhr

SecretStore Features:
- Use -UseSecretStore to store passwords in an encrypted vault
- Automatically installs required SecretManagement/SecretStore modules if not present
- Creates computer-level vault for shared access (when run as administrator)
- Retrieve passwords later using Get-ADTestPasswordFromVault function

## RELATED LINKS

- [Get-ADTestPasswordFromVault]()
- [New-ADTestOUStructure]()
- [New-TestEnvironment]()
- [about_TestEnvironment]()
