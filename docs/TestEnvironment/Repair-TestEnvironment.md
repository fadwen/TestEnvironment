---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/Repair-TestEnvironment.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 14 2026
PlatyPS schema version: 2024-05-01
title: Repair-TestEnvironment
---

# Repair-TestEnvironment

## SYNOPSIS

Puts back what verification found missing, re-running only the steps that own it

## SYNTAX

### __AllParameterSets

```
Repair-TestEnvironment [-SkipMembership] [-AccountPassword <securestring>] [-ExportPasswordFile]
 [-UseSecretStore] [-VaultName <string>] [-VaultPassword <securestring>] [-WhatIf] [-Confirm]
```

## DESCRIPTION

Runs Test-TestEnvironment against the active provider, works out from what failed which seed steps
own the missing objects, re-runs those steps alone through the provider's own orchestrator, and
verifies again. Every seed step is idempotent, so what exists is reused and what is missing is
created; a name that came back wrong is repaired the same way where the provider's user step
updates an existing user.

Each provider says in its Initialize.ps1 which step owns which check, and which steps run alongside
any repair: the administrative units and the containment pass on Entra, the OU structure on Active
Directory, because a repaired object has to have a container and land in it. A test holds every
provider's map to covering every check its verifier judges, so a check cannot be added without saying
which step puts it back.

On Active Directory a repair that runs the user, service account or device step also runs the groups
step. It puts a re-created account back into its groups, and it adds the owners of re-created devices
to the group that takes its members from them. The group rules are evaluated against what exists, so
the first verification cannot report the memberships that depend on a missing object.

On Entra a deleted group fails the check of its guests' memberships too, so the guest step runs with the
groups step and adds the guests again.

A deleted person also takes the links of what they owned: computers, groups and service accounts, and
of the people they managed. The repair that creates the person again puts those links back, and one
that was lost in another way is a failed check of its own.

On Active Directory a deleted group also takes the link of the password policy that applied to it, so a
repair that puts the group back applies the policy to it again.

On FreeIPA a deleted user or group is also gone from the member managers of the groups and host groups it
managed. The repair that puts it back runs the steps that write those, so it manages them again. With
-SkipMembership the host groups stay without it, because the managers are not read. A deleted host is gone
from the hosts it managed as well, and the step that puts it back writes that again with it.

Otherwise a repair on FreeIPA that puts a group or a host group back does not repair what named it. The
HBAC and sudo rules, netgroups, CA ACLs and the other types that Test-TestEnvironment only counts lose a
deleted group in the realm, and no check reports that. Running New-TestEnvironment again writes them.

Entra answers a read from one of several copies of the directory, and one can be behind what the repair
has just written. There, a check that still fails after the repair is read again after 10, 20, 30 and 60
seconds until it passes, so the command can take two minutes longer, and the time of up to four more
verifications. A check that has passed stays passed, unless a later read has more to judge, as with the
values of an object that was not there before. It does not wait for an object that the data does not
describe, or for a check that looks for something a step reported as not written, such as a guest whose
invitation was refused, or the manager and the memberships of a user who could not be created. A user
whose UPN is held by one that Entra does not list yet is the exception: that one can be the seed's own and
appear in the meantime, so the command waits for it. On the other providers nothing is read again.

A check that could not be read, of the kind Unread, is not repaired, because nobody knows what is missing.
One that failed before and could not be read after leaves the result as not known to be repaired: Repaired
is $false then, also when After.Passed is $true. When nothing had to be repaired or the repair succeeded,
the last line of the output names every check that was not read. Otherwise it names those that failed
before and could not be read again.

What is there that the data does not describe is reported and left alone. Removing an object the
module owns is teardown's job, with its confirmation, not repair's.

Repair runs the steps with their defaults, apart from what becomes of passwords. Nothing remembers what
the seed was given, so give the repair the same: -AccountPassword on Active Directory, Okta, Authentik
and FreeIPA; -ExportPasswordFile on Active Directory and Okta; -UseSecretStore, -VaultName and
-VaultPassword on Active Directory. One that the connected provider's repair does not take is an error,
and so is -VaultName or -VaultPassword without -UseSecretStore. Nothing is run then.

On Active Directory and Okta, users that a repair puts back without -AccountPassword get a newly
generated password, which the users that were there do not have. Without -ExportPasswordFile it is only
in SeedResult.Operations.Users.Results.GeneratedPassword. The passwords of service accounts that an
Active Directory repair creates are always new, and without a file or a vault only in
SeedResult.Operations.ServiceAccounts.Results.PasswordData. A warning says so when a generated password
is only in the result.

On Authentik and FreeIPA, users that a repair puts back without -AccountPassword get no password and
cannot sign in, and no warning says so. The options work only on the repair that creates the accounts: a
later one leaves the password of an account that exists alone, so a password that was not kept or not
given has to be reset.

When the first verification cannot read the directory, the command ends with that error and runs no step.
The error is a terminating one whatever -ErrorAction says, and a script goes on after it unless it sets
`$ErrorActionPreference` to `Stop` or makes the call in a `try`.

