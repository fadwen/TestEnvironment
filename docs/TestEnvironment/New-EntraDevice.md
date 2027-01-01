---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-EntraDevice.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-EntraDevice
---

# New-EntraDevice

## SYNOPSIS

Restores the owners and unit of the seeded devices, which Graph cannot create

## SYNTAX

### __AllParameterSets

```
New-EntraDevice [[-DeviceKey] <string[]>] [[-Tier] <string[]>] [-SkipOwners] [-ShowProgress]
 [-PassThru] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Looks for the seeded devices described in Data\EntraDevices.csv, sets the registered owner of
each one that exists and places it in the Devices administrative unit, which puts either back if it
was lost. It creates no device.

Graph creates a device only for one of Microsoft's own applications. Any other caller is refused,
whether it connects as an application with Device.ReadWrite.All or as a signed-in administrator with
Directory.AccessAsUser.All: POST /devices answers 403 "Only first-party applications can write
alternative security identifiers on devices", and a body without alternativeSecurityIds answers 400
because the property is required. The devices the data describes and the tenant does not hold are
skipped with one warning that names the first three, rather than refused one by one.

A device found under its seeded name, for example one created before Graph closed this, or by
other means, is reused, so its owner and unit stay as the data describes them.

A device whose owner in the data does not exist is left unowned, which is an error.

Every error is written once the step's work and its result are done, so under -ErrorAction Stop the
other devices still get their owner and their administrative unit. The first error then ends the
command: a pipeline or -OutVariable has the result by then, while a variable assigned from the call
is not assigned.

## EXAMPLES

### Example 1: Restores the owner and unit of every seeded device

```powershell
New-EntraDevice
```

Output: None

Use case: Called by New-TestEnvironment with Entra the connected provider

### Example 2: Restores only the six designed device states

```powershell
New-EntraDevice -Tier Core
```

Output: None

Use case: A fast repair when seven hundred machines are not what you are testing

### Example 3: Returns two specific devices without touching their owners

```powershell
New-EntraDevice -DeviceKey win-noncompliant, mac-unmanaged -SkipOwners -PassThru
```

Output: The two device objects, for each of them that exists.

Use case: Checking which designed devices a tenant holds.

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

### -DeviceKey

Acts only on the named devices, by their Key column. Defaults to all of them.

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

### -PassThru

Returns the seeded devices found in the tenant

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

Draws a progress bar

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

### -SkipOwners

Places the devices in their unit but sets no registered owners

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

Acts only on Core rows (the designed states) or only on Bulk rows (the volume).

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

### EntraDevice

One object per seeded device found in the tenant. RegisteredOwner is the key of the owner that the device has from this seed, and is empty when the owner could not be set. It is empty for every device with -SkipOwners, which reads no owner. They are written only when -PassThru is supplied. Nothing is written to the pipeline otherwise.

## NOTES

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-EntraUser]()
- [New-EntraConditionalAccessPolicy]()
- [New-TestEnvironment]()
- [about_TestEnvironment]()
