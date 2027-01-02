---
document type: cmdlet
external help file: TestEnvironment-Help.xml
HelpUri: https://github.com/fadwen/TestEnvironment/blob/main/docs/TestEnvironment/Test-TestEnvironment.md
Locale: en-US
Module Name: TestEnvironment
ms.date: 09 14 2026
PlatyPS schema version: 2024-05-01
title: Test-TestEnvironment
---

# Test-TestEnvironment

## SYNOPSIS

Verifies that what is seeded through the active provider matches the seed data

## SYNTAX

### __AllParameterSets

```
Test-TestEnvironment [-Wait] [<CommonParameters>]
```

## DESCRIPTION

Dispatches to the provider the session is connected through, which was fixed by
Connect-TestEnvironment. The provider is deliberately not a parameter here: naming it again on every
call is how a script ends up verifying one directory after seeding another, and the connection
already knows the answer.

Every provider answers the same questions. Is every user, group and other object the seed data
describes present, found the way teardown finds them, and is nothing there that the data does not
describe? Does every name match the data by codepoint, so a name that came back mangled is caught
rather than passed by a comparison that calls a decomposed and a precomposed name equal? Does every
membership the data lists or its rules define hold? Object types whose count depends on a licence,
or that do not map one to one onto seed rows, are counted and reported without a verdict. One that could not
be read, because the directory refused it, has a check of the kind Unread: its Found is empty and not zero, the
console says that it could not be read, and it takes no part in the verdict either.

The result is one object for every provider: Provider, Target, VerifiedOn, Checks, Failed and
Passed. Each check carries Name, Kind, Expected, Found, Missing, Unexpected and Passed, with the
full lists of missing and unexpected names, so a script can act on them and a diff of two results
is about the directory. The console shows one line per check and a verdict.

On Active Directory that includes the owners of computers and groups, the managers of users and
service accounts, the principal names and the constrained delegation of the service accounts, the password
policies, the group each one applies to, and the DNS zones with the records in them. A principal name or a
delegation target that somebody added is not reported. Where the DnsServer module is not available, the two
checks of DNS are Unread and a warning says why. Reading password policies takes an account with the right to: for one without it, all
of them and the groups they apply to are reported missing. A domain that was seeded with
`-Skip PasswordPolicies` or `-Skip Dns` fails those checks, as it does for any other step left out.

On Entra that includes the manager of each user, the directory extensions, the values that the seed
gives every user, every group and every guest that is there, and the six that only the first nine users
get. A tenant that was seeded with `-Skip DirectoryExtensions` fails the checks of the extensions. The
guests are counted and a missing one is not named, because Entra makes up the login of an invited guest.
Each guest that is there has to be in the groups the data puts it in. A tenant that refuses invitations has
fewer guests than the data, and their memberships are not judged. A user is a guest by type, or by the
#EXT# in the login, which a guest who was converted to a member keeps. Entra goes on listing an object for
a while after it was deleted. Such an object is not counted, so it is missing. A named location, a policy, a
role or a service principal is counted until Entra stops listing it, unless this session deleted it.

That has two effects. What this session deleted is not counted for ten minutes, also when somebody has
restored it from the recycle bin in the meantime. It is then reported missing, and Repair-TestEnvironment does
not find it either, so start a new session after a restore. And when Entra lists an object that it does not
give by its id, it is asked twice more, which can take 15 seconds for each type.

On FreeIPA, Okta and Authentik that includes the manager of each user. Okta keeps a manager by login and
by name, and both have to be the ones the seed wrote. On FreeIPA the managers of preserved users are not
judged, because the seed does not write to a preserved entry again. The host groups of FreeIPA are judged
by name like the groups, and every group and host group has to be in the parents that the data names, and to
have the member managers, the users and groups who may change its members, that the data gives it. A host
that the data puts under another one has to be managed by it. A realm that was seeded with
`-Skip Hostgroups` fails the checks of the host groups.

On Authentik and PingOne every group has to be in the parents that the data names as well. PingOne is asked
for the parents of each nested group and for the groups of each person by itself. -SkipMembership leaves the
nesting out on all three, and the member managers and the managers of the hosts of FreeIPA.

On Okta the linked object definition of the data has to be there, and each pair of users that the data links
with it has to be linked. Okta is asked for the links of one user at a time. -SkipMembership leaves the links
out, and the definition is judged either way.

