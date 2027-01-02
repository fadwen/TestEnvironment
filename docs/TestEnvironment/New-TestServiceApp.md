---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/New-TestServiceApp.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 09 2026
PlatyPS schema version: 2024-05-01
title: New-TestServiceApp
---

# New-TestServiceApp

## SYNOPSIS

Bootstraps the application the module authenticates as

## SYNTAX

### __AllParameterSets

```
New-TestServiceApp [-WhatIf] [-Confirm]
```

## DESCRIPTION

Dispatches to the provider the session is connected through, which was fixed by
Connect-TestEnvironment. The provider is deliberately not a parameter here: naming it again on every
call is how a script ends up seeding one directory and tearing down another, and the connection
already knows the answer.

The provider's own parameters are mirrored onto this function at binding time, so provider-specific
switches keep working through it with tab completion and validation intact, and a parameter the
provider does not have fails at binding rather than being quietly dropped.

On Entra, when the previous credential record keeps its key in the certificate store, that certificate
and its private key are removed once the new record is written. That is so when -Force replaces the
application, and also without -Force when the application is already gone from the tenant. An
application deleted in the portal can be restored for 30 days and would need that key, so the question
and -WhatIf name the certificate.

On Okta, -Force deactivates the old app before it deletes it. When Okta refuses the deletion, the command
ends and registers nothing. If the old app was deactivated by then, the error says so, and its key gets no
token until the app is activated in the admin console or a later run replaces it. If the deactivation was
refused too, the error says why, and the app and its key are as they were.

When the previous record keeps its credential in a vault, the question and -WhatIf say what happens to it,
on every provider. The previous record is the only thing that names it, so it is removed from the vault
once the new record is written, unless the new one was stored in its place. On Okta it never is, because
the name of a key holds the client ID, and the new app has another. A credential whose record does not
name this service is left, and a warning names it. A warning also names one that could not be removed, or
whose vault is no longer registered, and the new account works all the same. A SecretStore with a password of its own needs -VaultPassword for the removal,
also without -UseSecretStore.

On Entra the new key is written over the old one when it goes to a SecretStore vault, also under another
-VaultName, because SecretStore has one store for each user and two vault names are two names for it. When
it goes to the certificate store, or when one of the two vaults belongs to another extension, the old key
and the password that unwraps it are removed from their vault.

## EXAMPLES

### Example 1: Runs against the connected provider

```powershell
New-TestServiceApp
```

Output: The provider's own result

Use case: The normal path, after Connect-TestEnvironment

### Example 2: Stores the new credential in the SecretStore instead of a file

```powershell
New-TestServiceApp -UseSecretStore
```

Output: The app created and the vault the credential went to.

Use case: A shared machine, where a private key on disk under the profile is the wrong place for it.
On Linux and macOS every provider requires the switch, because neither the file nor the certificate
store of the Entra provider can be relied on to encrypt the credential there.

### Example 3: Names the Entra app and shortens its certificate lifetime

```powershell
New-TestServiceApp -DisplayName LabSeeder -CertificateValidityDays 90 -PassThru
```

Output: The application, its service principal and the certificate thumbprint.

Use case: A tenant with a policy on credential lifetime. These parameters are the Entra provider's;
Okta's bootstrap takes -Label and -KeySize instead.

### Example 4: Makes a second Okta app beside the first

```powershell
New-TestServiceApp -Label 'Second seeder' -CredentialPath ./second.serviceapp.json
```

Output: The second app, with its key in a file of its own.

Use case: Two seeders on one Okta org. The default credential file is named after the host alone, so
without -CredentialPath the command ends with an error and changes nothing while the first app still
exists. Authentik and FreeIPA do the same for an account made under another -Prefix. Teardown looks
for a credential file only at the default path, so delete one kept elsewhere by hand. Entra has no
-CredentialPath: its record and vault secret are named after the tenant, so a tenant has one service
app, and a bootstrap under another -DisplayName or prefix ends with an error while the first app
exists, also with -Force, which replaces only the apps of its own name.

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

### AuthentikServiceApp

The Authentik provider's description of the service account it created, when -PassThru is supplied: BaseUrl, Username, UserPk, SuperuserGroup, CredentialPath, Protection, VaultName, HandoverVerified and Warnings.

### EntraServiceApp

The Entra provider's description of the app it created, when -PassThru is supplied: TenantId, TenantName, DisplayName, ClientId, ApplicationObjectId, ServicePrincipalId, CertificateThumbprint, KeyProtection, VaultName, GrantedPermissions, RefusedPermissions, HandoverVerified, HandoverRoles and RecordPath.

### FreeIPAServiceApp

The FreeIPA provider's description of the service account it created, when -PassThru is supplied: BaseUrl, Username, AdminGroup, CredentialPath, Protection, VaultName, HandoverVerified and Warnings.

### OktaServiceApp

The Okta provider's description of the app it created, when -PassThru is supplied: ClientId, AppId, Label, Scopes, AdminRoles, CredentialPath, Protection, VaultName, ApiTokenRevoked and Warnings.

## NOTES

The command's own errors have these ids:

- TestEnvironmentNotConnected: the session is not connected to a provider.
- TestEnvironmentCommandNotImplemented: the provider has no command for this.

Each of these ends the command. A script goes on after it unless it sets `$ErrorActionPreference` to
`Stop` or makes the call in a `try`. -ErrorAction Stop on the call does not end the script.

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

SupportsShouldProcess is declared but ShouldProcess is never called here.
Both halves are
deliberate.
Declaring it is what makes -WhatIf and -Confirm bind at all: they are optional
common parameters, so a wrapper that omits it rejects "-WhatIf" as an unknown parameter
rather than forwarding it - which is how a dispatch layer silently takes -WhatIf away from
every command behind it.
Not calling it is what keeps the prompt in one place: the
provider function does the work, knows what it is about to touch, and carries its own
ConfirmImpact.
A wrapper that prompted as well would ask twice for one action.

## RELATED LINKS

- [Get-TestServiceApp]()
- [Connect-TestEnvironment]()
- [about_TestEnvironment]()