A seed that fails does not cost the repair its result. The second verification runs and the result is
written. An error that ended the seed or the second verification follows the result, as a non-terminating
error, so without -ErrorAction Stop a script goes on after it. The errors a seed writes without ending
arrive as they are written, before the result.

Under -ErrorAction Stop the first error of a step ends the seed. The seed runs its other steps and writes
its result first, so SeedResult has it. The error then follows the repair's result
and ends the command: a command further down the pipeline has received the result by then, while a
variable assigned from the call is not assigned. To stop and still have the result, name a variable
with -OutVariable. When the verification failed as well, only the first error is written and the
warning names the second.

## EXAMPLES

### Example 1: Repairs whatever a partial seed left out

```powershell
Repair-TestEnvironment
```

Output: The checks that failed, the steps re-run for them, and the second verification's verdict.

Use case: A seed that lost a step to a throttled hour, or an object somebody deleted by hand.

### Example 2: Shows what a repair would run

```powershell
Repair-TestEnvironment -WhatIf
```

Output: The failed checks and the steps that own them; nothing runs.

Use case: Deciding whether to repair or to tear down and re-seed.

### Example 3: Repairs without the membership reads

```powershell
$ErrorActionPreference = 'Stop'
$repair = Repair-TestEnvironment -SkipMembership
$repair.After.Checks | Where-Object { $_.Passed -eq $false }
```

Output: The repair result, and whatever still fails after it. The first line makes a script end when the
directory refuses the first read, because $repair would then keep the value it had before.

Use case: Membership reads are the expensive part of verification on a large seed; this skips them
on both sides and lists what a second look should be about.

### Example 4: Puts lost users back with the password the lab uses

```powershell
$labPassword = Get-Secret -Name 'LabPassword' -Vault 'Lab'
Repair-TestEnvironment -AccountPassword $labPassword
```

Output: The repair result; the users that were created again have the given password.

Use case: A lab whose seed was given -AccountPassword, so that every seeded user keeps one password.

### Example 5: Keeps the passwords of what an Active Directory repair creates

```powershell
Repair-TestEnvironment -UseSecretStore -ExportPasswordFile
```

Output: The repair result, and the path of the file with the new passwords.

Use case: A seed that stored the service account passwords in the vault, where the new ones belong too.

## PARAMETERS

### -AccountPassword

The password of the users that the repair creates, on Active Directory, Okta, Authentik and FreeIPA, as
a SecureString. Without it Active Directory and Okta generate one, and on Authentik and FreeIPA the users
cannot sign in. A user that exists keeps the password it has. On FreeIPA only the users whose row in the
seed data asks for a password get it, and one whose row says MustChange has to change it at the first
sign-in.

```yaml
Type: System.Security.SecureString
DefaultValue: ''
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

### -ExportPasswordFile

Write the passwords that the repair generated as plain text to a file in the current location, named
TestAccountPW-<timestamp>.txt and restricted to the current user, on Active Directory and Okta. Anyone
who can open the file can read every password in it.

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

### -SkipMembership

Verify without reading memberships, before and after, which is the expensive part. On Active
Directory an account that is put back then stays without its group memberships, unless a group is
missing as well. On Entra a group that is put back then stays without its guests, unless a guest is
missing as well. On FreeIPA a host group that is put back then stays without its hosts, unless a
host is missing as well, and a group without its users, unless a check of the users fails as well. A
user or a group that is put back then manages its groups again but not its host groups, unless a
check of the host groups fails as well, and a group that is put back stays without the users who
manage it, unless a check of the users fails as well. On Okta a user who is put back then stays
without the links to other users, unless the linked object definition is missing as well.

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

Store the passwords of the service accounts that the repair creates in a SecretStore vault, on Active
Directory. The required modules are installed if they are missing. The password of the users is never in
the vault.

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

The vault to use with -UseSecretStore. It is refused without that switch. The default is
ADTestEnvironment, the seed's own.

```yaml
Type: System.String
DefaultValue: ''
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

### -VaultPassword

The password of the SecretStore, with -UseSecretStore. It opens a store that is locked, and a store that
was never set up gets it as its password. Nothing prompts: a store that it does not open ends the step
with an error.

```yaml
Type: System.Security.SecureString
DefaultValue: ''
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

### TestEnvironmentRepair

Provider, Before (the first verification), StepsRun, SeedResult (the orchestrator's result, or $null
when no step ran or when the seed ended before it had one), After (the second verification, or $null when no step ran and
when it failed to run) and Repaired, which is $true when every check that has a verdict passed at the
end and none that failed before is Unread in After.

## NOTES

The command's own errors have these ids:

- TestEnvironmentNotConnected: the session is not connected to a provider.
- TestEnvironmentCommandNotImplemented: the provider has no command for this.
- RepairNotSupported: the provider does not say which seed step owns which check.
- RepairParameterNotApplicable: a password option was given that the seed of the provider does not take in a repair.
- RepairVaultWithoutSecretStore: -VaultName or -VaultPassword was given without -UseSecretStore.

Each of these ends the command. A script goes on after it unless it sets `$ErrorActionPreference` to
`Stop` or makes the call in a `try`. -ErrorAction Stop on the call does not end the script.

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [Test-TestEnvironment]()
- [New-TestEnvironment]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
