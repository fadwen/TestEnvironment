---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/Connect-TestEnvironment.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: Connect-TestEnvironment
---

# Connect-TestEnvironment

## SYNOPSIS

Connects to an identity provider and makes it the one the session works against

## SYNTAX

### __AllParameterSets

```
Connect-TestEnvironment [-Provider] <string> [-PassThru]
```

## DESCRIPTION

The single entry point for every provider. Naming the provider once here is what lets everything
afterwards - New-TestEnvironment, the report, teardown - be provider-agnostic: they read the active
connection rather than being told again.

Everything except -Provider is mirrored from the provider's own connect command once -Provider is
known, so this function never has to restate what a provider needs.

Every provider that stores a credential answers to -UseStoredCredential as well as its own name for
it: -UseSecretStore on Entra, -ServiceApp on Okta, -ServiceAccount on Authentik and FreeIPA,
-UseStoredSecret on PingOne. A script that reconnects to whichever provider it is handed can use the
one name. Active Directory connects as the caller's own identity and stores nothing.

On PingOne and OneLogin, -SaveSecret writes a credential record once the connection has been proved, in
place of the one before. When that one kept its secret in a vault, the secret is removed from it after the
new record is written, unless the new one was stored in its place, and a warning names one that was left.
A SecretStore with a password of its own needs -VaultPassword for the removal, also without
-UseSecretStore.

A connect that fails leaves no provider active and drops the earlier connection to the provider it names, so
that the next command does not write to the old directory. A connection to another provider stays. On PingOne
and OneLogin the client secret of the dropped connection is disposed, as Disconnect-TestEnvironment does it: a
SecureString that was given to both connects cannot be used for a third. On Active Directory the commands that
make one kind of object, such as New-ADTestUser, need no connection: without one they work against the domain of
the computer. A script that calls them after a connect therefore has to stop when the connect fails.

It was written the other way first, with a parameter set per provider and credential type, and that
broke the moment a second provider arrived. The sets were all Entra's, so 'Connect-TestEnvironment
-Provider AD' - which needs no credentials at all, because Active Directory uses the caller's own
Windows identity - matched the default Entra set and demanded a TenantId, a ClientId and a
certificate thumbprint that do not exist in that world. Reflecting instead means a provider that
needs nothing asks for nothing, and adding a third provider changes no parameters here.

An interactive Entra sign-in is the bootstrap credential, held only to create the service app
that later sessions connect as. When it succeeds, the command checks whether the tenant already
holds that app and whether this machine holds its credential, and prints the next command for the
case it found: connect app-only with the stored credential, create the app, or replace one whose
private key is on another machine.

## EXAMPLES

### Example 1: Imports RSAT, checks elevation and detects the domain

```powershell
Connect-TestEnvironment -Provider AD
```

Output: Nothing, unless -PassThru is supplied

Use case: The normal path on a domain-joined machine

### Example 2: Connects app-only to Entra with a certificate

```powershell
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -ClientId $clientId -CertificateThumbprint $thumbprint
```

Output: Nothing, unless -PassThru is supplied

Use case: The normal path once an Entra service app has been bootstrapped

### Example 3: Reconnects with whatever the provider stored

```powershell
Connect-TestEnvironment -Provider PingOne -EnvironmentId $environmentId -ClientId $clientId -UseStoredCredential
Connect-TestEnvironment -Provider FreeIPA -BaseUrl https://ipa.example.com -UseStoredCredential
```

Output: Nothing, unless -PassThru is supplied

Use case: The same switch for every provider, once each has bootstrapped and stored its credential

### Example 4: Signs a human in once so the module can create the app it uses afterwards

```powershell
Connect-TestEnvironment -Provider Entra -TenantId $tenantId -Interactive
New-TestServiceApp
```

Output: The device code to enter, then the connection. The code has to be seen, so with
`-InformationAction SilentlyContinue` or `Ignore` the call fails with `DeviceCodeSignInSilenced`
before any code is requested.

Use case: First run against a new tenant

## PARAMETERS

### -PassThru

{{ Fill PassThru Description }}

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

### -Provider

Which identity provider to connect to. Everything else this command accepts depends on this, so
supply it first when using tab completion.

```yaml
Type: System.String
DefaultValue: ''
SupportsWildcards: false
Aliases: []
ParameterSets:
- Name: (All)
  Position: 0
  IsRequired: true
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

### TestEnvironmentConnection

Only when -PassThru is supplied: the connection object the chosen provider returned, naming the tenant, domain or org it resolved and the prefix in force. Nothing is written to the pipeline otherwise.

## NOTES

The command's own errors have these ids:

- TestEnvironmentProviderNotLoaded: the module has no provider of that name.
- TestEnvironmentCommandNotImplemented: the provider has no command for this.
- TestEnvironmentNoConnection: the provider's own command ended without an error and returned no connection.

A connection that the provider refuses, such as one with a wrong token, ends the command with the error of
the provider's own command. That one has an id only where the provider gives it one.

Each of these errors ends the command and leaves no provider active. A script goes on after it unless it
sets `$ErrorActionPreference` to `Stop` or makes the call in a `try`. -ErrorAction Stop on the call does not
end the script.

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [Disconnect-TestEnvironment]()
- [Get-TestEnvironmentProvider]()
- [New-TestServiceApp]()
- [New-TestEnvironment]()
- [about_TestEnvironment]()
