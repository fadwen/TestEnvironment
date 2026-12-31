# Verify

Live verification, against a real directory. Nothing in this folder ships: `Build/Publish-Module.ps1`
stages an allowlist and this folder is not on it. The unit suite under `Tests/` reaches no tenant,
domain, org, instance, realm or environment by design, so this is where the other half of the
evidence comes from.

## What the module itself offers

`Test-TestEnvironment` is an exported command. After `Connect-TestEnvironment` it compares what the
connected provider holds with the seed data: every seeded object present and found the way teardown
finds it, nothing the module owns that the data does not describe, every name equal by codepoint, and
every membership the data lists or its rules define in place. It returns one object for every
provider, with the full lists of missing and unexpected names, and prints one line per check.

```powershell
Connect-TestEnvironment -Provider PingOne -EnvironmentId $environmentId -ClientId $client -UseStoredSecret
New-TestEnvironment
Test-TestEnvironment -Wait      # every check should pass
Remove-TestEnvironment -Force
Test-TestEnvironment -Quiet     # every check should now find nothing
```

## The cycle script

`Invoke-LiveCycle.ps1` runs exactly that sequence through the exported commands and exits non-zero
when the seed does not verify or the teardown leaves anything behind. It imports the module from
the working tree beside it, so what runs is the branch being verified.

```powershell
./Verify/Invoke-LiveCycle.ps1 -Provider Authentik -ConnectParameter @{ BaseUrl = 'https://auth.example.com'; ServiceAccount = $true }
./Verify/Invoke-LiveCycle.ps1 -Provider FreeIPA   -ConnectParameter @{ BaseUrl = 'https://ipa.example.com'; ServiceAccount = $true }
./Verify/Invoke-LiveCycle.ps1 -Provider PingOne   -ConnectParameter @{ EnvironmentId = $environmentId; ClientId = $client; UseStoredSecret = $true }
./Verify/Invoke-LiveCycle.ps1 -Provider OneLogin  -ConnectParameter @{ Subdomain = 'contoso'; UseStoredCredential = $true }
./Verify/Invoke-LiveCycle.ps1 -Provider Entra     -ConnectParameter @{ TenantId = $tenant; UseSecretStore = $true }
./Verify/Invoke-LiveCycle.ps1 -Provider AD        -ConnectParameter @{}
```

`-SkipSeed` verifies and removes what is already there. `-SkipTeardown` seeds and verifies and
leaves the estate in place. `-WhatIf` runs the seed and its verification and stops before the
teardown. `-PassThru` returns both verification results for inspection. The one after the teardown holds
for each type the answer that decided the verdict.

An Entra cycle can take up to four minutes longer than its seed and teardown, plus the time of eight
more verifications. Graph answers a read from any copy of the directory, and one can be behind: an
object that was just created is missing, and one that was just deleted is still listed. So a check that
fails after the seed, and a type that is still found after the teardown, are read again after 10, 20,
30 and 60 seconds, each only for as long as it is needed. The session remembers what it has deleted and would
not count it. The script makes it forget that before the first read after the teardown, so the answer comes
from the tenant and not from the teardown's own record. After the teardown the script fails for a type that no
read has found empty. A read that ends in an error is made again after the next pause. Those pauses are the
`LateReadDelay` of the provider's repair map, and the other providers have none: they are read once.

An error of the seed, of a verification or of the teardown is a finding and never ends the cycle, also in a
workflow step, where the error preference is `Stop`: what the seed did make is removed, and the summary comes
out. Only a connection that fails ends the script. `-SeedParameter` cannot turn that off: an `ErrorAction` in it
is not passed on.

A verification compares with the whole of the data and does not know what a seed left out. So a cycle with a
step in the `Skip` of `-SeedParameter` fails when what the step makes is judged: without `GuestUsers`, the
verification of an Entra tenant finds 0 of 4 guests. On a tenant that refuses the invitations, the cycle
therefore fails with the step and without it.

For every provider, a type that was counted after the seed and in no read after the teardown fails the
cycle, and so does a last read that ended in an error. Neither says that nothing is left. A type that could
be read neither after the seed nor after the teardown does not fail it, because a licence or a permission can
be the reason. The summary names it: the cycle says nothing about whether anything of that type is left.

## What a pass means, and what it does not

A pass means the data and the directory agree on the objects the seed describes by name, and that
nothing the module owns survived teardown. It does not prove every attribute on every object: the
verifier compares identifiers, display names and memberships, and counts the object types whose
rows do not map one to one onto objects or whose number depends on a licence. The provider report
(`Get-TestEnvironmentReport`) is the place to look at the rest.

Run the cycle on Windows PowerShell 5.1 as well as PowerShell 7 before claiming a provider works on
both. The encoding faults the module guards against are invisible on 7.