Active Directory, Entra and Okta are asked for the members of one group at a time, PingOne as above, and the
DNS server of a domain for the records of one zone at a time. When one of those reads fails, what the data
puts there is not called missing, and a warning gives the reason. The check fails for what the other reads
show to be missing, and is Unread when they show nothing. An answer that the group, the zone or the person is
not there is not such a failure: what the data puts there counts as missing, and the warning says that.

Entra answers a read from one of several copies of the directory, and for some minutes one can be behind
what a seed has just written. A verification made right after a seed can then fail for a tenant that is in
order. With -Wait a check that fails is read again after 10, 20, 30 and 60 seconds until it passes, and
the verdict is given once, for the last answer. A check that has passed stays passed, unless a later read
has more to judge. An object that the data does not describe is not waited for. A check that cannot pass,
such as the guests of a tenant that refuses invitations, costs all four reads and the two minutes. On the
other providers -Wait changes nothing, so one script can use it on all of them.

Memberships are judged on what is missing only. A dynamic group, a group rule and an automember
rule each add members the data never lists, and that is not a fault. Identifiers a directory folds -
a UPN, a SAM account name, an Okta login, a FreeIPA uid or host name, a PingOne username - are
compared case-insensitively; names are compared exactly.

The provider's own parameters are mirrored onto this function at binding time, so -SkipMembership
and -Quiet keep working through it with tab completion and validation intact.

## EXAMPLES

### Example 1: Verifies the connected provider

```powershell
Test-TestEnvironment
```

Output: One line per check, a verdict, and the result object.

Use case: Finding out whether an estate that was seeded earlier still holds what the seed made. Right
after a seed, use -Wait as in the next example.

### Example 2: Gates a pipeline on the estate matching the data

```powershell
$ErrorActionPreference = 'Stop'
if (-not (Test-TestEnvironment -Wait -Quiet).Passed) { throw 'The seed does not match the data.' }
```

Output: Nothing on the console; the result object alone. The first line makes the script end as well when
the directory refuses a read, because there is then an error and no verdict.

Use case: A pipeline that seeds and then runs a test suite should stop when the seed is incomplete,
rather than let the suite fail on a missing user. -Wait keeps it from stopping because Entra does not
show yet what the seed has just written.

### Example 3: Lists what failed and why

```powershell
(Test-TestEnvironment -SkipMembership).Checks | Where-Object { $_.Passed -eq $false } | Select-Object Name, Missing, Unexpected
```

Output: The failed checks with the full lists of missing and unexpected names.

Use case: Finding out which of 318 users a partial seed did not create. -SkipMembership skips the
membership reads, which are the expensive part.

## PARAMETERS

### -Wait

Read the checks that fail again, for up to two minutes and the time of four more verifications, while the
directory can still be behind what was just written. Use it right after a seed. Only Entra needs it; on
the other providers every check is read once, with or without it.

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

### CommonParameters

This cmdlet supports the common parameters: -Debug, -ErrorAction, -ErrorVariable,
-InformationAction, -InformationVariable, -OutBuffer, -OutVariable, -PipelineVariable,
-ProgressAction, -Verbose, -WarningAction, and -WarningVariable. For more information, see
[about_CommonParameters](https://go.microsoft.com/fwlink/?LinkID=113216).

## INPUTS

### None

This command does not accept pipeline input.

## OUTPUTS

### TestEnvironmentVerification

Provider, Target, VerifiedOn, Checks, Failed and Passed. Passed is $true when every check that has
a verdict passed.

## NOTES

The command's own errors have these ids:

- TestEnvironmentNotConnected: the session is not connected to a provider.
- TestEnvironmentCommandNotImplemented: the provider has no command for this.

Each of these ends the command. A script goes on after it unless it sets `$ErrorActionPreference` to
`Stop` or makes the call in a `try`. -ErrorAction Stop on the call does not end the script.

A read that is refused, and without which nothing can be judged, ends the command with a terminating error and
no result, whatever -ErrorAction says. A script goes on after it unless it sets `$ErrorActionPreference` to
`Stop` or makes the call in a `try`.

Author: Jeffrey Stuhr
Blog: https://www.techbyjeff.net
LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

## RELATED LINKS

- [New-TestEnvironment]()
- [Get-TestEnvironmentReport]()
- [Remove-TestEnvironment]()
- [about_TestEnvironment]()
