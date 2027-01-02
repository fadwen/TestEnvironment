# The Okta provider

Part of [TestEnvironment](../../README.md).

An Integrator Free Plan org allows ten active users, so this provider seeds breadth rather than
volume: group rules, custom user types, network zones, sign-on and password policies, trusted
origins, event hooks and linked objects.

```powershell
# First run: trade an API token for an app that can act on its own
$token = Read-Host 'SSWS token' -AsSecureString
Connect-TestEnvironment -Provider Okta -OrgUrl https://trial-123456.okta.com -ApiToken $token
New-TestServiceApp

# Every run afterwards
Connect-TestEnvironment -Provider Okta -OrgUrl https://trial-123456.okta.com -ServiceApp
New-TestEnvironment
Get-TestEnvironmentReport
Test-TestEnvironment
```

| | Count |
|---|---|
| Users | 8 (of a 10-user ceiling, leaving room for a second admin), all Core: `-Tier` is accepted for consistency with the other providers |
| Groups / group rules | 17 / 3 |
| Apps | 8 across three sign-on modes, plus the service app |
| Custom attributes | 18 across 2 user types |
| Network zones / policies | 2 / 3 |
| Trusted origins / event hooks / linked objects | 2 / 2 / 1 |

### Teardown proves each object, and leaves what it cannot prove

Okta has no undo, and a real object can be named like a seeded one once somebody copies the naming
convention. So the prefix is never enough:

| Object | What proves it, besides its name |
|---|---|
| User | the `labSeedTag` attribute, or a login under the seed email domain |
| Group, policy, linked object | the seed marker at the end of the description |
| User type | the seed marker at the end of the description, or the exact display name and description a release before the marker wrote |
| App | the tag in its profile, or an address under the seed email domain |
| Event hook, trusted origin | the `example.com` address in the seed data |
| Network zone | the usage and exactly the documentation ranges in the seed data, and no proxies |
| Group rule | every group it fills is a seeded one; a rule whose groups are gone, its expression in the seed data |

The seed, the report, `Test-TestEnvironment` and the teardown use the same proof. An object with a
seeded name and not the proof is named in a warning and left alone, also under `-Force`. That covers
a hook, origin, zone, rule or app without the tag that somebody has since pointed at something real: a
zone with a real range added to it is no longer only test data. Only a group that was imported from an app
or a directory gets no warning, because the seed never makes one. The marker and the tag say who made an
object and nothing of what it holds. A group, a policy, a user type or an app that was changed and kept
them is still the seed's, and the teardown deletes it.

### Bootstrapping trades the API token for a service app

Paste an SSWS token once, let the module register an OAuth service app with only the `okta.*`
scopes it needs, and revoke the token. Every run afterwards authenticates as the app.

`okta.clients.manage` is deliberately withheld from the app, so rotating its key always needs a
token — keep one rather than revoking every time.
