---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-ADTestOUStructure.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-ADTestOUStructure
---

# New-ADTestOUStructure

## SYNOPSIS

Creates the standardized organizational unit (OU) structure for AD test data.

## SYNTAX

### __AllParameterSets

```
New-ADTestOUStructure [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates a comprehensive OU structure including TestData parent OU and sub-OUs for Users (by
department), Groups (by category), Devices (by type), and ServiceAccounts. Supports WhatIf for
preview mode.

A unit that cannot be created does not stop the run: every other unit is still tried, apart from those
in the failed one. The same goes for a unit that you decline under -Confirm. A unit that could not be
looked up may exist, so the units in it are tried. The error for each unit that failed is written last,
after the result -PassThru returns, so under -ErrorAction Stop it ends the command only once the rest of
the work is done. A pipeline or -OutVariable has the result by then, while a variable assigned from the
call is not assigned.

The names of the departments are read first, from ADUsers.csv in the module. When that file is missing or
cannot be read, the command ends with an error, makes no unit and returns no result. The same goes for a
domain that cannot be read.

## EXAMPLES

### Example 1: Creates the complete OU structure

```powershell
New-ADTestOUStructure
```

### Example 2: Shows what would be created without making changes

```powershell
New-ADTestOUStructure -WhatIf
```

### Example 3: Creates the OU structure and returns results for further processing

```powershell
$results = New-ADTestOUStructure -PassThru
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

### ADTestOUStructureResult

Only when -PassThru is supplied: Created and Skipped name the organizational units made and those
that already existed. Errors names each one that could not be made or looked up, and Failed is the same
list under the name earlier releases gave it; the step succeeded when Errors is empty. The units inside
one that could not be made are in none of the lists: its entry stands for them and says that they were
not tried.

Each entry of Errors is written as an error as well, with the id ADTestOUNotCreated for a unit that the
directory refused to create and ADTestOULookupFailed for one that could not be looked up. A domain or a
data file that cannot be read ends the command with ADTestOUStructureFailed before a unit is made.

## NOTES

Author: Jeffrey Stuhr

## RELATED LINKS

- [New-ADTestUser]()
- [New-ADTestDevice]()
- [New-ADTestSecurityGroups]()
- [New-ADTestServiceAccount]()
- [New-TestEnvironment]()
- [about_TestEnvironment]()
