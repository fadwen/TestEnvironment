# Security

## Reporting a vulnerability

Please report a vulnerability privately through
[GitHub's private vulnerability reporting](https://github.com/fadwen/TestEnvironment/security/advisories/new)
rather than in a public issue. You will get an acknowledgement within a few days and a fix or a
mitigation as soon as one is ready; the report is credited in the release notes unless you ask
otherwise.

## What this module touches

TestEnvironment writes to a directory you point it at: an Entra ID tenant, an Active Directory
domain, an Okta org, an Authentik instance or a FreeIPA realm. Everything it creates carries the
`ZZ-TEST-` prefix and the `ZZ-TEST-seed` tag, and teardown proves ownership of each object before
deleting it. It never creates an enforcing Conditional Access policy, an active PIM assignment, a
default Authentik flow, or touches a rule a FreeIPA realm shipped with, and none of those states
is a parameter. If you find a path by which it could delete or change something it did not
create, that is a vulnerability: report it as one.

## Credentials

Credential records live under `~/.testenvironment`. On Windows a stored password, token, client secret
or Okta private key is DPAPI-protected, and so is the private key of an Entra certificate, which is in
the certificate store; with `-UseSecretStore` it goes to the SecretManagement vault instead. Linux and
macOS have no DPAPI, so there a command that saves one of them is refused without `-UseSecretStore`,
before it changes anything. The same holds on Windows when DPAPI does not work in the session. A record
that an earlier version wrote unencrypted is still read, with a warning that says how to replace it. An
Entra key that one put in the certificate store of Linux or macOS is not read: the connect ends with an
error that names `New-TestServiceApp -Force -UseSecretStore`, which replaces the app and removes the old
key. No private key is written to the working tree, and the keys behind the certificates the FreeIPA
provider has a realm issue are discarded the moment the request is signed. The secrets it generates for
OTP tokens, RADIUS proxies and identity providers are sent once and never kept or returned.

The passwords of the users and service accounts that a seed creates are generated for each run. They are
written as plain text only when the caller passes `-ExportPasswordFile`, to a file restricted to the
current user. The exceptions are a password that the caller chose with `-AccountPassword`, which is
never written, and the service account passwords that `-UseSecretStore` puts in a vault.

## Supported versions

Only the latest release on the PowerShell Gallery receives fixes.
