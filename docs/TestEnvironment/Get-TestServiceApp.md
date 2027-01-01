---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/Get-TestServiceApp.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: Get-TestServiceApp
---

# Get-TestServiceApp

## SYNOPSIS

Reports the bootstrapped credential and whether it still works

## SYNTAX

### __AllParameterSets

```
Get-TestServiceApp
```

## DESCRIPTION

Dispatches to the provider the session is connected through, which was fixed by
Connect-TestEnvironment. The provider is deliberately not a parameter here: naming it again on every
call is how a script ends up seeding one directory and tearing down another, and the connection
already knows the answer.

The provider's own parameters are mirrored onto this function at binding time, so provider-specific
switches keep working through it with tab completion and validation intact, and a parameter the
provider does not have fails at binding rather than being quietly dropped.

ApplicationExists on Entra and AccountExists on Authentik and FreeIPA are $true or $false only when the
service has said so. They are $null when it has not: the session is connected to another tenant, instance
or realm than the one of the record, or the read was refused. A warning gives the reason. Do not
bootstrap again because of a $null. On Entra the same holds for GrantedNow, which is an empty list when
nothing is consented and $null when that could not be read.

With -TestCredential, CredentialWorks is $false only for a credential that cannot sign in: the service
refused it, or the certificate store of this computer has no usable key for it. It is $null, with a
warning, when the service did not decide, for example because it answered with a server error, or when the
vault of the Entra key could not be read. CertificatePresent is $null in that last case too. On Authentik a
token that signs in under another name than the record's is $true, with a warning: the account was renamed.
Rotate a credential for a $false and not for a $null.

## EXAMPLES

### Example 1: Runs against the connected provider

```powershell
Get-TestServiceApp
```

Output: The provider's own result

Use case: The normal path, after Connect-TestEnvironment

### Example 2: Proves the stored Entra credential still authenticates

```powershell
Get-TestServiceApp -TestCredential
```

Output: The app's identifiers and a result for the sign-in attempt.

Use case: Diagnosing a failed Connect-TestEnvironment before rotating anything. -TestCredential is
mirrored from the Entra provider.

### Example 3: Reads the Okta service app record for another org

```powershell
Get-TestServiceApp -OrgUrl https://dev-654321.okta.com
```

Output: The client id, key id and credential path recorded for that org.

Use case: Checking which org a credential file belongs to when several have been bootstrapped from
one machine.

## PARAMETERS

### CommonParameters

This cmdlet supports the common parameters: -Debug, -ErrorAction, -ErrorVariable,
-InformationAction, -InformationVariable, -OutBuffer, -OutVariable, -PipelineVariable,
-ProgressAction, -Verbose, -WarningAction, and -WarningVariable. For more information, see
[about_CommonParameters](https://go.microsoft.com/fwlink/?LinkID=113216).

## INPUTS

### None

This command does not accept pipeline input.

## OUTPUTS

### AuthentikServiceAppStatus

The Authentik provider's description of the stored service account: BaseUrl, Username, UserPk, how the token is protected (Protection, VaultName, SecretName), CredentialPath, CreatedUtc, AccountExists, and CredentialWorks, the result of a sign-in when -TestCredential asks for one.

### EntraServiceAppStatus

The Entra provider's description of the stored service app: TenantId, TenantName, DisplayName, ClientId, the certificate (CertificateThumbprint, CertificateExpires, CertificatePresent) and how its key is protected (KeyProtection, VaultName), ApplicationExists, GrantedAtBootstrap, GrantedNow, RecordPath, CreatedOn, and CredentialWorks, the result of a sign-in when -TestCredential asks for one.

### FreeIPAServiceAppStatus

The FreeIPA provider's description of the stored service account: BaseUrl, Username, how the password is protected (Protection, VaultName, SecretName), PinnedCa, CredentialPath, CreatedUtc, AccountExists, and CredentialWorks, the result of a sign-in when -TestCredential asks for one.

### OktaServiceAppStatus

The Okta provider's description of the stored service app: OrgUrl, ClientId, AppId, Label, Scopes, how the private key is protected (Protection, Encrypted, VaultName, SecretName), CredentialPath and CreatedUtc. It carries no sign-in result. With -IncludePrivateKey it also carries the key, in PrivateJwk.

## NOTES

The command's own errors have these ids:

- TestEnvironmentNotConnected: the session is not connected to a provider.
- TestEnvironmentCommandNotImplemented: the provider has no command for this.

Each of these ends the command. A script goes on after it unless it sets `$ErrorActionPreference` to
`Stop` or makes the call in a `try`. -ErrorAction Stop on the call does not end the script.

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-TestServiceApp]()
- [Get-TestAccessToken]()
- [Connect-TestEnvironment]()
- [about_TestEnvironment]()
