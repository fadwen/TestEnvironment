---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-ADTestDevice.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-ADTestDevice
---

# New-ADTestDevice

## SYNOPSIS

Creates Active Directory test device objects from CSV data

## SYNTAX

### __AllParameterSets

```
New-ADTestDevice [[-BatchSize] <int>] [[-ThrottleLimit] <int>] [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Creates computer objects in Active Directory based on data from ADDevices.csv. Devices are placed in
appropriate type OUs (Workstations, Servers, etc.).

A device whose type has no OU under the seed OU is not created. Errors names the device and the OU, and
so does a warning. A later run creates the device once New-ADTestOUStructure has made the OU.

The command first reads which of the devices exist, and ends when it cannot. -WhatIf names each device
that it would create, also in a domain that has no OU yet, and CreatedDevices stays 0. -Confirm asks about
each of them, and about each owner it writes to a device that exists.

A device that lost the connection to the directory while it was created, or while its owner was set,
is tried once more after the batches. What still failed is in Errors. A device whose owner is not in
the seed, as after a seed with -Tier Core, is created without one and named in OwnersNotFound.

A device that exists is not created again. When its owner is not the one in the data, the owner is
written: the directory clears it when the person is deleted, also when they are created again.

## EXAMPLES

### Example 1: Creates all devices from ADDevices.csv using default batch size

```powershell
New-ADTestDevice
```

### Example 2: Creates devices in batches of 20 with maximum 3 concurrent batches

```powershell
New-ADTestDevice -BatchSize 20 -ThrottleLimit 3
```

### Example 3: Creates all devices in batches of 15 and returns results for further processing

```powershell
$results = New-ADTestDevice -PassThru -BatchSize 15
```

## PARAMETERS

### -BatchSize

Number of devices to process in each batch. Larger batches improve performance but
may consume more resources.

```yaml
Type: System.Int32
DefaultValue: 17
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

Asks for confirmation before each device is created, and before each owner of an existing one is written.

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

### -ThrottleLimit

Maximum number of concurrent batch operations. Adjust based on your domain
controller's capacity.

```yaml
Type: System.Int32
DefaultValue: 6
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

Names each device that would be created and each owner that would be written, and makes no change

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

### ADTestDeviceResult

Only when -PassThru is supplied: one object for the whole run. CreatedDevices and SkippedDevices
count the computers made and those that already existed, of TotalDevices. OwnersUpdated is how many
of the existing ones were given the owner in the data. OwnersNotFound names
the devices whose owner is not a seeded user, which is not an error. Errors holds one message for
each device that could not be created or given its owner; the step succeeded when it is empty.
CorrelationId identifies the run, and BatchesProcessed, BatchSize and ThrottleLimit record how the
devices were divided among the jobs.

## NOTES

Author: Jeffrey Stuhr

## RELATED LINKS

- [New-ADTestOUStructure]()
- [New-ADTestGroupPolicy]()
- [New-TestEnvironment]()
- [about_TestEnvironment]()
