# Test stubs

## Overview & Purpose

Stand-ins for modules that a CI runner may not have, so the suites can run anywhere. Pester
cannot mock a command that does not exist, and the AD provider calls the RSAT
`ActiveDirectory`, `GroupPolicy` and `DnsServer` cmdlets while the credential code calls
SecretManagement and SecretStore. On a host without those modules every mock of them would
fail. `TestEnvironment` itself imports without them: it declares no `RequiredModules`, and the
AD provider imports RSAT only when it connects.

`Add-ADTestStubPath.ps1` **appends** this directory to `PSModulePath`. Appending rather than
prepending is deliberate: a host that has the real module keeps using it and the suite
exercises the true binding surface, while a host without it falls back to the stub:

| Host | Real modules | Stubs |
| --- | --- | --- |
| Windows runner of GitHub | The three commands Windows has | RSAT, SecretManagement and SecretStore |
| Linux job | SecretManagement and SecretStore | RSAT and the three commands |
| Domain controller with RSAT and SecretManagement | All | None |

So a test can fail in one job alone, for a parameter that the stub has and the real command does not.
A stub is the parameters of one version, read on the day it was generated.

The stubs do not weaken the suites. Every command a test relies on is still mocked; the
stub only makes the command exist so the mock can be attached.

`WindowsOnlyCommand` is not a module that exists. PowerShell has `Get-Acl`, `Set-Acl` and
`Resolve-DnsName` on Windows only, in modules whose names exist on Linux and macOS as well or that
Windows alone has, so their stand-ins are in a module with a name of its own. On Windows the real
commands are found first.

## Provenance

The `.psm1` files are **generated, not hand-written** - do not edit them directly. Each
function is empty and declares exactly the parameters the real cmdlet declares, so a call
the real cmdlet would reject fails here too. Parameter types are carried over wherever the
type ships with PowerShell itself (`SecureString`, `PSCredential`, `bool`, and the
`Nullable<T>` forms the AD cmdlets use); types that live in the AD assemblies are left off,
since the runner has no way to load them.

To regenerate, run `Update-ADTestStub.ps1` in Windows PowerShell on a host that has the real modules -
a domain controller with RSAT and SecretManagement installed. PowerShell 7 reaches the Group Policy
module through a Windows PowerShell session, which loses the parameter types, so the script refuses it.
Commit every file that changed, because they share one header:

```powershell
.\Update-ADTestStub.ps1 -OutputPath .
```

## Available Scripts

| Script Name | Description |
|-------------|-------------|
| [Add-ADTestStubPath](./Add-ADTestStubPath.ps1) | Appends this directory to PSModulePath so the stubs are discoverable |
| [Update-ADTestStub](./Update-ADTestStub.ps1) | Regenerates the stub modules from the real cmdlets on an RSAT host |
