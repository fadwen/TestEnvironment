# Changelog

All notable changes to this module are recorded here. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **Every pull request is scanned for credentials.** A job of `quality-gates.yml` runs gitleaks over
  every commit of every branch and tag and over the files of the checkout, so a release is scanned
  too. The scanner is pinned by its version and the hash of its archive, and no value it finds is
  written to the log. A finding that was read and is not a credential goes into `.gitleaksignore`,
  and every run says how much is left out. (#76)

- **`Remove-TestEnvironment` takes `-VaultPassword` on Authentik, FreeIPA, Okta and OneLogin.** It opens a
  SecretStore with a password of its own, so that `-RemoveCredentialFile`, or on OneLogin the
  removal of saved app secrets, can delete the secret as well as the record. Until now such a store
  had to be opened by hand with `Unlock-SecretStore` first. (#340)

- **`Test-TestEnvironment -Provider Okta` checks six more types.** User types, group rules, network
  zones, policies, trusted origins and event hooks are judged against the seed data, where only
  users, groups, memberships and applications were. `Repair-TestEnvironment` re-runs the step that
  owns a failed one, and always the attribute step, because a user type put back has an empty
  schema. (#269)

- **`Test-TestEnvironment -Provider Okta` checks the linked object definition and its links.** An org whose
  definition was deleted, was never created or lost its marker passed, and so did one whose users were no longer
  linked. Both are checks now, and `Repair-TestEnvironment` runs the linked object step for them. The links cost
  one read for each linked user, and `-SkipMembership` leaves them out. (#575)

- **`Test-TestEnvironment` checks the manager of each user on FreeIPA, Okta and Authentik.** A manager that was
  changed or removed after the seed went unnoticed there, while Active Directory, Entra and OneLogin were
  checked already. `Repair-TestEnvironment` runs the user step for it, which writes the manager again. The
  managers of preserved FreeIPA users are not judged. (#455)

- **`Test-TestEnvironment -Wait` verifies an Entra tenant right after its seed.** Entra can answer from a copy
  that does not have the last writes yet, so a pipeline that seeds and then verifies could stop for a tenant
  that was in order. With the switch a check that fails is read again for up to two minutes, as
  `Repair-TestEnvironment` does. Without it the command still reads once. The other providers read once
  either way. (#464)

- **`Repair-TestEnvironment` takes the password options of a seed.** `-AccountPassword` gives the users that
  a repair creates the password the lab uses, on AD, Okta, Authentik and FreeIPA. Until now they got a
  new one on AD and Okta, so the lab had two, and none on Authentik and FreeIPA, so they could not sign
  in. `-ExportPasswordFile` writes generated passwords to a file on AD and Okta, and `-UseSecretStore`,
  `-VaultName` and `-VaultPassword` keep those of the service accounts in the vault on AD. An option that
  the connected provider does not use is an error and nothing runs, and so is `-VaultName` or
  `-VaultPassword` without `-UseSecretStore`. The warning about a new password that is only in the result
  is left out when it is in a file, and there is one for the service accounts too. (#439)

- **`Test-TestEnvironment -Provider Entra` checks the directory extensions.** Each of the ten attributes
  has to exist, every seeded user, guest and group has to hold the values the seed gives all of them,
  and the first nine users the six that only they get. Until now a seed that lost four attributes, or
  wrote no value at all, passed. `Repair-TestEnvironment` re-runs the extension step for a failed
  one. (#429)

### Changed

- **Breaking: a script no longer ends by itself when a shared command fails.** `Connect-TestEnvironment`,
  `New-TestEnvironment`, `Remove-TestEnvironment` and the other nine end as a cmdlet does when there is no
  connection, the provider lacks the command, or a connection fails. A script without
  `$ErrorActionPreference = 'Stop'` goes on with its next line then. `-ErrorAction Stop` on the call does not
  change that, so set the preference at the top of a script. Each error has an id, which the help of the command
  lists. A connect that fails also drops the earlier connection to that provider, so that a script that goes on
  does not write to the old directory. (#80)

- **A second Authentik seed with `-AccountPassword` no longer resets the password of users that exist.**
  `New-AuthentikUser` set it on every user it touched, so one run with the option also let the users sign
  in that a seed without a password had left unable to. It now sets it only on the users it creates, as
  the AD, Okta and FreeIPA steps do. To change the password of a seeded user, reset it in Authentik. (#439)

- **Breaking: the seeded users of AD and Okta get a generated password.** `New-ADTestUser` used
  `Password123!` and `New-OktaUser` used `Okta-Lab-Passw0rd!2026` when they were given none, so anyone
  who had read the source could sign in as a seeded user. A run now generates one password for all the
  users that it creates, a different one each time. `-ExportPasswordFile` writes it as plain text to
  `TestAccountPW-<timestamp>.txt` in the current folder, restricted to the current user, and
  `-PassThru` returns it in `GeneratedPassword`; a run with neither warns that it was not kept. In an
  AD seed the passwords of the service accounts go to the same file. The password is kept also when a
  creation failed in a way that may have left the user there. `Repair-TestEnvironment` puts lost users
  back with a new password, returns it in its result and says so, unless it is given the password. A
  password of your own still goes in `-AccountPassword`, which `New-TestEnvironment` and
  `Repair-TestEnvironment` now take on AD as well as on Okta: a script that signs in with one of the old
  passwords has to pass it there. A user that exists keeps the password it has. (#83)

- **Breaking on Linux and macOS: a secret is saved only with `-UseSecretStore`.** A credential record is
  encrypted with DPAPI, which only Windows has, and elsewhere the secret was written unencrypted with a
  warning. `New-TestServiceApp` on every provider, `Connect-TestEnvironment -SaveSecret` on
  OneLogin and PingOne, and `-SaveAppSecret` on OneLogin now end with an error there before they create or
  change anything, unless `-UseSecretStore` is given. They do the same on Windows in a session where
  DPAPI does not work, which until now saved the secret unencrypted too. A record that an earlier version
  wrote is still read, with its warning. A FreeIPA connect that finds the service account's password
  expired and only an unencrypted record to save a new one in now fails and leaves the password as it
  was: connect with an administrator's `-Credential` and run
  `New-TestServiceApp -Force -UseSecretStore`. (#83)

  The private key of the Entra service app is one of these secrets. It goes to the certificate store,
  which .NET keeps on Linux as files that hold their keys unencrypted. A key that an earlier version put
  there could never be used to connect, because the module finds a certificate by its thumbprint on
  Windows only. A connect now says that, and names `New-TestServiceApp -Force -UseSecretStore`, which
  replaces the app and removes the old certificate with its key. The commands that
  `Connect-TestEnvironment -Provider Entra -Interactive` suggests carry the switch where it is
  required. (#427)

- **`New-TestServiceApp` on Entra removes the old certificate and its private key, on Windows too.** The
  key of an app that was replaced, or that was already gone from the tenant, stayed in the personal
  certificate store. It is now removed once the new record is written, and this cannot be undone. The
  question and `-WhatIf` name the certificate. To go on using an app that was deleted in the portal,
  answer No and restore the app there. (#427)

- **A replaced credential record no longer leaves its secret in the vault.** Each `New-TestServiceApp -Force
  -UseSecretStore` on Okta left the key of the app before, and on every provider a run with another
  `-VaultName`, or without `-UseSecretStore`, left the old token, password or client secret, which no
  record named any more. It is now removed once the new record is written, and a warning names it when
  that fails or its vault is no longer registered. A store with a password of its own needs
  `-VaultPassword` for it, also without `-UseSecretStore`. The question of `New-TestServiceApp` and `-WhatIf` say so on Okta, Authentik and FreeIPA as
  they did on Entra. (#442)

- **`New-TestServiceApp` on Entra names the vault key that it replaces.** The key of an app that is gone from
  the tenant, or that `-Force` replaces, was written over in its vault without a word, although an app
  deleted in the portal can be restored for 30 days and would need it. The question and `-WhatIf` now say
  so, also for another `-VaultName`, because every SecretStore vault of a user is one store. When the new
  key goes to the certificate store, the old key and the password that unwraps it stayed behind with no
  record that named them; they are now removed once the new record is written, and a warning names them
  when that fails. A store with a password of its own needs `-VaultPassword` for it. (#440)

- **The compiled help is built with PlatyPS 1.0.4 exactly.** `Build/Build-Help.ps1` accepted any version
  from 1.0.3 up and used the newest one installed, while CI installed 1.0.3. The script and the
  workflows now name one version, so a contributor has to install 1.0.4 before the help builds; a
  newer version can stay beside it. The compiled help does not change. (#426)
- **The path commands and `Where-Object` are called with named parameters throughout.** A contract
  test refuses a positional argument to `Join-Path`, `Split-Path` or `Where-Object` in the module, its
  scripts and its tests, and another in every documented example, apart from one script block given to
  `Where-Object`. An example in the help of `Get-TestEnvironmentProvider` changes with it. Nothing else
  a caller sees does. (#184)

- **The analyzer gate holds the module code to the layout rules.** `Tests/Invoke-ScriptAnalysis.ps1`,
  which CI runs, now also analyzes every file outside `Tests/` with `Tests/LayoutRules.psd1`:
  `PSPlaceOpenBrace`, `PSPlaceCloseBrace`, `PSUseConsistentIndentation` and
  `PSUseConsistentWhitespace`, with the settings the standards give. A misindented or misbraced line
  in the module code now fails the run. The test suites are left out until they are laid out too
  (#100). Fifty-four continued lines in 29 module files were reshaped to meet the indentation rule.
  (#78)
- **Everything the module prints goes to the information stream and can be silenced.** The seed and
  teardown progress, the summaries, the console reports and the bootstrap instructions were written
  with `Write-Host`, which a caller could not turn off. They are still shown by default, and now
  `-InformationAction SilentlyContinue` on the command silences them, while `-InformationVariable`
  or `6>&1` captures them. Only `-InformationAction` given to the module's own command is read; a
  `$InformationPreference` set in a script does not reach the module. A device-code sign-in has to
  show its code, so `Connect-TestEnvironment -Provider Entra -Interactive` given
  `-InformationAction SilentlyContinue` or `Ignore` fails with `DeviceCodeSignInSilenced` before
  any code is requested. (#109)

- **`-GlobalVault` writes a warning that it has no effect.** The Active Directory seed and teardown said
  that the switch registers the vault for all users of the computer. SecretStore has no such vault: the
  vault was always that of the current user, also in an elevated session. An existing call still
  works, and the switch will be removed in a later version. (#342)

- **The AD teardown keeps the vault registered when it could not remove every password from it.** It
  unregistered the vault all the same, so the next run found no vault and reported nothing, with the
  passwords still in the store. `VaultsRemoved` is then 0, and the error says that the vault stays and
  what to do: run again once the cause is put right, or, for a password that can no longer be
  decrypted, drop the registration with `Unregister-SecretVault` or empty the store with
  `-ResetSecretStore`. (#332)

- **`Remove-TestEnvironment -Keep ServiceAccounts` refuses `-ResetSecretStore` on Active Directory.** The
  reset deletes the passwords of the accounts that are kept. The command ends with an error before it
  removes anything. (#332)

- **The FreeIPA seed names the method in the error of a member it could not add.** The errors of the
  group, host group, host and user steps read as those of every other step: "Could not add to group
  'zz-test-all-staff': group_add_member on zz-test-all-staff: user ghost: no such entry". The five
  loops behind them now use the one helper that knows which answers are a repeat. A refused member
  manager reads the same way: "Could not add a member manager to group 'zz-test-contractors'". (#295)

- **`-ResetSecretStore` now resets a store that is locked.** `Remove-TestEnvironment
  -ResetSecretStore` refused a locked SecretStore with an error in `Errors`. It now empties and resets
  it, as it does an open one: every secret in the store is deleted, whoever stored it, also when this
  module does not know the password. A store that cannot be read is still refused with its error. (#322)

- **The shared commands declare and document the types they return.** `New-TestEnvironment`,
  `Remove-TestEnvironment`, `Get-TestEnvironmentReport`, `Get-TestAccessToken`, `Get-TestServiceApp`,
  `New-TestServiceApp`, `Disconnect-TestEnvironment` and `Update-TestContainment` had no `OutputType`,
  and their help named types such as `TestEnvironmentResult` that no object carries. Each now declares,
  and its help lists, the type every provider behind it returns, such as `EntraEnvironmentResult` or
  `OktaTeardownResult`, so `Get-Command -Name New-TestEnvironment | Select-Object -ExpandProperty
  OutputType` and `Get-Help` tell a script what it will receive. Nothing they return has changed. (#81)

- **`New-ADTestServiceAccount -PassThru` returns an `ADTestServiceAccountResult`.** It was declared as
  a hashtable, documented as a `PSObject`, and returned an unnamed `PSCustomObject`; the AD seed and
  teardown results behind `New-TestEnvironment` and `Remove-TestEnvironment` are now
  `ADEnvironmentResult` and `ADTeardownResult` in the same way. The properties are unchanged. (#81)

- **The Okta seed commands name the objects they return.** Under `-PassThru` the eleven `New-Okta*`
  step commands, from `New-OktaApp` to `New-OktaUserType`, return an `Okta<Noun>Result` whose entries
  are each an `Okta<Noun>`, where they returned an unnamed `PSCustomObject`; the properties are
  unchanged. A script that tests the type name, or a format file keyed on it, sees the new names. (#81)

- **The OneLogin commands name the objects they return.** Under `-PassThru` the twelve
  `New-OneLogin*` step commands, from `New-OneLoginApiAuthorization` to `New-OneLoginUser`, return a
  `OneLogin<Noun>Result`, `New-TestEnvironment -Provider OneLogin -PassThru` returns a
  `OneLoginEnvironmentResult` whose steps are each a `OneLoginEnvironmentStep`, and
  `Remove-TestEnvironment -Provider OneLogin -PassThru` a `OneLoginTeardownResult` whose `LeftAlone`
  entries are each a `OneLoginUnprovenObject`; `Get-OneLoginAppCredential` returns
  `OneLoginAppCredential` objects. Each returned an unnamed `PSCustomObject`; the properties are
  unchanged. A script that tests the type name, or a format file keyed on it, sees the new names.
  (#81)

- **The FreeIPA seed commands name the objects they return.** Under `-PassThru` the twenty
  `New-FreeIPA*` step commands, from `New-FreeIPAAutomemberRule` to `New-FreeIPAUser`, return a
  `FreeIPA<Noun>Result`, `New-TestEnvironment -Provider FreeIPA -PassThru` returns a
  `FreeIPAEnvironmentResult` and `Remove-TestEnvironment -Provider FreeIPA -PassThru` a
  `FreeIPATeardownResult`, where each returned an unnamed `PSCustomObject`; the properties are
  unchanged. A script that tests the type name, or a format file keyed on it, sees the new names. (#81)

- **The AD seed commands name the objects they return.** Under `-PassThru`, `New-ADTestOUStructure`,
  `New-ADTestUser`, `New-ADTestDevice`, `New-ADTestSecurityGroups`, `New-ADTestEdgeCase`,
  `New-ADTestDnsZone`, `New-ADTestGroupPolicy` and `New-ADTestPasswordPolicy` return an
  `ADTest<Noun>Result`, and `Get-ADTestPasswordFromVault -ListSecrets` returns `ADTestSecretInfo`
  objects, where each returned an unnamed `PSCustomObject`; the properties are unchanged. A script that
  tests the type name, or a format file keyed on it, sees the new names. (#81)

- **The Authentik seed commands name the objects they return.** Under `-PassThru` the thirteen
  `New-Authentik*` step commands, from `New-AuthentikApplication` to `New-AuthentikUser`, return an
  `Authentik<Noun>Result` whose entries are each an `Authentik<Noun>`, where they returned an unnamed
  `PSCustomObject`; the properties are unchanged. `New-TestEnvironment -Provider Authentik -PassThru`
  returns an `AuthentikEnvironmentResult` and `Remove-TestEnvironment -Provider Authentik -PassThru`
  an `AuthentikTeardownResult`. `Get-TestEnvironmentReport -Provider Authentik -PassThru` returns
  the `AuthentikEnvironmentReport` it already did, and each row of a section is now an
  `AuthentikReport<Noun>` named for its section, such as `AuthentikReportUser` or
  `AuthentikReportNotificationRule`; the JSON, CSV and HTML files are unchanged. A script that tests
  the type name, or a format file keyed on it, sees the new names. (#81)

- **The PingOne commands name the objects they return.** Under `-PassThru`,
  `New-PingOneProfileAttribute`, `New-PingOnePopulation`, `New-PingOneUser`, `New-PingOneGroup`,
  `New-PingOneResource` and `New-PingOneApplication` return a `PingOne<Noun>Result` whose entries are
  each a `PingOne<Noun>`, where they returned an unnamed `PSCustomObject`. With `-Provider PingOne`,
  `New-TestEnvironment -PassThru` returns a `PingOneEnvironmentResult` holding `PingOneEnvironmentStep`
  entries and a `PingOneEnvironmentSummary`, `Remove-TestEnvironment -PassThru` returns a
  `PingOneTeardownResult`, and the section rows of `Get-TestEnvironmentReport -PassThru` are
  `PingOneReportAttribute`, `PingOneReportPopulation`, `PingOneReportGroup`, `PingOneReportUser`,
  `PingOneReportResource` and `PingOneReportApplication`. A script that tests the type name, or a
  format file keyed on it, sees the new names. The properties are unchanged but for two: an
  application or group that a re-run found already present is listed with the same properties as one
  it created, so a reused `PingOneApplication` now has `Protocol` and a reused `PingOneGroup` has
  `Filter`, each read from PingOne. The six help pages list the properties of each entry. (#81)

- **`Remove-TestEnvironment -Provider Entra` asks once, naming the tenant.** It asked about each
  object it was about to delete, so an interactive teardown asked hundreds of questions and none
  of them said which tenant was about to be emptied, and an unattended run without `-Force` failed
  on a prompt nobody could answer. It now asks one question through the same rule as every other
  provider: `-Force` skips it, `-WhatIf` asks nothing, and a session that cannot answer is a
  refusal. A refusal deletes nothing, and under `-PassThru` the result says `Cancelled`. The
  question names the layers kept by `-Keep`, what cannot be restored, and what
  `-RemoveServiceApp` and `-PurgeRecycleBin` add. `-Confirm:$false` no longer runs an Entra
  teardown unattended, because it does not answer the question: a script or scheduled task that
  relied on it now deletes nothing and says `Teardown cancelled.`, and has to pass `-Force`
  instead. (#209)

- **Seven Entra commands write each object under `-PassThru` as they make it.**
  `New-EntraAdministrativeUnit`, `New-EntraAuthenticationStrength`,
  `New-EntraConditionalAccessPolicy`, `New-EntraDirectoryRole`, `New-EntraNamedLocation`,
  `New-EntraRoleEligibility` and `Set-EntraLicense` held every object until the end and returned
  them as one list. The objects and their order are unchanged, but a caller that stops the
  pipeline early, such as `New-EntraNamedLocation -PassThru | Select-Object -First 1`, now stops
  the command there too, so the objects after the first are not created, as with any cmdlet
  that writes to the pipeline as it goes. `New-TestEnvironment` reads every object and is not
  affected. Commands with work left after their loop, such as `New-EntraGuestUser`'s group joins
  and placement, still return their objects at the end (#81).

- **`Remove-TestEnvironment -Provider AD` asks one question, as the other teardowns that ask one do.** It
  asked the operator to type `CONFIRM` at a `Read-Host` prompt; it now asks once through the
  standard confirmation prompt, answered yes or no, as the Okta, Authentik, FreeIPA, PingOne and
  OneLogin teardowns do. A session that cannot answer, such as a scheduled task, is taken as a
  refusal, so an unattended teardown still needs `-Force`, and `-WhatIf` still asks nothing. A
  contract test refuses `Read-Host` and `Get-Credential` anywhere in the module (#82).

- **A mandatory text parameter is checked by its binding alone.** 104 mandatory `[string]`
  parameters also carried `[ValidateNotNullOrEmpty()]`, which repeats what mandatory binding
  already refuses. It is removed from them; `$null` and an empty string are still refused, and the
  binding error now says the argument "is an empty string" where it said "is null or empty".
  Optional parameters keep the attribute, and a contract test refuses it on a mandatory
  `[string]` (#82).

- **`-Credential` takes a user name on `Connect-TestEnvironment` for AD and FreeIPA.** The
  parameter carries `[Credential()]`, as the built-in cmdlets' does, so
  `-Credential 'LAB\admin'` asks for the password instead of failing to bind. A credential object
  or no credential binds as before. Inside the AD provider two flags that defaulted to `$true`
  are now switches that turn the behaviour off, `-NoDefaultPassword` and `-SkipInstall`; the help
  of the vault step no longer claims that turning off the default password prompts for one, which
  it never did. A contract test refuses a `[bool]` parameter and a credential parameter without
  the attribute (#82).

- **The seed generators run under strict mode.** The five `Tools/New-*TestSeedData.ps1` scripts,
  the RSAT stub generator and the live-cycle check now set `Set-StrictMode -Version Latest` beside
  `$ErrorActionPreference = 'Stop'`, so an unset variable or a property a row does not have stops
  the script instead of writing an empty value into the seed data. The data they write is
  unchanged, and a contract test holds every script that is run directly to both lines (#79).
- **The PingOne client secret is kept in the shared credential record.** `Connect-TestEnvironment
  -Provider PingOne -SaveSecret` wrote a file of its own, `<environment>.pingone.secret`, holding
  only the protected secret. It now writes `<environment>.pingone.json` through the writer every
  other provider uses, so the record names the environment and the client it belongs to, and the
  connect refuses a stored secret that was saved for another client id. `-UseSecretStore` keeps the
  secret in a SecretStore vault and leaves only a pointer in the record, and `-VaultPassword`
  opens that vault unattended. A `.pingone.secret` file saved by an earlier version is still read
  when no record exists, with a warning that says how to replace it. Saving again writes the
  record and removes that file, which was not restricted to the current user and off Windows
  held the secret only encoded (#170).
- **The AD seed stores each password through the one vault writer.** `New-ADTestServiceAccount
  -UseSecretStore` called `Set-Secret` itself while every other provider went through
  `Set-TestVaultSecret`. It now uses that writer, which takes the metadata the AD entries carry
  (#170).
- **The AD seed writes the service account passwords to a file only when asked.**
  `New-TestEnvironment`, with AD the connected provider, and `New-ADTestServiceAccount` wrote
  every generated password as plain text to `ServiceAccountPW-<timestamp>.txt` in the current folder by default, and again
  when a vault under `-UseSecretStore` refused them. Both now take `-ExportPasswordFile`, and
  without it nothing is written to disk: the passwords go to the vault under `-UseSecretStore`,
  and otherwise exist only in the result that `-PassThru` returns, which a warning says. A vault
  that refuses the passwords is reported and no longer replaced by a file. To keep the old
  behaviour, add `-ExportPasswordFile`. The switch has to be on the run that creates the
  accounts: a later run skips the accounts that exist and generates no password, so adding the
  switch then writes nothing. When a seed ran without it and the result was not kept, remove
  the seed with `Remove-TestEnvironment` and seed again with `-ExportPasswordFile` or
  `-UseSecretStore`, or reset the passwords of the accounts; the warning says the same. Only
  the accounts that were created have a password to keep: an account skipped for a missing OU,
  or one whose creation failed, used to be listed in the vault, the file and the result as
  well. The file is now restricted to the current user alone,
  before a password is written to it, and is not written when that fails; it used to grant the
  Administrators group as well. A seed through `New-TestEnvironment` also wrote the file twice,
  once from the service account step and once from the orchestrator; it is written once. (#83)
- **`New-ADTestServiceAccount -PassThru` returns each generated password as a `SecureString`.**
  The `Password` of every entry in the result's `PasswordData` was text. To read one password
  from the result, use
  `[pscredential]::new('x', $entry.Password).GetNetworkCredential().Password`. (#83)
- The README's Gallery downloads badge sums the per-version download counts instead of reading
  the Gallery's total, which is broken (PowerShell/PowerShellGallery#347 and #350: it reads 0 for
  this module). `.github/workflows/gallery-downloads.yml` calls the reusable workflow in
  fadwen/IntuneScriptLab daily and publishes the figure to a `badges` branch when it changes.
- **PowerShell 7.6 is the PowerShell 7 the module recommends**, in place of 7.4, which left
  support with 7.5 on 10 November 2026. `Get-TestEnvironmentRuntime` reports `Preferred` from 7.6
  and its recommendation names 7.6; an older PowerShell 7 still works and is told so. The build
  scripts under `Build/` require 7.6. Windows PowerShell 5.1 is supported as before. (#74)
- **The edition and the platform are read in one place again.** Six functions tested
  `$PSVersionTable` or `$IsWindows` for themselves, one by the major version alone; they now read
  `Get-TestRuntime`, and a contract test fails on such a read anywhere else. (#74)
- **A missing SecretManagement module is installed with `Install-PSResource` where the host has
  it**, and with `Install-Module` where it does not, through one function,
  `Install-TestRequiredModule`. (#74)
- **No request follows a redirect, and a paging link is followed only on the origin that was
  asked.** A 3xx from any REST provider now ends the call with an error that says so, where it
  used to be followed without the authorization header and fail later as something else; the
  FreeIPA client stops following redirects with the session cookie. The Okta, Entra and PingOne
  request functions refuse a next-page link whose scheme, host or port differs from the request's,
  before the token is sent to it. (#75)
- **One script runs the unit suite, for a developer and for CI.** `Tests/Invoke-UnitTest.ps1`
  shuffles every run, fails unless Pester's result is `Passed` and a test ran, and with `-Coverage`
  measures the shipped code and fails below a floor of 80 percent of commands, the figure TST-40
  asks for. Both test jobs call it, Pester is pinned to 6.3.0, which compares collections in order, and
  PSScriptAnalyzer to 1.25.0 in every job, and a pull request now rehearses the release with
  `./Build/Publish-Module.ps1 -WhatIf`. (#76)
- **CI runs the unit suite on Linux as well.** The module refuses to save a secret there that it cannot
  encrypt, and restricts its files with `chmod`; until now a test on Windows could only pretend to be
  there. On Linux the suite now also sees the real refusal, and saves a secret in a real SecretStore
  vault. (#436)
- **The seed files in the package have CRLF line endings.** The generators write them so, but the
  release was built from a checkout that had LF, and a file regenerated from the installed module
  then differed in every line. `.gitattributes` now fixes them for every checkout. `Import-Csv` reads
  both alike, so a seed is the same. (#436)
- **The unit run has a time budget.** `Tests/Invoke-UnitTest.ps1` warns when the tests take longer
  than 0.18 seconds for each test that ran on PowerShell 7 or 0.20 on Windows PowerShell, the
  slowest of 585 runs measured on CI, and fails a quarter over that. The budget grows with the suite: a
  fixed 300 and 500 seconds failed runs in which every test passed once the suite had grown from
  3,800 to 4,200 tests. A run of part of the suite, by `-Path` or `-TagFilter`, has no budget
  unless one is passed. The time on a runner varies by more than two to one with
  the runner a job lands on, and the budget is about the slowest run, so it catches a change that
  makes the suite much slower rather than every slowdown. A run that fails the budget or the
  coverage floor reports every figure it measured before it fails. `-DurationBudget` sets another
  budget, and 0 turns the check off. (#76, #172, #246)
- **The unit run fails on an error record that a test let through.** Seven test files printed the
  errors they provoke on purpose, so a run that passed showed error lines that read as failures and
  could hide a real one. They now capture those errors and assert them, and
  `Tests/Invoke-UnitTest.ps1` fails a run in which an error record reaches the console, as it
  already did for a warning, printing each one with the test file and line that wrote it. (#399)
- **The unit run cannot reach the credential folder in a real profile.** `Tests/Invoke-UnitTest.ps1`
  runs the tests in a new process whose profile is an empty folder of their own and fails the run
  when anything was written there, so neither a suite that forgets to stub the credential folder nor
  a runspace, job or process it starts can read or create `~/.testenvironment` on the computer that
  runs it. With `-PassThru` the script now returns a deserialized copy of the Pester result. (#403)
- **Unit runs side by side no longer wait for each other.** PowerShell 7 makes a telemetry ID in the
  empty profile that the runner gives its process, under a mutex that every process of the user
  shares, so one stuck run kept every later one from starting. `Tests/Invoke-UnitTest.ps1` turns
  telemetry off for that process. (#417) They no longer share anything else either. Pester's
  `TestRegistry:` drive is off for the whole suite, because all runs made its keys under the one key
  `HKCU:\Software\Pester`, where runs side by side on Windows PowerShell could fail a whole file with
  "No more data is available". Each `-Coverage` run writes a report with a name of its own and removes
  it when the run ends, so `TestEnvironment-coverage.xml` is no longer left in the temporary folder.
  (#428)
- **The unit run fails when a test leaves module state behind.** After the tests,
  `Tests/Invoke-UnitTest.ps1` compares the variables the loaded module keeps with those of a fresh
  import, by content, and fails the run on any that a test added, changed or removed and did not put
  back, naming each. The contract suite makes the same comparison before its forced import, so a
  leftover is found whatever the order of the run. (#386)
- **The analyzer step tells a finding from the analyzer failing.** PSScriptAnalyzer once ended a
  CI run with an error of its own and no finding. `Tests/Invoke-ScriptAnalysis.ps1`, which the
  workflow now calls, runs the analyzer again when that happens, three times at most, and never
  for a finding; its failure says which of the two it was. A run that needed a second attempt
  passes with a warning annotation on the run. The script imports PSScriptAnalyzer at the version
  the workflow installs, so a local run uses the same rules, and it also fails on a file that
  does not parse, which the step's `-Severity Error, Warning` let through. The tests run when the
  analyzer step fails, so a red analyzer step no longer hides whether the tests pass. (#161)
- **Every command's synopsis fits on one line of `Get-Help`.** Forty-five exported commands had a
  synopsis longer than 80 characters, which wrapped under the command's name; each is shorter now,
  and the detail it carried is in the description, where it already was. The module page listed
  `New-AuthentikApplication` with a synopsis the command no longer had. A contract test holds
  every function's synopsis to one line of 80 characters, and each export's command page and
  module page entry to the same text as its source. (#85)
- **A step builds the lists of its result in lists, not in arrays grown with `+=`.** The `Errors`
  and `Warnings` of a seed step, the `Removed` and `Errors` a teardown keeps for each type of
  object, and the other collections a result carries, such as the `Created`, `Skipped` and
  `Failed` of `New-ADTestOUStructure`, were arrays grown with `+=`, which copies the whole array
  for every entry: once for each object a teardown removed. A step now adds to a list in place
  and turns each list into an array where it returns the result, so a `-PassThru` result still
  holds arrays, as every other result in the module does. The arrays are now `string[]` where the
  entries are strings; they were `object[]`. A contract test now finds `+=` on a property that
  any file in the module gives an array or a list, inside a loop or not, as it already did in a
  loop for a variable and a hashtable entry. (#147)

### Fixed

- **A seed step no longer says that an object does not exist when it is there and not the seed's.** A group,
  an application, a user or a host that has the seed's name and has lost the tag or the marker is not one
  that a step may use. Eleven messages of the Authentik steps and two of the FreeIPA steps called it missing,
  which sent a person to create it again. They now say that it does not exist, or is not one the seed may
  use. The Conditional Access, role eligibility and containment steps of Entra say so of an application and
  of an administrative unit, and the password policy step of AD says under which unit it looked for the
  group. (#588)
- **Five more messages end a quoted error with one period.** A refused token request of OneLogin and PingOne, a
  refused eligibility of Entra, a password that Authentik refused, and the bootstrap advice after a listing that
  Graph refused put a period after an error that had one. (#585)

- **`New-ADTestSecurityGroups -WhatIf` names each nesting and membership, as its help says.** It named the groups
  alone, and `-Confirm` asked about nothing else either. Each missing nesting is a question now, and so are the
  members that a group lacks, once for each group; in a domain without a seed the preview names the rule that
  decides them. A group whose creation was declined is no longer reported as missing. (#589)

- **`New-ADTestPasswordPolicy` asks about the change that it makes.** It asked to create a policy that was there
  and that it then set back to the data, under `-Confirm` and in a preview. It looks the policy up first now and
  asks to create or to update it, a preview names a policy of that name that is not the seed's, and a refused
  update is an error of its own, `ADTestPasswordPolicyNotUpdated`. (#577)

- **`Get-Help` shows the paragraphs of 22 help pages in one piece.** A sentence started on a line of its own, or
  broke off after a word or two, in the middle of a description, a note or the text of a parameter. Two
  parameters of `New-OneLoginApp` were described twice. (#586)

- **A preview of the AD seed names every object it would create.** `New-TestEnvironment -WhatIf` with Active
  Directory connected named the eight steps and nothing in them. It runs each step as a preview now, as the
  other providers do, and lists the units, users, devices, accounts, groups, policies, zones and records. Under
  `-Confirm` the seed still asks about each step, and a No leaves the step out. (#573)

- **A preview of the DNS zones, the edge cases and the deny-logon policy says what would be made.**
  `New-ADTestDnsZone` names each missing record as well as the zones, and under `-Confirm` it asks about a
  zone only when it has to be created. `New-ADTestEdgeCase` names each edge case, and with `-PassThru` a run
  that makes nothing returns a result. `New-ADTestGroupPolicy` no longer warns in a preview of a domain
  without a seed, and neither previews nor asks about a link that is there. (#573)

- **The last line of a preview no longer says that the test environment is complete.** The seeds of Active
  Directory, Authentik, FreeIPA and Okta end a preview with a line that says nothing was created. (#573)

- **`New-ADTestUser` and `New-ADTestDevice` ask before they create an account.** Both offered `-Confirm` and
  created every user or computer without a question, and `-WhatIf` gave a count that read as if they had been
  created, with no name. They read now which accounts exist, ask about each of the others, and name each one in a
  preview, whose count stays 0. When they cannot read which ones exist they end before they change anything.
  (#572)

- **A seed of Active Directory with `-Confirm` asks once about each step.** `New-TestEnvironment` asked about a
  step there and then about each unit, service account, group, policy and zone in it. On Okta, Authentik and
  FreeIPA the one question about a step covered it already. A component command run by itself still asks about
  each object. (#572)

- **A preview of the AD users and devices no longer prints the code of its background jobs.** It wrote the source
  of a job to the console once for each batch, more than 8,000 lines for a whole seed, and left the jobs in the
  session. (#562)

- **The Okta seed says that a group is there when it is, and cannot be proved.** A group rule, a policy or an app
  that needs a group whose description somebody edited reported that the group does not exist and, for the rule,
  to run `New-OktaGroup`, which refuses the name. The three say now under which name it is there, that it is not
  proved to be the seed's, and how to put that right without losing the group. A policy rule says the same of its
  network zone. (#574)

- **A later run of `New-OktaPolicy` gives a rule the network zone that it was made without.** The rule that lets
  administrators in from the corporate ranges alone is made for ANYWHERE when the zone is missing. It stayed that
  way once the zone was there, and the run reported nothing. The run now updates the rule, and says so for as long
  as the zone is missing. `New-OktaPolicy -PassThru` counts it in `RulesUpdated`. (#574)

- **Three error messages that quote another error have one period after it.** They took the periods off by hand,
  which stops at a line break or a space, so an error from the operating system could still give two. They are the
  ones of a unit that Active Directory refused, and of an Authentik application and notification rule that
  could not be made after the object behind it was. (#570)

- **`Get-Help` shows the lists in 16 help pages in one piece.** A sentence in the middle of a list item, or the
  text after the number of a numbered one, started on a line of its own without an indent, so the item broke off
  there and the rest read as a new paragraph. (#571)

- **The Okta teardown, report and verification warn about a group or an app they cannot prove.** One that has a
  seeded name and not the proof, such as a group whose description somebody edited, was left in the org without a
  word, while the other types got a warning. It is still left alone, and named now. A group imported from an app or
  a directory gets no warning. The report names an unproved linked object as well, as the teardown did. (#561)

- **Okta errors name a refused deactivation.** Okta changes a group rule, and deletes an app, a rule, a zone, an
  origin or a hook, only when it is inactive. When the deactivation was refused, `New-OktaGroupRule`,
  `New-OktaServiceApp -Force` and the teardown reported only the request after it, which says that the object is
  active and not why. The error names both now. When the deactivation worked and the deletion was refused, it says
  that the object is inactive now, which for the service app means that its key gets no token. An object that is
  inactive already gets no deactivation. (#551)

- **The Okta seed has an app that one person reaches both directly and through a group.** `Payroll Portal` and the
  help of `New-OktaApp` said so, but its direct user was not in its group, so a report that merges the two scopes
  passed. The direct user is now `praghunathan`, who is in the finance group. In an org that is seeded already, the
  next seed adds that assignment and leaves the one of `awhitfield`. (#559)

- **`New-ADTestDevice -WhatIf` no longer calls every device a failure in a domain without a seed.** A preview there
  said that all 688 had failed, because their OUs do not exist yet. It counts them as devices that would be created
  now, as the preview of the users does, and names them with `-Verbose`. A seed that finds the OU of a device
  missing names the OU and the device in a warning and in `Errors`. `New-ADTestEdgeCase -WhatIf` no longer ends
  with an error there. (#560)

- **A step of Okta goes on past a refused object under `-ErrorAction Stop`.** Each of the commands, such as
  `New-OktaGroup` and `New-OktaApp`, ended at the first object that Okta refused and returned no result, so the
  objects after it were not made, also in a seed. Only `New-OktaUser` went on. Each now does the rest of its
  work, writes its result and then one error for each failure, with an id that the help of the command explains.
  Under `Continue` the errors therefore come after the result, and no longer while the step runs. (#80)

- **An Okta step no longer says that an object which exists was not created.** An object that was made and then
  refused something, such as a member, an assignment or its rule, was reported as not created and was missing
  from the result. It is in the result now, the other members and assignments are still sent, and the error has
  an id of its own that says what is missing. `Active` of a group rule that could not be activated is no longer
  `True`. (#80)

- **`New-OktaGroup` and `New-OktaApp` leave a group or an app of somebody else alone.** A group that only had the
  name of a seeded one was updated with the description of the seed, which `Remove-TestEnvironment` takes for
  proof, so the next teardown deleted it. An app with the label of a seeded one got the seed's groups and users.
  Each is now an error, as it was already for a policy, zone, origin, hook, rule or user type. (#80)

- **A step of FreeIPA goes on past a refused object under `-ErrorAction Stop`.** Each of the 20 commands, such as
  `New-FreeIPAUser`, ended at the first object that the realm refused and returned no result, so the objects
  after it were not made, also in a seed. Each now does the rest of its work, writes its result and then one
  error for each failure, with an id that the help of the command explains. Under `Continue` the errors
  therefore come after the result, and no longer while the step runs. (#80)

- **A FreeIPA step no longer says "Failed to create" of an object that exists.** An object that was made and
  then refused something, such as its members, was reported as not created and was missing from the result. It
  is in the result now, and the error says what it lacks and has an id of its own. A refused update is "Failed
  to update". An HBAC, sudo, CA ACL, SELinux or certificate mapping rule that could not be disabled no longer
  has `Enabled` as `False` in the result, and a certificate that was issued and could not be revoked is in the
  result, as a valid one with its serial number. (#80)

- **A second run of `New-FreeIPAUser` and `New-FreeIPAHost` completes what the first could not.** The certificate
  mapping data of a user and the reverse record of a host were sent for a new one alone, so what the realm had
  once refused stayed missing. (#80)

- **The result of a seed step names the memberships an object has, not the ones in the data.** With
  `-SkipGroups`, or when a group did not exist or refused the member, the results of `New-AuthentikUser`,
  `New-AuthentikGroup`, `New-FreeIPAUser`, `New-FreeIPAGroup`, `New-FreeIPAHost`, `New-FreeIPAHostgroup` and
  `New-OktaPolicy` still listed the groups or parents of the data. The same went for the assignments of
  `New-EntraApplication`, the owner of `New-EntraDevice` and the address of a FreeIPA host that got none. The
  users in the result of `New-OktaUser` no longer have `Groups`, because that command places nobody in a
  group: `New-OktaGroup` returns the members of each group. The other way round, `New-OktaApp` left a direct
  user who was already assigned out of `DirectUsers`, and names them now. The address of a FreeIPA host that
  exists is now the one in its DNS record, and no longer the one in the data. (#550)

- **`New-OktaApp` assigns a direct user who has the app only through a group.** A run that found the app skipped
  such a user as one who was already assigned, so the direct assignment in the data was never made. (#550)

- **`New-AuthentikUser -SkipGroups` leaves the groups of a user who exists alone.** It sent an empty list of
  groups with the update, which took the user out of every group. (#550)

- **`Test-TestEnvironment` checks the principal names and the constrained delegation of the AD service
  accounts.** A domain can refuse the delegation of an account that it accepts, and version 1.0.0 created the
  accounts without principal names, which no later run added. Such an account passed verification. The new
  checks `Service account principal names` and `Service account delegations` name what is missing, and
  `Repair-TestEnvironment` sets it. `New-ADTestServiceAccount` now gives an existing seeded account the
  principal names it lacks, and `PrincipalNamesUpdated` in the result counts those accounts. A name or a target
  that somebody added is kept and not reported. (#549)

- **`New-ADTestUser` no longer puts users into the domain's `CN=Users` container.** When the organizational
  unit of a department did not exist, its users were created there, and nothing said so. No later step found
  them, so they had no group and managed nobody, and `Remove-TestEnvironment` only warned about them and left
  them behind. Such a user is now skipped, as a group or service account without a unit is, and `Errors` and a
  warning name the user and the unit. A user that an earlier version left in `CN=Users` has `ZZ-TEST-seed` in
  `adminDescription`; delete it by hand, or the command skips that user as one that exists. (#540)

- **The help of `New-AuthentikInvitation` says which flow can redeem an invitation.** It said that the
  reusable invitation is tied to the flow that only refuses, and a paragraph later that no invitation is tied
  to a flow. The first is so. The help now also says what the command does when that flow does not exist.
  (#547)

- **A step of Authentik goes on past a refused object under `-ErrorAction Stop`.** Each of the 13 commands,
  such as `New-AuthentikUser`, ended at the first object that Authentik refused and returned no result, so the
  objects after it were not made, also in a seed. Each now does the rest of its work, writes its result and
  then one error for each failure, with an id that the help of the command explains. Under `Continue` the
  errors therefore come after the result, and no longer while the step runs. (#80)

- **An Authentik step no longer says "Failed to create" of an object that exists.** A role, flow, policy or
  scope mapping that was made and then refused its permissions, groups, stages, binding or provider was
  reported as not created and was missing from the result. It is in the result now, the error says what it
  lacks and has an id of its own, such as `AuthentikRoleGroupNotAssigned`, and what comes after the refused
  request is still tried. A refused update is "Failed to update", and an application or a notification rule
  that failed names the provider or transport that was made for it. `New-AuthentikFlow` said that a stage
  whose update was refused does not exist and made a new flow without it; it now binds the stage as it is.
  `New-AuthentikScopeMapping` took a provider that could not be read for one that is not OAuth2; that is an
  error of its own now. (#548)

- **`New-ADTestOUStructure` tries every unit under `-ErrorAction Stop`.** It ended at the first unit it could
  not create and returned no result, so the units after it were missing and the later steps of the seed ran
  without them. It now writes its result and then one error for each unit that failed. The units inside one
  that could not be created are not tried, and its message says so, where each was reported as a failure of its
  own. A unit that could not be looked up is reported as that, and the units in it are tried, because it may
  exist. The units inside one that was declined under `-Confirm` are no longer tried. A missing `ADUsers.csv`
  ends the command before a unit is made, where every department unit was left out without an error. (#80)

- **`New-EntraConditionalAccessPolicy` and `New-EntraRoleEligibility` refuse a row whose references do not
  exist.** A policy lost a missing group, user or location with a warning and was created without it, and one
  that needed an authentication strength the tenant did not have got a plain MFA grant. Such a policy meant
  something else than its row, and no later run corrected it, because an existing policy is reused as it is.
  It is now not created, with one error that names everything that is missing, and the next run creates it.
  An eligibility without its role, principal or unit was skipped with a warning, and is an error now too. A
  preview with `-WhatIf` of a tenant that is not seeded yet warns and says what it would create, where it
  wrote an error for every policy. A session control with a value that cannot be used costs its policy, where it
  ended the step. (#530)

- **`Update-TestContainment` reports a missing administrative unit as an error on Entra.** Seeded objects without
  their unit were a warning, so `New-TestEnvironment` called the `Containment` step successful. With
  `-Skip AdministrativeUnits` on a tenant that has no units, skip `Containment` as well. Where the tenant has
  Entra ID P2 or Governance, the one eligibility scoped to a unit is refused too, unless `RoleEligibilities` is
  skipped. (#530)

- **An Entra object that lacks something the data names is an error.** A member of a group, an assignee of an
  application, a group of a guest, an owner of a device, and the group or user that gets a licence, was passed
  over with a warning when it did not exist, so `New-TestEnvironment` called the step successful. The object is
  made as before, and the step writes an error after its result. Under `-WhatIf` it stays a warning, because a
  preview has seeded nothing. `New-EntraGroup -GroupKey` and `-Tier` now nest a group that was not selected
  when it exists from an earlier run, and say nothing about one that does not. `-Skip Groups` or `-Skip Users`
  on a tenant that has none of them therefore ends with errors of the steps that name them. (#530)

- **`New-EntraApplication` completes an application that exists.** It reused one and left out its assignments, so
  one that was refused, or whose user was missing, was never made by a later run. A run now adds the service
  principal and the assignments that an existing application lacks. (#530)

- **The Active Directory steps for groups and service accounts report a row they could not make.** A missing
  organizational unit, and a constrained delegation the domain refused, were a warning alone, so
  `New-TestEnvironment` called the step successful. They are now in `Errors`. A lookup of a group, an account,
  an owner, a unit or a DNS zone that failed was read as "not there"; it is now a failure of its row, which is
  not created, so that the next run makes it whole. An owner or manager who is not seeded, as after
  `-Tier Core`, is still no error: one warning counts the objects, and the new property `OwnersNotFound` names
  them. `New-OneLoginUser` has a manager who was selected and could not be created in `Errors`; the users whose
  manager was left out by `-Tier` or `-Username` are in the new property `ManagersNotFound`. (#530)

- **`New-ADTestServiceAccount` no longer deletes a complete account after a failed lookup.** When it could not
  read whether an account exists, or the directory refused the creation because it does, the cleanup of a
  half-created account found the one of an earlier seed and removed it, although a vault or a file still held
  its password. It now cleans up only what the run itself tried to create. (#530)

- **`New-ADTestServiceAccount` sets a constrained delegation that an earlier run could not.** The account was kept
  when the domain refused its delegation, and the next run skipped it as one that exists, without an error, so
  the delegation was never set. A run now adds what an existing seeded account lacks and leaves what it has,
  and `DelegationsUpdated` in the result counts those accounts. (#530)

- **`New-AuthentikInvitation` and `New-AuthentikPolicy` say what is left once Authentik has answered.** The
  invitation step said "Created for any flow" of a missing flow before it sent the request, also when the
  invitation was refused, and when it existed and kept the flow it had. A refused invitation now has one entry
  in `Errors`, the refusal, and `Flow` in the result shows a flow that was kept. The policy step said "Created
  unbound" of a policy that can be bound already, and "Failed to create policy" of one that was made and whose
  binding was refused; such a policy is now in the result, with an error about the binding. A refused update is
  "Failed to update" in both. (#539)

- **A seed of Entra no longer reuses an object that was deleted a moment ago.** Entra goes on listing an object
  for some seconds after it was deleted, and a user sometimes for minutes. A `New-TestEnvironment` soon after a
  teardown took such an object for one to reuse and ended without an error, and only a verification showed that
  it was missing. A deleted administrative unit left everything after it without a container. A seed now leaves
  out what a teardown of the same session deleted. For what another session deleted it asks the recycle bin,
  and then asks for the listed objects by id. (#507)

- **The seeded policy that asks for phishing-resistant sign-in uses the seeded authentication strength.**
  `New-EntraConditionalAccessPolicy` looked for that strength under a name it does not have, so the policy always
  got the built-in one of Entra, which nobody can edit. The built-in one is still used when the seeded strength
  is not there. A policy that exists is not changed. (#507)

- **`New-TestEnvironment` on Authentik, FreeIPA and Okta runs every step under `-ErrorAction Stop` and gives
  its result.** The first failed step ended the command, so the steps after it did not run and nothing said
  what the ones before had made. As on the other providers, the errors are now written after the result, and
  `Repair-TestEnvironment` has that result in `SeedResult`. A step of FreeIPA or Okta itself still ends at the
  first object that it cannot create under `Stop`. An error now starts with the name that `-Skip` takes, `Step
  Users:`, and no longer with the title of the step. Under `Continue` it comes after the result and no longer
  after the step, and a warning says at once when a step ended. `Operations.<Step>.Results` of a step that
  ended without a result holds that same text, `Step Hostgroups failed: <the error>`, where it held the bare
  error. On Okta, a failed step under `-PassThru` no longer brings the warning that the generated password was
  not kept, because the result that holds it is written first. A variable assigned from the call does not
  receive that result under Stop: use `-OutVariable` or `-ExportPasswordFile`. (#80)

- **`Test-TestEnvironment` on Active Directory, Entra and Okta no longer calls missing what it could not
  read.** One group whose members could not be read put every one of them in `Missing`, and
  `Repair-TestEnvironment` then ran a step for something that may have been in order. The same held for the
  records of a DNS zone. They are left out now: the check fails for what the other reads show to be missing,
  and is Unread when they show nothing. What belongs in a group or a zone that the directory answers is not
  there still counts as missing, so `-Wait` reads it again. PingOne makes the same difference now, for the
  groups of a person and the parents of a group. (#514)

- **`Test-TestEnvironment` checks which host manages a host on FreeIPA.** The seed lets one host be managed by
  another, so that it may fetch its keytab, and a link that was lost, or that the seed could not write, was
  not reported. `Repair-TestEnvironment` runs the hosts step for it. (#516)

- **Four more Entra steps go on past an object that the tenant refuses under `-ErrorAction Stop`.** Those for
  administrative units, named locations, directory roles and authentication strengths ended at the first one,
  and the objects after it were not made. They now write their errors after the result, as the other Entra steps
  do. An error has an ID of its own, such as `EntraRoleNotCreated`. A row that cannot be sent, such as a strength
  whose name is too long, was reported without ending the command even under `Stop`, and now ends it once the
  others are made. (#80)

- **`Test-TestEnvironment` on Entra no longer counts an object that was deleted.** Entra goes on listing one, a user
  sometimes for minutes, so a verification in that time passed for people who were gone, and
  `Repair-TestEnvironment` had nothing to repair. The listed objects are now checked as the seed checks them, and
  `Get-TestEnvironmentReport` and `Compare-TestEnvironment` do the same. A membership counts only when its member
  is one of the objects that were found: the members of a group can still name a deleted user whose login a new
  one has. (#528)

- **`-PurgeRecycleBin` purges the service principals of Entra too, and the teardown says what stays.** The switch
  left the service principals of the seeded applications in the recycle bin for thirty days. Graph cannot purge an
  administrative unit, so the four of a seed do stay there, and named locations and Conditional Access policies
  stay in the recycle bin that Entra has for them. None of these keeps a name reserved. The question before the
  teardown, the help and the README called the last two not soft-deleted, and now name what is purged and what is
  not. (#520)

- **A FreeIPA host that was deleted without its DNS records can be put back.** `ipa host-del` leaves the records
  unless it is given `--updatedns`, and FreeIPA refuses a new host while a record holds its address. The hosts
  step, and `Repair-TestEnvironment` with it, failed every time until the lab was torn down. It now reads the
  records in the zones of the seed first and sends only what is missing. A record that gives the host another
  address, or its address another name, still keeps the host from being created, and the error names it. (#519)

- **The hosts step on FreeIPA writes no address into a zone that is not the seed's.** A zone of the seed's name
  with another contact was refused by the DNS step and left alone, and the hosts step then wrote its records into
  it. The hosts are created without addresses there, with a warning. When the reverse zone is the one that is
  somebody else's or is missing, the hosts keep their addresses and get no reverse record. FreeIPA would have
  written it into any zone of the realm that covers the address. (#519)

- **The report and the teardown work on a FreeIPA realm that was installed without DNS.** Such a realm refuses the
  search for zones. The report ended with that error, the teardown counted it as a failure of its own, and
  `Test-TestEnvironment` could not count the zones. The answer now means that there are no zones. (#538)

- **The FreeIPA and Authentik seeds report a parent or a manager that is not there as a failure.** A group or
  host group whose parent does not exist was created without it, and a host whose managing host does not exist
  was left unmanaged. The step only warned, so its `Errors` were empty and the seed counted it as a success. The
  entry is in `Errors` now, beside the same warning. This can happen with a data file of your own, when the
  parent could not be created, or when a step is run for some rows only. (#527)

- **`New-OktaLinkedObject` says that it skipped a malformed link.** An entry of `Links` that is not in the form
  `primary>associated` was only in the `Errors` of the result, which leaves the command with `-PassThru`
  alone. It is a warning now, like a link that names a user who does not exist. The data that ships with the
  module has no such entry. (#515)

- **`Test-TestEnvironment` checks who manages the groups and host groups on FreeIPA.** A member manager that
  was lost was not reported, and when a user who manages a host group was deleted, `Repair-TestEnvironment`
  put the user back and the host group stayed without its manager. The repair now runs the step that writes
  each of them. (#490)

- **`Test-TestEnvironment` checks the nesting of the groups on Authentik and PingOne.** A group that lost its
  parent went unnoticed there, while Active Directory, Entra and FreeIPA were checked already.
  `Repair-TestEnvironment` runs the group step for it, which nests the group again. (#489)

- **`Test-TestEnvironment` on PingOne no longer calls missing what it could not read.** When the groups of one
  person could not be read, every membership of that person counted as missing. They are left out now, and the
  check is Unread when the other reads show nothing missing. A person who is in a group only through another
  one no longer counts as a member that the data puts there directly. (#489)

- **A teardown of OneLogin or PingOne says what it could not list.** For a caller with `-ErrorAction
  SilentlyContinue`, a refused listing read as an empty account: the teardown reported nothing removed and no
  error, and the seed stayed. Without it, the first refusal ended the command, on PingOne after some types
  were already deleted, and `-PassThru` gave no result. Each refused listing is now named in `Errors` and in
  a warning, and the teardown goes on. OneLogin leaves what the refused type proves as well, and PingOne the
  populations and attributes when the users could not be listed. An Okta teardown also names a refused
  listing of the user types when it removes the attributes, where it took the type for gone. The result of an
  Entra teardown names the eligibilities that it could not list, which was a warning alone. (#495)

- **A OneLogin teardown keeps what proves an object that it could not delete.** When OneLogin refused to
  delete a user, a role or a group, the teardown went on to delete the people and the seed tag field that
  prove it, and no later teardown could claim it. Those now stay, and the next run finishes. Policies are
  deleted before their groups for the same reason. A policy that OneLogin will not delete before or after
  them is named with the advice to delete it by hand, and a group whose policy is already gone is still
  known for the seed's. (#495)

- **A OneLogin or PingOne seed step says what it could not do also without `-PassThru`.** Many refusals, such
  as a scope, a role grant, a group membership or a manager that the service did not take, went into the
  `Errors` of the result alone, and the result is written only with `-PassThru`. A person who ran one step saw
  one that looked complete. Each entry is now a warning as well, when it happens. The seed of these two keeps
  it also when the step then ends on an error, which lost it before. Its summary gives the number of failures
  of each step in place of their text, which the warnings and the errors carry. (#506)

- **An Entra seed asks again for an extension attribute that Graph refused because it did not know the owner
  yet.** For a moment after an application was created, Graph can take its creator for somebody else, which
  #481 found for the service principal. The extension attributes and the certificate of
  `New-EntraServiceApp` are writes to such an application as well, and one such answer left the attribute out
  for the whole run, with its values, or ended the bootstrap. Both now send the request again. An application
  that belongs to another identity gives the same answer for good, so once one attribute was refused to the
  last attempt the others are asked for once each. This was not seen on a tenant for these two. (#503)

- **The Entra documents say what a refused guest invitation and a missing licence do.** The README said that
  the guest step warns on a tenant that refuses invitations. It writes an error for each guest, after the rest
  of its work. The help and the warning of `New-EntraRoleEligibility` named Entra ID P2 alone, although Entra
  ID Governance is enough too, as the seed already knew. (#504, #505)

- **A seed step no longer takes a refused listing for an empty service on Authentik, FreeIPA, Okta, OneLogin
  and PingOne.** For a caller that passed `-ErrorAction SilentlyContinue`, a listing of what exists that the
  service refused read as one with nothing in it, and the step went on to create every object again. The step
  now ends there, before it writes anything, as the Entra steps already did. A refused read about one object,
  such as the scopes of one resource or the devices of one user, leaves that object out and is named in the
  `Errors` of the result, where it ended the step after a part of the work. `New-OktaUser` took every failed
  lookup of a user for one who does not exist, whatever `-ErrorAction` was, and now does so for a 404 only.
  The error that ends a step is a terminating one that ends the step alone. A script that calls the steps one
  after another and does not set `$ErrorActionPreference` to `Stop`, or make the call in a `try`, goes on to
  the next step after it, where the script used to end. (#480)

- **`Test-TestEnvironment`, `Get-TestEnvironmentReport` and `Repair-TestEnvironment` give no answer when they
  could not read.** For a caller that passed `-ErrorAction SilentlyContinue`, a refused read was passed over:
  the verification and the report then said that nothing was there, and the repair ran seed steps for it.
  They now end with the error. It is a terminating error that ends the command alone, so a script that does
  not set `$ErrorActionPreference` to `Stop` goes on after it, where the script used to end. (#480)

- **`Verify/Invoke-LiveCycle.ps1` removes the seed also when a step of it failed.** Where the error preference
  is `Stop`, as in a workflow step, the first error of the seed ended the script: nothing was verified or
  removed, and the seeded objects stayed in the directory without a summary. An error of the seed, of its
  verification or of the teardown is now a finding, and the cycle goes on to its end. (#492)

- **`Test-TestEnvironment` says in its result what it could not read.** On Entra, Authentik and FreeIPA a type
  that the directory refused was left out of the checks, with a warning, and on Active Directory so were the
  DNS zones and records where the DnsServer module is missing. A script that reads the result could not tell
  such a type from one of which there is nothing. It now has a check of the kind `Unread`, whose `Found` is
  empty and not zero, and the console names it. It takes no part in the verdict, as before.
  `Repair-TestEnvironment` no longer calls a check repaired that it could not read again, and
  `Verify/Invoke-LiveCycle.ps1` names the types that it could read neither after the seed nor after the
  teardown, which it passed over without a word. (#493)

- **`Test-TestEnvironment -Provider Entra` gives a verification right after a teardown.** Entra goes on listing
  deleted objects for a while. When the application that owns the directory extensions was one of them, the
  read of its extensions was answered with a 404, and the command ended with that error, or printed it, and
  not with the answer that the application is still listed. It now counts as an application without
  extensions. Any other failure of that read, such as a refusal, now always ends the command. Without a
  `try` it was printed before, and the verification named every extension as missing. (#488)

- **An Entra seed no longer leaves an application without its service principal when Graph says that the
  caller is not its owner.** For a moment after an application was created, Graph can refuse its service
  principal with a 403 that ends in "Request principal is not the owner". The seed took that for a real
  refusal and went on without one, so nothing was assigned to the application. `New-EntraServiceApp` ended
  there and left its application in the tenant. Both now send the request again, as they do for the two
  other answers Graph gives in that moment. (#481)

- **`Repair-TestEnvironment` puts a deleted FreeIPA host group back.** The host groups were only counted, so
  a missing one failed the check of its hosts, and the repair ran the step that adds hosts to host groups
  and never makes one. Every later repair did the same. `Test-TestEnvironment` now compares the host groups
  with the seed data by name, and the repair makes the missing one and adds its hosts again. The nesting of
  the groups and of the host groups is checked as well, so a parent that was removed is named and put back.
  With `-SkipMembership` the host group comes back without its hosts. A rule, netgroup or CA ACL that named
  the deleted group is not repaired and no check reports it; running the seed again writes it. A realm that
  was seeded with `-Skip Hostgroups` now fails these checks, as one seeded without its users, groups or
  hosts already did. (#468)

- **`Verify/Invoke-LiveCycle.ps1` no longer fails an Entra teardown that worked.** Entra goes on listing
  objects for a while after they were deleted, and the script counted what a single read right after the
  teardown still found. It now reads again after 10, 20, 30 and 60 seconds while something is found, and
  fails only for a type that no read has found empty. The other providers are read once, as before. A type
  that was counted after the seed and could not be counted after the teardown fails the cycle on every
  provider, where it passed with a warning, and a verification that ends in an error is a finding and no
  longer ends the script. (#476)

- **A teardown keeps a credential record whose vault is no longer registered.** `Unregister-SecretVault` drops
  the registration and leaves the secret in the SecretStore. The teardowns of Okta, Authentik, FreeIPA and
  OneLogin took that for a secret that is gone and deleted the record, the last thing that named it, without a
  word. The record is kept now, and the error names the vault and the secret and says how to register the vault
  again. When the store itself was reset, register the vault again and run the teardown, or delete the record
  by hand. (#467)

- **`Test-TestEnvironment -Provider Entra` checks the group memberships of the guests.** Three of the four
  external identities belong to a group, and a tenant that had lost those memberships passed.
  `Repair-TestEnvironment` lost them itself when it put a deleted group back without the guest. They are a
  check of their own, `Guest memberships`, for the guests that are there, and a repair of it runs the guest
  step. With `-SkipMembership` a repair does not read them, so a group it puts back stays without its
  guests, as the help says. (#463)

- **The Entra seed no longer takes a user that Graph refuses to look up for one that does not exist.** A
  Conditional Access policy was then created without its excluded user, and a licence, an eligibility or
  an application assignment was left out, each with a warning that the user did not exist, and the seed
  counted the step as completed. Only an answer of 404 means that now. Any other answer is an error for
  that row, the other rows are still made, and a policy is not created at all without a group, user or
  authentication strength it could not look up: it got a plain MFA grant when the strengths could not be
  read. An external identity that cannot be looked up is not created either, because that
  could make a second one. A failed look for the service principal of an application that exists is an
  error now too. The Conditional Access, role eligibility and licence steps now write their
  errors after their result, so under `-ErrorAction Stop` they finish their work first. (#466)

- **An Entra repair names its steps in the order in which they run.** `StepsRun`, the line "Re-running ..." and
  `-WhatIf` named the guests before the groups, while the groups run first, so that a guest can join a
  group that the same repair puts back. What runs is unchanged. (#479)

- **`Get-TestServiceApp` no longer says that an account is gone when it could not be read.**
  `ApplicationExists` on Entra and `AccountExists` on Authentik and FreeIPA were `$false` for every failure,
  a refused read of the consents and a connection to another tenant included, and a reader who believes that
  bootstraps a second account. They are `$false` only when the service says that the account does not exist,
  and `$null`, with a warning that gives the reason, when it did not say. `GrantedNow` is `$null` when it is
  not known. `CredentialWorks` was `$false` as well for a service that answered with a server error, and
  is now only for a credential that was refused or has no usable key in the certificate store. For an Entra
  key in a vault that could not be read, it and `CertificatePresent` are `$null`. (#478)

- **On Authentik, another account with the number in a credential record is no longer taken for the
  account of the record.** An instance that was rebuilt at the same address gives the numbers out again. The
  bootstrap, the teardown and `Get-TestServiceApp` now say that the number belongs to another name, and the
  record is kept. (#478)

- **An Entra seed step ends when Graph refuses the listing of what exists.** Called on its own with
  `-ErrorAction SilentlyContinue`, a step took the refusal for an empty tenant and created every group,
  application, named location, policy, role and unit a second time. The directory extension step reports a
  refused look for the service principal of its application as an error, and no longer tries to create one.
  `Update-TestContainment` places the types it can read, and writes its errors after its result. (#466, #477)

- **`Repair-TestEnvironment` no longer reports an Entra tenant as not repaired because the directory was
  behind.** It verified as soon as its steps had ended, and Entra can answer from a copy that does not have
  the last writes yet. A check that still fails is now read again for up to two minutes, unless a step
  reported that it could not write what the check looks for. The other providers do not wait. Each step in
  the result of an Entra seed has the ids of its errors in `ErrorId`. (#444)

- **The Entra seed no longer loses managers to the delay of the directory, and verification notices one that
  is missing.** The managers are set moments after the users are created. Entra answered 404 for a user that
  had not reached every copy of the directory yet, and the seed did not ask again. It does now, and so it
  does for the tag of a user and for the group memberships of the guests.
  `Test-TestEnvironment` compares the manager of each user with the data, and `Repair-TestEnvironment` puts
  back one that is missing. (#443)

- **An Entra step no longer loses its result when a later lookup fails.** The user, guest, group, device and
  application steps look up the administrative units after they have created their objects, and four of them
  the members, owners or assignees before that. When Graph refused such a lookup the step ended there,
  without its result and without the errors it had kept. It now does the rest of its work, writes the
  result, and reports the lookup as one more error. The guest, group, device and application steps write
  every other error after the result as well, so with `-ErrorAction Stop` one refused object no longer
  leaves the others without a unit. The schema application of the directory extensions is used even when it
  could not be placed, and a missing unit for it is a warning. The Active Directory group step had the same
  fault in the lookups for its nested groups; one that fails is now an entry in `Errors`. (#453)

- **`Test-TestEnvironment -Provider Entra` counts the guest that is a member.** One of the four seeded guests is
  converted to a member on purpose, and the verification told guests from users by their type alone. In a
  tenant that accepts the invitations it named that guest as an unexpected user and found one guest too
  few, which no repair could put right. `Compare-TestEnvironment` took it for an employee as well. (#454)

- **An Entra seed keeps all ten directory extensions.** Graph answered every creation on a new schema
  application with success and kept one to five of the ten, so a first seed left the others out with a
  warning, and one that was lost late cost every object all its values. The step now waits until the
  directory agrees on what exists, creates the lost ones again until all are there, and writes values
  only for an attribute that Graph names as available three times in a row. An attribute that is lost
  in every round is an error that names it, and so is one that never becomes available, which was a
  warning. The number in a value such as `BADGE-12` is now the object's row in the seed data, so a second
  run and a repair give every object the values it had: on PowerShell 7 nearly all of them got other
  ones. A first seed takes some minutes longer. (#429)

- **The dates in a report file are the same on both editions, in every format.** In a JSON file Windows
  PowerShell wrote `GeneratedOn` as an object with the keys `value`, `DisplayHint` and `DateTime`, and the
  expiry dates of the Authentik and FreeIPA reports as `\/Date(...)\/`. In a CSV file and an HTML page
  both editions wrote the dates in the culture of the session, without saying that they are UTC. Every
  date is now ISO 8601 text with its offset from UTC, such as `2026-12-26T09:05:07.0000000Z`. PowerShell 7
  left out the zeros in a JSON file until now, so a file from an earlier version differs in each such date.
  The object that `-PassThru` returns is unchanged. (#452)

- **The AD, Authentik and Okta reports no longer show a failed read as none or zero.** On Active Directory
  a listing that failed was an empty section, and a group whose members could not be read had 0 of
  them. On Authentik an application, entitlement or rule whose bindings could not be read was granted
  to nobody, and on Okta a group had 0 members, an app no users and a user type no attributes. Such a
  value is now `$null` in the report, named in a new `Unread` property of its row, and unknown on the
  console, and one warning for each kind of read says how many failed. A section that failed, or that
  rows are missing from, has `$null` in `Counts`. (#441, #451)

- **The Entra report no longer shows a refused read as none or zero.** A manager, a licence state or a member
  count that Graph did not give, as when it throttles, was dropped without a message, so a group of 90
  could be reported with 0 members. A warning now says how many could not be read and why, the console
  prints them as unknown, and in the report they are `$null`, named in a new `Unread` property of the user,
  group or application. The assignments of an application are treated the same way. The role
  eligibilities, when their read is refused, are unknown everywhere: the section and its number in
  `Counts` are `$null` where they were empty and 0, the HTML heading says unknown, and the CSV file of
  the section has one column, `Unread`, instead of being empty. The other way round, a tenant that was
  seeded without the custom roles has 0 standing assignments, where the report said unknown. (#438)

- **The scripts under `.github` are measured and tested on Linux and macOS too.** A name that starts with a
  dot is hidden there, so `Build/Measure-CommandStyle.ps1` left the folder out of its count in a working
  tree without git, and the contract tests and the analyzer gate did not read it, without a message.
  The count now finds its files as those tests do, so it leaves out a worktree or a clone that lies
  inside the repository.
  `Build/Publish-Module.ps1` now names a hidden file in its list of what it staged. (#437)

- **`New-OktaUser` tries every user when the caller's error preference is `Stop`.** It ended at the
  first user that Okta refused and returned nothing for the ones it had created. The errors are now
  written after the result. (#83)

- **A Graph request that runs out of retries says why.** On Entra, a request in a batch that still failed
  after the last pass was reported as `Still failing after 5 retry pass(es)`, with no status. The error
  now carries the status and the text of Graph's last answer, so a throttled request can be told from
  one that names an object Graph has not replicated yet. The error about an object that may have been
  created, because the connection dropped, now says why it dropped. The error about users that could not be tagged
  and the warning about members that could not be read name the reason too. (#420)

- **A Graph request that the answer to a batch leaves out is no longer lost.** On Entra such a request gave
  no result at all, so a seed could not report the user or group behind it and a teardown listed the
  object neither as removed nor as failed. It is sent again when that is safe, and a creation is
  reported as one that may have been made. (#420)

- **`New-TestServiceApp -Force` on Entra asks one question for the whole replacement.** It asked two, on
  Windows as elsewhere. Declining only the deletion left two apps with one name, and declining only the
  new app left the tenant without one. A No now changes nothing. (#427)

- **The Active Directory steps keep nothing of a call once it has returned.** The user, device, group,
  service account and edge case steps and the teardown kept their counts and errors in the module's
  scope. The generated service account passwords stayed there too, in memory, until the module was
  removed. They are now variables of the call, so a call can no longer read the errors of the one
  before it. (#405)

- **A report refuses an output path of only spaces before it reads anything.** `Get-TestEnvironmentReport`
  with `-OutputFormat` JSON, HTML or CSV tested `-OutputPath` for truth on five providers, which a
  path of spaces passes, so it read the whole directory and failed only when it wrote the file. Every
  provider now refuses a missing, empty or blank path with the error `ReportOutputPathMissing` before
  it reads the connection or the domain, and passes the path on without the white space around it.
- **`-CredentialPath` means the same in every Authentik, FreeIPA and Okta command.** A path with
  white space around it is used without it, and a path of only white space counts as not given. Before,
  `Get-OktaAccessToken` and `Get-OktaServiceApp` sent a path of spaces to the import as it was given,
  and `Get-AuthentikAccessToken`, `Get-AuthentikServiceApp` and `Get-FreeIPAServiceApp` let it win over
  the path the connection was made with and then derived the default path from the URL. Each provider's
  credential path helper now makes that decision for every command. (#82)

- **No command claims a credential folder that it did not create.** On a computer that has never
  stored a credential record, `Remove-TestEnvironment -RemoveServiceAccount -RemoveCredentialFile
  -WhatIf` on Authentik, and any other command that looks up a record under `-WhatIf`, said that it
  had created `~/.testenvironment` and could not restrict it. The folder was not there. Such a run
  now leaves the folder alone and says nothing about it. A command given `-Confirm` no longer asks
  separately about creating the folder, which ended the command in a session that cannot answer. A
  folder that cannot be created ends the command with an error that names it, where the command
  used to say it had created it. (#401)

- **The Entra seed and teardown wait as long as Graph asks when a batched request is throttled.** A
  request inside a `$batch` that Graph answered 429 carries its own `Retry-After`, and the batch
  waited 2, 4, 8 and 16 seconds whatever it said, so on a busy tenant the passes were spent early and
  objects were left out of a seed or reported as left behind by a teardown. A pass now waits for the
  longest wait its throttled requests asked for, capped at a minute as single requests are, and no
  longer waits after the last pass, when nothing is sent again. (#383)

- **A re-run of the Entra seed finishes the users an earlier run left part way.** The users step sent
  every create again and left a user whose UPN was taken out of the later phases, so a user that an
  interrupted run or a lost batch reply left untagged, without its manager or outside its unit stayed
  that way, and `Repair-TestEnvironment` could not fix it. Seeded users that exist are now found the way
  teardown finds them and reused, as groups and devices are: no create is sent for them, and they are
  tagged, given their manager and placed in their unit. A manager outside `-UserKey` or `-Tier` that
  exists is now set as well. With `-PassThru` the step returns the users it found as well as those it
  created, so its `Count` in the seed's result no longer drops to 0 on a re-run. A UPN held by a user
  that Entra does not list, such as one that this run or another has just created, is now an error that
  names it and says to wait and run again, instead of a verbose line. A repair waits for such a user as for any
  other that Entra does not show yet. The step's errors are written after its result, so under
  `-ErrorAction Stop` the other users are still tagged, managed and contained. (#385, #475)

- **A second Entra service app no longer replaces the first one's credential.** The Entra record and
  vault secret are named after the tenant, so a bootstrap under another `-DisplayName` or prefix wrote
  over the private key of an app that stayed in the tenant with its permissions. `New-TestServiceApp`
  now refuses while the record names another app that still exists, as the Okta, Authentik and FreeIPA
  bootstraps do, even with `-Force`, and before `-UseSecretStore` sets up a vault. A lookup of an
  existing app that fails ends the command instead of making a second app of the same name, and
  `-Force` replaces every app of its name, so a tenant that already has two is put right. (#370)

- **`New-TestServiceApp -Provider Entra` no longer writes a credential record for an app that was never
  made.** Run with `-ErrorAction SilentlyContinue`, it stepped over the failure of a creation step, went
  on through the handover, and replaced the tenant's record with one that names no app. Each failed step
  now ends the command with an error ID of its own, such as `EntraServiceAppNotCreated`, that keeps
  Graph's answer as the inner exception, and so do an unknown `-Scope` permission and a vault that
  cannot be used. A private key that the vault or the certificate store refuses, and a record that
  cannot be written, now end the command as well, with `EntraServiceAppKeyNotStored` and
  `EntraServiceAppRecordNotWritten`, as they do in the Okta and FreeIPA bootstraps. They were warnings
  followed by "Bootstrap complete", and under `-Force` the old record went on naming the deleted app.
  Every error after the application exists names it and says that `-Force` replaces it. (#377)

- **A re-run of the Entra Devices step reuses the devices it made before.** Each run sent new devices
  with the keys of the last, so a re-run on a tenant that may write devices either failed for every
  device or made a second set. Devices are now looked for by their seeded name first, as groups are,
  and the ones found are returned and given their registered owner and administrative unit again. The
  step's count includes them, and `-WhatIf` sets no owner on them. (#298)

- **The Entra seed skips the devices Graph will not let it create, with one warning.** Graph creates a
  device only for Microsoft's own applications. Measured against a live tenant, `POST /devices` answers
  403 "Only first-party applications can write alternative security identifiers on devices" both to the
  service app with `Device.ReadWrite.All` and to a signed-in Global Administrator with
  `Directory.AccessAsUser.All`, and a body without that property is refused because it is required. The
  Devices step reported about seven hundred refusals and a failed step on every run. `New-EntraDevice`
  now sends no create: it keeps the owner and administrative unit of the seeded devices that exist and
  skips the rest with one warning naming the first three. `Test-TestEnvironment` no longer calls a
  missing device a failure, and still names a seeded device the data does not describe. (#384)

- **The Entra seed no longer creates an object twice after a batch lost its reply.** Graph may have run
  a batch whose connection dropped, and every request in it was sent again, so a group or a device could
  be made a second time under the same name. Now only the requests in it that give the same result
  twice are sent again: reads, deletions, references, and the PATCH and PUT requests that set a value.
  Each user, group or device it would have created is reported as failed, with an error saying it may
  have been created. A later run finds a group that was made, a device once #381 is in, and a user once
  #385 is fixed. A batch
  answered 429 or with a server error is still sent again whole, as a single request is. A batch refused
  with a 400 or 403 is no longer retried through every pass and then reported as "Still failing": each
  request in it ends at once with Graph's error. (#369)

- **The Entra teardown no longer reports an object as failed that it deleted.** In a batch, a DELETE
  whose first answer was a server error, or whose batch ended in one or in a dropped connection, may
  already have worked, and its repeat was answered 404 and reported as a failure. That 404 now counts
  as deleted, as it already did for a single request. A batch call that may have run is no longer sent
  again inside the request function, where the batch could not see it; one that Graph throttled still
  is, after the wait Graph asks for. `New-TestServiceApp -Provider
  Entra -Force` deletes the previous application even when its service principal could not be deleted,
  and ends with `EntraServiceAppNotRemoved` before it makes a second application of the same name. (#358)

- **`New-TestServiceApp` no longer writes over the credential of another account.** The record is named
  after the host alone, so on Okta, Authentik and FreeIPA a second account, made with another `-Label`
  or `-Prefix`, replaced the only copy of the first one's credential without a warning. The command now
  ends before it changes anything, and names the account and `-CredentialPath`. (#365)

- **`New-TestServiceApp` on Okta and FreeIPA no longer deletes the account in use without `-Force`.** Run
  with `-ErrorAction SilentlyContinue` it stepped over its own refusal and replaced the account, with no
  error shown. Each refusal now ends the command, with an error ID such as `OktaServiceAppExists`. (#367)

- **`New-TestServiceApp -Provider Okta -Force -UseSecretStore` checks the vault before it deletes the old
  app.** With a vault that could not be used, the old app was gone and no new one was made. The command
  also asks one question for the whole replacement, where declining only the deletion left two apps
  with one label. A session that is not connected with an SSWS token, which cannot register an app, is
  now refused before anything is deleted, where it was warned and then lost the old app under
  `-Force`. (#367)

- **A dropped connection to Entra, PingOne or OneLogin no longer ends a read or a deletion.** The request
  is sent again, as Authentik and Okta already did, so one lost reply no longer lists an object as
  failed that is gone. PingOne also waits out a throttle or a server error, and OneLogin a server
  error; both gave up at the first one. A request that creates or changes something is not repeated
  after a dropped connection, because it may already have done its work. Every provider now waits as
  long as a server error's `Retry-After` asks, Okta included, and a OneLogin throttle or token renewal
  no longer uses up the attempts that `-MaxRetry` gives a server error. (#364)

- **A refused request ends under `-ErrorAction SilentlyContinue` instead of repeating without end.** With an
  expired or under-privileged credential, a command run that way on Authentik, Entra, FreeIPA, Okta or
  OneLogin sent the same request for ever and looked hung. PingOne read the page before it a second
  time. A paged OneLogin listing whose later page was refused returned the pages before it as if they
  were all there; it now returns nothing, as the other providers do. (#368)

- **The AD seed no longer takes over a Group Policy object that somebody else made.** A policy named
  `ZZ-TEST-Deny Service Account Logon` was linked to the seeded devices and had all its security settings
  replaced, whoever had made it. It is now left alone and reported unless its comment holds this
  module's marker. A lookup that fails no longer reads as "no such policy". (#366)

- **A repaired Active Directory person owns their computers, groups and service accounts again.**
  The directory clears those links when the person is deleted. `Repair-TestEnvironment` created the
  person and reported success while everything they owned stayed without an owner, and the group filled
  from the owners of mobile devices stayed one short. `Test-TestEnvironment` now has the checks
  `Computer owners`, `Group owners`, `Service account managers` and `User managers`, and the seed steps
  write an owner that differs from the data on an object that exists. (#333)

- **Replacing the Authentik service account with `-Force` no longer leaves its hidden role behind.**
  Authentik can give an account a role named `ak-managed-role--user-<key>`, which stays when the
  account is deleted, and no teardown finds it afterwards. It now goes with the old account, and one
  that may be left is named in a warning. A deletion that worked and lost its reply no longer ends the
  command with the old account gone and no new one. (#357)

- **`New-TestServiceApp -Provider Authentik -Force` refuses to replace the account it is signed in as.**
  It deleted the account first, which ended the session, and could then not create the new one. It
  now changes nothing and asks for an API token of another administrator. (#357)

- **`New-TestServiceApp -Provider Authentik` stops at a failure under `-ErrorAction SilentlyContinue`.** It
  stepped over it, and could replace an existing account without `-Force`, or delete the old account with
  a vault that could not be used. (#357)

- **The Authentik teardown knows its own account in a session that uses the account's token as an API
  token.** With `-RemoveServiceAccount` it deleted the account first and could then not remove the
  account's hidden role. (#357)

- **The Okta teardown no longer reports an object that is gone as a failure.** When Okta, or a gateway in
  front of it, deleted an object and then answered with a server error, the repeated request answered
  404 and the object was listed in `Errors`. It now counts as removed. Replacing the service app
  with `-Force` and revoking an API token take a 404 the same way. A user whose deactivation worked
  and lost its reply is deleted as well, not reported as a failure. (#351)

- **A dropped connection to Okta no longer ends a read or a deletion.** The request is sent again, as it
  was after a server error and as the Authentik provider does. A request that creates or
  changes something is still sent once, because it may already have done its work. (#351)

- **The AD edge cases no longer take over objects that somebody else made.** Every run of
  `New-ADTestEdgeCase`, whatever `-EdgeCase` named, put the seed tag on a password policy called
  `EdgeCase Short Expiry`, and the next teardown deleted it. A group, user or computer anywhere in the
  domain with one of the edge cases' account names was used as well: it got members, delegated
  rights, the password policy or weak Kerberos settings. The policy is now tagged as it is created, and
  one without the tag, like an account outside `OU=EdgeCases`, is left alone and reported as an
  error. (#353)

- **`New-ADTestEdgeCase` writes an error for every edge case that failed.** A failure was only listed in
  `Errors` of the `-PassThru` result, and one that Active Directory reported without ending the command,
  such as a refused group, policy or policy subject, was not noticed, and the edge case was listed
  as created. So was one whose organizational unit could not be made. An object that could not be given
  the seed tag, which teardown then leaves behind, was only a warning or, when the search for such
  objects failed, nothing at all. `New-ADTestOUStructure` likewise listed a refused unit as
  created. (#353)

- **A teardown keeps the credential record of an account that still exists.** With
  `-RemoveCredentialFile`, the Authentik, FreeIPA and Okta teardowns deleted the record and its vault
  secret also when the service refused to delete the automation account or app, and when the record
  belonged to an account of another `-Prefix` or an app with its own `-Label`. A working account was
  left and no copy of its credential. The teardown now looks up the account that the record names,
  and keeps both when it still exists, when it cannot be looked up, or when the record names none. The
  error says which. (#356)

- **The Authentik teardown no longer leaves the hidden role of a seeded outpost behind.** Authentik
  could make the role `ak-managed-role--user-<pk>` again between its removal and that of the outpost,
  and nothing reported it. The teardown now removes the role after the outpost, and after the user
  for a seeded user, and after the service account unless the session runs on it. `-Keep Roles` no
  longer keeps the hidden role of an account that is deleted. A role that may be left is named in an
  error. One that an earlier teardown left has no user any more, so it cannot be proved to be the
  seed's, and has to be deleted by hand. (#349)

- **An Authentik teardown counts an object that is already gone as removed.** A deletion that worked and
  lost its reply was sent again, answered 404, and was reported as a failure. (#349)

- **`Test-TestEnvironment` and `Repair-TestEnvironment` cover the password policies and DNS of Active
  Directory.** A password policy or a DNS record that was gone was never reported. A group that was
  deleted and repaired came back without the password policy that applied to it, and the repair
  said that it had succeeded. Verification now judges the password policies, the group each one
  applies to, and the DNS zones and records. A domain that passed before fails now when it was seeded
  with `-Skip PasswordPolicies` or `-Skip Dns`, or when the account that verifies it has no right to
  read password policies. (#339)

- **An AD seed no longer changes a password policy that it did not create.** A policy with the name of a
  seeded one was overwritten and applied to the seeded group without a look at its tag. It is now
  reported as an error and left alone, and a lookup that failed is no longer read as no policy. (#339)

- **An AD seed puts back a DNS record whose name is still in use.** A run over existing zones looked at
  names only, so a lost second address, or the reverse record of a computer that still resolved,
  stayed lost. It also no longer writes the reverse record of a computer into a reverse zone that
  it has just refused as not its own. (#339)

- **A locked SecretStore no longer asks for its password at a console.** A store that its user set up by
  hand is set to prompt, and a command stopped at "Enter password:" in every new session, also with
  the right password in `-VaultPassword`. The password given, or a default one, now opens the store
  and nobody is asked. A store that none of them opens ends the command with an error that names
  `-VaultPassword`; until now its password could be typed at that prompt. SecretStore still asks
  about a single secret that it can no longer decrypt, in an open store. (#343)

- **A PingOne or OneLogin seed writes an error for a step that failed.** The failure was only a warning
  or console text, so a script with `-ErrorAction Stop` went on as if the seed had worked. Every step is
  still run and the `-PassThru` result still returned; the errors follow it. (#330)

- **`New-TestEnvironment -WhatIf` on a PingOne environment or OneLogin account that is not seeded reports no
  failure.** The preview makes nothing, so the later steps counted every population, group and role as
  missing: more than 300 entries, and steps shown as failed. They are no longer errors in a preview, and
  the PingOne users and the OneLogin mappings, app rules and hook are now among the lines it prints. (#330)

- **`Repair-TestEnvironment` puts an Active Directory account back into its groups.** A user or service
  account that had been deleted came back in no group, and the repair ended with "Not repaired: 1
  check(s) still fail (Group memberships)" until it was run a second time. The same happened when a
  repair created the mobile devices that a seed had missed: `Mobile Device Users` takes its members from
  the people who own those devices, and it was left without them. The groups step now runs after each
  of those steps, unless `-SkipMembership` is passed. (#324)

- **An unattended AD seed with `-UseSecretStore` stores the passwords for a user who never had a
  SecretStore.** Setting up a new store asked for a password, so where nobody could be asked the store
  was not set up, the vault was reported as ready, and every password was refused by it. The store is
  now set up without a question, with the password in `-VaultPassword` when one is given and with no
  password otherwise. When it cannot be, the warning says so and no vault is registered. (#323)

- **Nobody is asked for the password of a new SecretStore in a session at a console either.** Looking at the
  state of a store that was never set up made SecretStore prompt for one, also with `-VaultPassword`,
  and the store got what was typed. Every provider looked the same way. (#323)

- **The AD teardown opens a locked SecretStore before it removes the stored passwords.** A store with a
  password is locked in every new session, so a teardown in one removed none of them, also when the
  store has one of this module's default passwords. `Remove-TestEnvironment` takes `-VaultPassword` on
  Active Directory for a store with a password of its own. (#332)

- **`Remove-TestEnvironment -Keep ServiceAccounts` keeps the passwords of the accounts it keeps.** On Active
  Directory it deleted them from the SecretStore and unregistered the vault, and no later run can
  generate them again. The vault is now left alone. (#332)

- **A failed call for the member managers no longer ends the FreeIPA seed step.** When the realm did not
  answer one, the group, host group or user step ended without its result and its recorded errors, and
  the user step left a user who is meant to be preserved active. The failure is now in `Errors`, and
  the step goes on. (#295)

- **`Repair-TestEnvironment` keeps the seed's result when a step fails under `-ErrorAction Stop`.** The
  first error of the seed ended the command: the passwords of the service accounts an AD repair had
  just created were lost, the second verification did not run, and no result was written. The
  verification now runs, the result is written with the seed's own in `SeedResult`, and the error
  follows. A seed or a second verification that ends on an error no longer ends the repair unless the
  caller asks for Stop: the error is non-terminating and comes after the result, so a script without a
  `try` goes on. (#321)

- **`Get-ADTestPasswordFromVault -ServiceAccountName` returns the password that was stored last.** It
  chose by the secret's name, and the names got a prefix, so a password from before that was chosen
  over every newer one. Where the store had been set up again since, the old one could not be
  decrypted and the command failed with "A valid password is required". It now goes by the date each
  was stored, names the secret it could not read, and opens a locked store with the default passwords
  or the new `-VaultPassword`. A store that could not be opened is reported as that, with the reason and
  the parameter to pass. The dates stored with a password no longer follow the culture of the
  session, which wrote another year under th-TH or ar-SA. (#315)

- **A SecretStore that could not be read is no longer taken for one nobody has set up.** Every failure
  to read the store's configuration, apart from that of a locked store, was read as a new store, and
  setting up a vault then went on to configure the store that every module of the user shares. The
  command now ends with the store's own error and changes nothing. A locked store that is set to
  prompt is recognised where nobody can be prompted, and no default password is offered to a store
  that was never set up, which created it. (#322)

- **One failed object no longer ends the AD seed under `-ErrorAction Stop`.** With Stop, a
  service account that could not be created ended `New-ADEnvironment` before it had the step's
  result: the passwords of the accounts that were created were in no vault, file or result, the
  deny-logon policy was not created, and no later step ran. A failed password policy, DNS zone
  or record ended its step before the rest of its rows and its result, and a deny-logon policy
  that could not be written lost its result as well. Each now finishes, writes its result, and
  then writes its errors, and `New-ADEnvironment` runs every step and writes its own error for each
  failed step after its result. One limit remains: under Continue a step's own errors are written as
  it runs, so a failed object is named there and again in the seed's error. (#311)

- **The AD seed steps no longer report something other than what happened.** A password policy
  that was created and could not be applied to its group was reported as not created; it is now
  `ADTestPasswordPolicyNotApplied`, and is listed under `Policies`. When the forward DNS zone was
  refused, the step wrote reverse records that pointed at names with no zone, such as `ghost-01..`;
  it now writes none. A step that returned no result was counted as neither succeeded nor failed,
  and the run ended with "creation complete"; it is now a failed step. An error from a command after
  `New-ADEnvironment -PassThru`, or after any one of its steps, in a pipeline is no longer reported as
  a failed seed. A DNS zone that was created and could not be tagged is `ADTestDnsZoneNotTagged`, and
  the error says to remove it by hand, because teardown will not. (#311)

- **The Authentik, FreeIPA and Okta teardowns keep a credential record whose vault secret could
  not be removed.** With `-RemoveCredentialFile`, each deleted the record after a failed secret
  removal, which Authentik and FreeIPA reported only as a warning with a clean result. The record
  is the only pointer to the secret, so the secret stayed in the shared SecretStore with nothing
  left that named it. The record is now kept, and so is one that cannot be read or that names a
  vault secret only in part. The failure is in the result's `Errors` and is written once, after the
  `-PassThru` result, with what to do: put the cause right and run the teardown again with the same
  switches, or, for a record kept outside the default folder, remove the secret by hand. A version
  of PowerShell without SecretManagement is such a failure and no longer counts as nothing to
  remove. A store that is locked is unlocked with the default passwords before the removal.
  `Removed` names the vault secret as well as the record, and `-WhatIf` says that the secret goes
  too. Okta asks its one confirmation for the file before it removes the secret, where it removed
  the secret first. The
  order lives in one place, `Remove-TestCredentialRecord` in `Core`, which OneLogin's saved app
  secrets use too. (#313)

- **Reading a stored credential, or setting up a vault, no longer locks a SecretStore that its user
  had opened.** The default passwords were offered to the store whether it was locked or not, and
  SecretStore keeps a password it has declined. A store with a password of its own was therefore
  locked by the attempt, and unlocking it and running the command again failed the same way. The
  defaults are no longer tried on a store that is open, and the AD seed's vault step tries the same
  list as the other providers instead of its own default alone. (#313)

- **A SecretStore vault that could not be looked up is no longer read as a vault that is not there
  when a vault is created, or a password is stored or read.** `Initialize-TestSecretVault`, the AD
  step that creates the vault, the AD step that stores the service account passwords and
  `Get-ADTestPasswordFromVault` silenced the lookup's error, so a store that could not be read sent
  the first two on to register a vault that may well exist, and the other two to report "vault not
  found" to a person who then seeded again. Each now looks the vault up through `Get-TestSecretVault`
  and reports a failed lookup as one. The password steps also stop reading a failed secret lookup as
  no secret: storing fails that one account rather than writing over a secret that may be there, and
  `Get-ADTestPasswordFromVault` no longer says "No secrets found". When the vaults could not be
  listed, the vault step leaves the default vault where it is rather than taking it from another
  module, and no longer sets up the shared SecretStore again with no password when that store is
  already configured. A SecretManagement module that is installed and does not load is reported as
  that by `Get-ADTestPasswordFromVault`. A contract test refuses a `Get-SecretVault` call outside
  `Get-TestSecretVault` that is anything but a listing under `-ErrorAction Stop`. (#304)

- **`Get-Help New-EntraApplication` names both answers Graph gives a service principal that is asked
  for too early.** It named only the 400 that says the appId "does not reference a valid application
  object"; Graph also answers with a 403 saying the "backing application of the service principal
  being created must in the local tenant", and the command retries both. (#312)

- **One service account or group the domain refused no longer ends the AD step when errors stop the
  session.** Under an error preference of `Stop`, which is what a GitHub Actions step and a script
  that sets `$ErrorActionPreference = 'Stop'` run with, `New-ADTestServiceAccount` ended at the first
  account that failed: the accounts already created stayed in the domain with their passwords stored
  nowhere and not returned, a later run could not make them again, and the half-created account the
  step is meant to remove was left behind. `New-ADTestSecurityGroups` ended at the first group that
  failed, before recording the error and before creating any later group or any membership. Both
  steps now record the failure, clean up, finish the rest of their work, keep the passwords and write
  the result first; the error for each failed account or group is written last. (#301)

- **A teardown no longer reads a SecretStore vault it could not look up as a vault that is not
  there.** `Remove-TestEnvironment -Provider AD` asked for the vault with every error silenced, so a
  lookup that failed printed `vault was not found`, skipped the step and reported no error while the
  vault and the service account passwords in it stayed behind. A failed lookup is now a warning and
  an entry in the result's `Errors`, and neither the vault removal nor `-ResetSecretStore` is
  attempted on a store that could not be read. The Okta, Authentik, FreeIPA and OneLogin teardowns
  get the same distinction when they delete a stored credential. For the AD teardown a vault that is
  not registered is still a clean result. (#303)

- **`New-TestEnvironment -Provider Entra -PassThru` no longer loses its result when a step failed and
  the caller asked to stop.** The errors the steps wrote were passed on before the result, so under
  `-ErrorAction Stop`, or a session whose error preference is `Stop` as in a GitHub Actions step, the
  first error ended the command and nothing was returned, although every step had run and the closing
  warning pointed at `-PassThru` for the detail. The result is now written first, so a command further
  down the pipeline receives it and a variable named with `-OutVariable` holds it. A variable assigned
  from the call is still not assigned when the command ends with an error, and keeps its earlier
  value; `-ErrorAction Continue` returns the result and the errors both. (#302)

- **`New-TestServiceApp -Provider Entra` waits out both answers Graph gives while a new application
  replicates.** Creating the service principal moments after its application can be answered with a
  400, which was retried, or with a 403, `backing application of the service principal being created
  must in the local tenant`, which was reported as a failure to create the service app. Both are now
  retried, as the seed already did for the applications it creates. (#299)

- **A FreeIPA member the realm refused, or an AD root OU that could not be created, ended the step.**
  The message for either was built with `-f` inside a method call's argument list, where the commas
  cut the format arguments short, so the step threw `Error formatting a string` at the moment it
  should have recorded the failure and gone on. The failure is now recorded with its reason, and a
  contract test refuses the pattern in every shipped function. A second seed over the same FreeIPA
  realm no longer fails its ID view step either: `idview_apply` answers a host the view already applies
  to with `ID View already applied`, which is now dropped as a repeat like `already a member`. (#283)

- **`New-TestEnvironment -Provider Entra` no longer calls a step completed when its objects failed.**
  A step that wrote an error for an object Graph refused was still `Completed`, so a seed in which
  every device was refused ended with no failure named. A step that writes an error is now
  `Failed`, keeps the objects it did create, and lists its errors in a new `Errors` property; the
  closing warning names it with its error count. A warning, such as a tenant without a free licence
  or a directory that has not settled yet, still does not fail a step, and neither does a change
  `-WhatIf` or a declined `-Confirm` kept from being attempted. A step that threw keeps the
  objects and the errors it wrote before it did. Every error, the one a step threw included, is
  passed on once every step has run, so `-ErrorAction Stop` ends the command then rather than
  partway through the tenant. The Entra seed commands now report an object they could not create,
  tag, own, join, license, assign, place or give its extension values as a non-terminating error
  rather than a warning, so a script that stops on errors stops on these too. (#273)

- **`New-TestEnvironment -Provider AD` no longer reports success for a step that returned errors.**
  The organisational unit, user, device, service account, group and edge case steps counted as
  successful unless they threw, so a seed that lost objects ended with every operation completed and
  `Test environment creation complete!`. Every step is now judged by the errors it returns, and one
  error names the step and its first five. The deny-logon policy is still created when one service
  account failed. `New-ADTestOUStructure` returns its failures in `Errors` as well as `Failed`. (#263)
- **The Active Directory user and device jobs use the domain controller the connection chose.** The
  choice did not reach the background jobs, which discovered a controller of their own and could get
  one that is registered in DNS and switched off. A row that still loses its connection is tried
  once more. An error that cost a device its owner was dropped without a word when another device
  was retried, and is now reported. A lookup of an owner, a manager or an existing account that
  loses its connection is now an error that is retried, where it read as an owner that is not
  seeded, a manager that is missing or an account that does not exist yet. (#263)
- **A lost connection no longer puts a seeded user in the domain's Users container.** The user step
  took any error from reading the department's organisational unit to mean that it did not exist.
  (#263)
- **A device whose owner is not seeded is listed, not reported as an error.** `New-ADTestDevice`
  names such devices in `OwnersNotFound`. With `-Tier Core` that is every device with an owner. (#263)
- **The Active Directory README finds every seeded object.** The one filter it gave for "all of them"
  missed the two DNS zones, which are in another partition, and gave no error, so a check after a
  teardown could say that nothing was left while both zones were. It now gives the second search,
  and says how the Group Policy object, which has no tag, is recognised. (#268)
- **The Active Directory vault removal lets `-WhatIf` beat `-Force` by itself.** Its two steps,
  deleting the module's secrets with the vault and resetting the SecretStore, were guarded by
  "`-Force` or `ShouldProcess`", so `-Force` skipped `ShouldProcess` and `-WhatIf` could not stop
  them. `Remove-ADEnvironment` always asked first, so no teardown was affected, but nothing in the
  helper kept that true for another caller. `ShouldProcess` is now the only gate, and `-Force`
  only stops the question, which a direct call without it now asks. (#244)
- **`Remove-ADEnvironment -ResetSecretStore` says that it deletes every secret in the store.** The
  reset empties the SecretStore, which every vault of the user shares, so it also deletes the
  secrets of other modules and tools. The help, the confirmation question, the `-WhatIf` output and
  the console message described only a reset of the configuration to its defaults, and the store is
  left with no authentication, which is not the default. What the switch does is unchanged. (#244)

- **The Okta, Authentik and FreeIPA teardowns ask once.** Answering their one question with yes
  did not end the asking: each then asked again about every object it deleted, often hundreds,
  unless `-Force` was passed or the operator answered "Yes to All". After a yes they now go ahead
  without another question, as the Active Directory, Entra, PingOne and OneLogin teardowns do.
  Because that question is now the only one, it names every type of object the run will delete
  and leaves out the types `-Keep` names: the Okta question used to name only users, groups and
  group rules, and said nothing of the service app the module signs in with. `-WhatIf` still
  deletes nothing, and the help of `-Force` says that an unattended teardown needs it. (#231)

- **`Remove-TestEnvironment -Provider AD -Keep ServiceAccounts` keeps the service accounts.** The
  users sweep searched the whole seed OU, `OU=ServiceAccounts` included, so it deleted every
  seeded service account whatever `-Keep` said, unless `-Keep Users` was passed too. Without
  `-Keep` each service account was deleted twice and counted twice in `UsersRemoved`. The users
  sweep now leaves that OU to the service account step. `-RemoveOUs` also overrode every `-Keep`
  type, because it deletes each OU with its contents and a kept object carries the seed tag; an
  OU that still holds a kept user, service account, contact, computer or group is now left
  standing with a warning, with the OUs above it. (#237)

- **The Active Directory teardown asks about the SecretStore vault only when there is work to do.**
  It put the vault to `ShouldProcess` on every run, whatever the domain held, and only then found
  that there was no vault, so a run under `-Confirm` was asked to remove a vault that did not
  exist. It now looks the vault up first, as the removal itself does, and when there is none it
  says so without asking, unless `-ResetSecretStore` still has the store to reset. (#236)

- **`Remove-TestEnvironment -Provider AD -RemoveOUs` asks only about organisational units it would
  remove.** It put every unit on a fixed list to `ShouldProcess` and looked it up afterwards, so a
  `-WhatIf` preview listed units that do not exist, and units the run leaves standing because they
  hold an object it cannot prove it created or one `-Keep` names, and `-Confirm` asked about them.
  It now looks each unit and its contents up first. A preview shows the warning for a unit that
  stays, as the run does. (#248)

- **`Remove-TestEnvironment -Provider AD -RemoveOUs` leaves an organisational unit it cannot prove it
  created.** An empty unit somebody else made under `OU=Users` or `OU=EdgeCases` was deleted, because
  only the contents of a unit were checked for the seed tag and not the unit itself. A search of the
  contents that failed without stopping also counted as finding nothing foreign. An untagged unit
  now stays, with a warning, and so does every unit above it. A search that fails is reported as an
  error, and nothing is removed on it. (#248)

- **`Remove-TestEnvironment -Provider AD` no longer counts a removal that failed.** A user, device,
  service account, group, password policy or organisational unit whose removal failed with an error
  that did not stop the command was counted as removed, and the result listed no error. Each is now
  reported as an error and not counted, as a contact already was. (#248)

- **`Remove-TestEnvironment -Provider AD` tells a search that failed from one that found nothing.**
  When the DNS server or the search for password policies did not answer, the zones and policies
  stayed in the domain and the result listed no error. Both are errors now, and so is a failed
  search for organisational units, for objects moved out of the seed OU, for a DNS delegation, or
  for the directory object that proves a DNS zone is the seed's. A Group Policy object or DNS zone
  whose removal fails because a file was not found is an error too; it was taken for a module that
  is not installed.
  A failed search for moved objects no longer ends the teardown. The other way round, a domain
  that was already torn down gave up to five errors for a seed OU that is not there, and gives
  none now. (#260)

- **`Remove-TestEnvironment -Provider AD` removes the seeded Group Policy object when the
  organisational unit it was linked to is gone.** Reading the link failed, and the policy was
  reported as an error and left in the domain. (#260)

- **`New-TestEnvironment -Provider AD` says so when it cannot look up a DNS zone in the
  directory.** A failed lookup of an existing zone was reported as a zone that somebody else
  created, and one of a zone it had just created as a warning only. (#260)

- **`Remove-TestEnvironment -Provider AD` no longer says the seeded password policies were moved.**
  Every teardown warned that they sat outside the seed OU and had to be removed by hand, and then
  removed them. The warning now names only an object that really is out of place. (#262)

- **The help of ten Entra seed commands and `Set-EntraLicense` says what `-PassThru` returns.**
  It said each command returned the objects it created. Under `-PassThru` they also return each
  object they found already present, so a second run returns as many as the first, and
  `New-EntraAdministrativeUnit` says which is which in `Created`. `New-EntraDirectoryExtension`
  leaves out an extension Graph does not list back after a run that created one, and
  `Set-EntraLicense` returns every direct assignment it attempted, with `Succeeded` saying
  whether it took. The help of `New-TestEnvironment` says what each Entra step's `Count`
  includes: most steps count the objects found already present, while Users and Devices count
  only what they created and report 0 on a re-run. (#227)

- **`New-TestEnvironment -Provider Entra -WhatIf` no longer writes to the tenant when the objects
  it seeds already exist.** `New-EntraGroup`, `New-EntraGuestUser` and `New-EntraApplication` took
  a group, external identity or application that an earlier run had seeded into their working set
  without asking, and then added its group memberships and placed it in its administrative unit,
  so a preview over an existing lab made changes, and `-Confirm` never asked about them.
  `New-EntraDirectoryExtension` did the same with an extension attribute it found already
  defined, and wrote its values to every seeded user, group and Windows device. Placing objects
  in an administrative unit, adding group memberships, writing extension values and creating an
  extension again after it failed to appear now follow `-WhatIf` and `-Confirm` like every other
  write, with one question for each batch. (#210)

- **`Test-TestEnvironment -Provider AD` passes its membership check when edge cases are seeded.**
  Five groups take "every enabled account", and the seed resolves that rule before the edge case
  users exist, so they never joined; the verifier resolved it afterwards and expected all fourteen
  enabled edge case users in each, failing 70 memberships on every run. No group rule reaches the
  edge cases under `OU=EdgeCases` now, in the seed and the verifier alike, so the edge cases stay
  out of the seeded groups and the two agree. (#225)

- **`Connect-TestEnvironment -Provider AD -Server` and `-Provider Entra -UpnSuffix` ignore the
  whitespace around a value.** A domain controller named with a space around it was reported as
  one that did not answer, and a padded UPN suffix as a domain the tenant had not verified. Both
  are now trimmed, and a value of only whitespace is refused with an error that names the
  parameter, before anything is sent. An empty `-Server` still lets the provider choose.

- **A credential record encrypted with DPAPI is no longer, at random, written unencrypted.**
  The check that DPAPI really encrypted a secret asked whether the result, read as text,
  contained the secret. A real encrypted value did so about once in a thousand times for a
  one-character secret, and the record was then written unprotected with a warning. The
  check now compares the result with exactly what an unencrypted platform returns, the
  secret's UTF-16 bytes written as hex.

- **A message that quotes another error ends that error's sentence with one period.** Twenty-six
  messages, among them a vault that could not be unlocked, a group whose members could not be read
  and a role that could not be assigned, put a period after the quoted text, and most quoted text
  already ends with one, so the reader saw `locked.. SecretStore`. Each now quotes the error
  through one helper that removes its trailing periods, and a contract test refuses the old form
  (#200).
- **The help of `New-OneLoginUser` says where its step runs.** It called the users step the last
  step of a seed; the MFA step runs after it, and its help now says so (#199).
- **Two errors keep the failure that caused them.** When a secret could not be read from a
  SecretStore vault, and when `Connect-TestEnvironment -Provider Entra` authenticated but could
  not read the organisation, the error carried no inner exception and its message ended with
  the type and text of the original failure a second time. Both were built with `New-Object`
  from a message joined with `+`, which binds the message and the inner exception as one
  argument. Every exception, error record and error detail in the module is now built with
  `::new()`, and the contract test that allowed `New-Object` for those three types allows it
  for none. The vault error also quoted the vault's own sentence with a second period after it,
  `...vault.. If the vault is locked`, and now ends it with one (#80).
- **A OneLogin or PingOne credential record that cannot be used says how to replace it.** A
  record with a field missing, a secret that could not be decrypted, a secret stored
  unprotected, or a vault pointer on a machine without SecretManagement told every reader to
  re-run `New-TestServiceApp -Force`. The OneLogin and PingOne records are written by
  `Connect-TestEnvironment -SaveSecret`, and a seeded OneLogin app's secret by
  `New-TestEnvironment -SaveAppSecret`, so that command could not fix them. Each now names the
  command that writes its record; the other providers' messages still name
  `New-TestServiceApp`. A record marked protected with no protected value, a record with no
  secret at all, a vault pointer that names no vault, and a vault that no longer holds the
  secret now say how to write the record again too, where they named no fix (#191).
- **The help of a command names only commands the module exports.** In 58 places `Get-Help`
  named a command that `Get-Command` does not list: `Remove-ADEnvironment` as what removes the
  edge cases and the group policy, `New-EntraEnvironment` and its counterparts in the "Called
  by" line of most seed steps, and a private function in `New-EntraRoleEligibility`. Each now
  names `New-TestEnvironment` or `Remove-TestEnvironment`, with the provider it is connected
  to. Five PingOne pages listed several related commands inside one link, which resolved to
  nothing; each command has its own link. Two pages said their step was the seed's last, and
  each now says where it runs. A contract test reads the help pages, the about topic and the
  README for both (#193).
- **The AD seed counts the passwords the vault took.** Under `-UseSecretStore` the seed read a
  count that the step storing the passwords never set, so `New-TestEnvironment` reported
  `Stored  passwords in vault` with no number, and `New-ADTestServiceAccount` took a vault that
  returned no error to have stored every password. A vault that skipped entries, because a secret
  of that name existed, a password was not a `SecureString` or the write was declined, was
  reported as holding them all, and the warning that passwords were kept nowhere was not
  written. The count is now the number stored, shown as `Stored 3 of 5 passwords in vault`, a
  vault that took only some is reported with the accounts it did not take and why, and the
  warning says how many passwords were lost. A write the vault refuses no longer ends the step
  under `-ErrorAction Stop`: the passwords after it are still stored and the count still returned.
  The result of `New-ADTestServiceAccount` has `PasswordsStored` (#192).
- **The import fails when one of the module's files fails to load.** On PowerShell 7 a file that
  did not parse was reported and skipped, and `Import-Module` returned a module without that
  file's function; Windows PowerShell already failed the import. The loader now stops at the
  first file that fails, on both, with an error that names the file, and a folder it cannot
  read is an error and not an empty folder. (#79)
- **Removing the module releases what each connection holds and clears the module's state.**
  `Remove-Module TestEnvironment` cleared six connections and left the FreeIPA one, whose HTTP
  client keeps its sockets until it is disposed, along with the runtime and every provider's
  constants. It now does what each provider's disconnect does on this machine: the FreeIPA
  client is disposed, the PingOne and OneLogin client secrets are zeroed, and the domain
  controller pin of an AD connection is removed. Then it clears every variable the module added
  to its scope. It makes no request, so a OneLogin access token is not revoked; use
  `Disconnect-TestEnvironment` for that. (#79)
- **A message that tells you to run a command names one you can run.** Seventeen errors, warnings
  and console lines named a command the module does not export. The Okta and PingOne "not
  connected" errors said to run `Connect-OktaEnvironment` and `Connect-PingOneEnvironment`; they
  now say `Connect-TestEnvironment -Provider Okta` and `-Provider PingOne`. The Okta and Entra
  service app messages named `New-OktaServiceApp`, `Get-OktaAccessToken`, `New-EntraServiceApp`
  and `Get-EntraServiceApp`; they now name `New-TestServiceApp`, `Get-TestAccessToken` and
  `Get-TestServiceApp`. The AD edge case summary names `Remove-TestEnvironment`. When
  `New-ADTestServiceAccount -UseSecretStore` could not load the SecretManagement modules or
  found no vault, the warning sent the reader to two private functions; it now names the modules
  to install, and for a missing vault says that no password was stored and which commands store
  them. A contract test reads every message in the module for the name of a command that is not
  exported. (#181)
- **`Get-ADTestPasswordFromVault` names the commands that fill the vault.** When the vault was
  missing, its error told the caller to create it with `Export-ADTestPasswordDocumentation
  -UseSecretStore`, a private function that has no such parameter and writes the plain-text file.
  The error and the help now name `New-ADTestServiceAccount -UseSecretStore`, and
  `New-TestEnvironment -UseSecretStore` after `Connect-TestEnvironment -Provider AD`, and say that
  only the run that creates the accounts fills the vault: against accounts that already exist,
  remove the seed and seed again with the switch, or reset the passwords. (#169)
- **The module loads from a folder whose path holds `[` or `]`.** The root module found its
  function files with a wildcard pattern built on its own path, and `-Path` reads brackets as
  wildcard characters, so such a copy loaded none of them and the import failed with "The term
  'Get-TestRuntime' is not recognized", on Windows PowerShell 5.1 and PowerShell 7. The module now
  passes every path that names one item to `-LiteralPath`, and lists a folder with `-LiteralPath`
  and `-Filter`, so the seed steps of the AD, Authentik, FreeIPA and Okta providers read their
  data from such a folder too, `Remove-OktaEnvironment -RemoveCredentialFile` deletes a
  credential file there instead of reporting it missing and keeping it, and the AD provider writes
  the file of generated service account passwords into an output folder with such a name, where
  the accounts were created and the write failed. (#84)
- **The Entra report says the standing role assignment count is unknown when it could not read
  it, rather than printing a smaller number.** A seeded role whose assignments Graph refused to
  list was noted only under `-Verbose` and counted as none, so `RoleAssignments` could read 0, the
  value that means nobody holds a standing assignment. Each refused role now gets a warning
  naming it, and the count is `$null` (`unknown` on the console), as an unreadable
  `RoleEligibilities` count already was.
- **The Okta console report counts a section that holds one item.** On Windows PowerShell 5.1
  `Get-TestEnvironmentReport` connected to Okta printed `Groups ():` when the org held one seeded
  group, and the same for seeded users and group rules, because a section built from a single
  object had no count. Every section is now held as an array, so the heading reads `Groups (1):`
  on both editions. PowerShell 7 was not affected. (#145)
- **A CSV report is the same file on Windows PowerShell 5.1 and PowerShell 7, and opens in Excel
  with its names intact.** Each section was written with `Export-Csv -Encoding UTF8`, which adds a
  byte order mark on 5.1 only, so a report from PowerShell 7 showed every accented and non-Latin
  name as mojibake in Excel. Every CSV section with rows now starts with a byte order mark and
  has CRLF lines on both editions, and an empty section is still an empty file; JSON and HTML
  reports still have no mark. On PowerShell 7.7 a CSV report
  no longer warns once per section that `-NoTypeInformation` is obsolete: the switch is passed
  only where `ConvertTo-Csv` needs it, which `Get-TestEnvironmentRuntime` now reports as
  `Capability.CsvTypeInformationOptIn`. (#139)
- **The seed data generators run as written on Windows PowerShell 5.1, and write the same files
  there as on PowerShell 7.** Each `Providers\<Provider>\Tools\New-<Provider>TestSeedData.ps1`
  built its default paths from `$PSScriptRoot` in its `param()` block, which 5.1 leaves empty for
  a script run with `powershell.exe -File`, so every one stopped with a `Join-Path` error unless
  both paths were passed. The defaults are now set in the body, and the same fix applies to
  `Tests\Invoke-UnitTest.ps1` and `Tests\Stubs\Update-ADTestStub.ps1`. The OneLogin and PingOne
  generators wrote with `Export-Csv -Encoding UTF8`, which adds a byte order mark on 5.1 only;
  all five now write through one function, UTF-8 with a mark, as the other three already did, and
  the seventeen OneLogin and PingOne data files carry the mark. (#130)
- **Windows PowerShell no longer has its session pinned to TLS 1.2.** The module added `Tls12` to
  `[System.Net.ServicePointManager]::SecurityProtocol` whenever the bit was not set. On a current
  Windows the value is `SystemDefault`, which is 0 and means the operating system chooses, so the
  result was `Tls12` alone: TLS 1.3 was lost for the module and for everything else in the session.
  TLS 1.2 is now added only to a set that names nothing but older protocols, which is the case the
  code was written for. `SystemDefault` is left alone, and so is a session restricted to TLS 1.3,
  which the module used to loosen. `Invoke-TestWebRequest` and `New-FreeIPAHttpClient` call one
  function, `Resolve-TestSecurityProtocol`, in place of their own copies of the decision; the
  third copy, in `New-EntraDeviceCodeToken`, is gone, because both of its requests already go
  through `Invoke-TestWebRequest`. PowerShell 7 was never affected. (#73)
- **Every example in the help and the READMEs can be pasted as written.** Fourteen, the about
  topic's among them, used placeholders such as `-TenantId <tenant-guid>`, which PowerShell reads
  as a redirection and refuses; they now use variables (`$tenantId`) or example hosts, and the
  `Update-TestContainment` example no longer mixes its output into the command. Fifty-seven
  examples in the help of the AD and Okta commands ran their description into the command, so
  `Get-Help` showed the sentence as code; a blank line now separates them. One example of the
  Entra seed-data script named the script by an old name, and one passed a password written in
  the example; it now reads it with `Read-Host -AsSecureString`. A contract test parses every
  example in the READMEs, the help Markdown, the comment-based help and the about topic, fails
  on a command that does not exist, and binds each call to the module or its scripts against the
  real command, so a renamed command or parameter fails there before a reader finds it. (#77)
- **Five Entra seed descriptions are no longer cut off at their first comma.** Four rows of
  `EntraApplications.csv` and one of `EntraDirectoryExtensions.csv` held a comma in an unquoted
  `Purpose`. `Import-Csv` read the text after it as an extra field and dropped it, so the objects
  the seed emits showed half a sentence. The values are quoted now. Every provider's
  seed-data suite, and the suite for the shared people file, now counts each row's fields against
  the header, which is how these were found. (#122)
- **`New-OktaLinkedObject -WhatIf` previews each link and makes none.** The links were made with
  no confirmation of their own, so under `-Confirm` a yes to the definition made every link, and
  `-WhatIf` showed the definition alone. Each link is now confirmed on its own. (#120)
- **`Remove-TestEnvironment -Provider AD` removes the seeded contact without `-RemoveOUs`.** The
  edge case contact is neither a user nor a computer, so no sweep found it, and it was removed
  only when `-RemoveOUs` deleted its OU. Teardown now removes every tagged contact under the seed
  OU, keeps them with `-Keep Users`, and reports them as `ContactsRemoved`.
  `Test-TestEnvironment -Provider AD` counts them on a `Contacts` line, so a contact left after
  a teardown shows. (#226)

### Security

- **Entra, Okta and PingOne no longer follow a next-page link to another host under
  `-ErrorAction SilentlyContinue`.** The module refuses such a link, but that preference stepped over
  the refusal and the next page was requested from the other host with the credential. (#368)

- **Okta teardown no longer deletes a policy, network zone, trusted origin, event hook, group rule
  or user type for its name alone.** Anything named like a seeded object was deleted, so a real
  policy or zone that followed the naming convention went with the seed, and Okta has no undo. Each
  now needs a second proof: a policy and the user type the seed marker at the end of the
  description, an event hook, trusted origin and network zone exactly the address, origin or ranges
  in the seed data, and a group rule that every group it fills is a seeded one. An object with the
  name and not the proof is named in a warning and left in place, also under `-Force`. The report
  lists only proved objects. The seed steps no longer reuse such an object, or overwrite such a
  group rule: they leave it as it is and report an error. The custom attributes are no longer
  written to, or removed from, the schema of a user type that is not the seed's, and no user is
  created on one. Objects that an earlier release seeded are still recognised, the user type by
  the display name and description that release gave it. A seeded zone, origin or hook that was
  edited since is left in place too, and has to be deleted by hand. (#269)

- **`Get-ADTestPasswordFromVault -AsPlainText` frees its copy of the password.** It copied the
  password into unmanaged memory to read it as text and never cleared or freed that copy, so the
  password stayed in the process until it ended. It now reads the password through the same
  helper as the other providers, which clears the copy as soon as the text is read.

- **Okta teardown no longer deletes a linked object definition for its name alone.** It deleted
  `labMentor` whenever the org had a definition of that name, and deleting a definition removes
  every link made with it, on every user. The seed now creates the relationship under the prefix,
  as `zztestLabMentor` and `zztestLabMentee`, with the seed marker on both descriptions; teardown
  deletes only a definition that carries both, and names any other with a seed-data name in a
  warning and leaves it. The seed refuses an existing definition of its names that is not proved
  to be its own, and the Okta report lists only the seed's definitions. A `labMentor` definition
  that an earlier version seeded is left in place by teardown and has to be deleted by hand. (#120)

## [1.5.0] - 2026-09-29

### Added

- **A seventh provider: OneLogin.** Seeds four custom user fields, 321 people, four roles, five
  office groups, two security policies, five apps with two app rules, two API authorization servers
  with their scopes, claims and seeded clients, two user mappings, a disabled Smart Hook, a disabled
  self-registration profile and pre-enrolled MFA factors where the account offers them into one
  OneLogin account through its API as an
  API credential, reports on them, verifies them against the seed data, repairs them and removes
  them again. `Connect-TestEnvironment -Provider OneLogin -Subdomain <account>` takes the bare name,
  the host or the portal URL; `-SaveSecret` writes the credential through the shared record writer
  and `-UseStoredCredential` reads it back; `Disconnect-TestEnvironment` revokes the token, which
  otherwise lives ten hours. `New-OneLoginCustomAttribute`, `New-OneLoginRole`,
  `New-OneLoginGroup`, `New-OneLoginPolicy`, `New-OneLoginApp`, `New-OneLoginAppRule`,
  `New-OneLoginApiAuthorization`, `New-OneLoginMapping`, `New-OneLoginSmartHook`,
  `New-OneLoginSelfRegistration`, `New-OneLoginUser` and `New-OneLoginMfaFactor` build one object
  type at a time. Every person carries the directory identifiers a synchronised account would -
  sAMAccountName, user principal name, distinguished name, member_of, external id, phone - and one
  person is locked.

  It is built to be run against an account real people sign in to. A OneLogin role, group and
  mapping carry nothing but a name, so each is proved by what it holds: a role or group by having
  at least one member and nothing but seeded people (and, for a role, seeded apps) in it, a mapping
  by the seed-tag condition and roles that are themselves proved. A prefixed role holding one real
  person, or an empty one, is left alone and reported with the reason. People are proved by the tag
  in a custom field the seed creates and the prefix on the username; apps by the tag in the
  description and the prefix on the name, as are API servers and the sign-up profile; a policy by
  the seeded groups using it, an app rule by its seeded app, and a Smart Hook by a marker line first
  in its code. Teardown proves everything before deleting anything, and `-Keep` keeps whatever the
  kept type is proved by and says so.

  Safety properties with no parameter: every seeded mapping carries a condition that the seed-tag
  field holds the tag, with match all, so an enabled mapping can act on seeded people and nobody
  else; no role or group is created that nobody being seeded will hold; no app's client secret is
  kept; and every id the seed sends is one it created or proved, so no real person is added to a
  role or group, given a manager or made one. An app's client secret, which OneLogin shows only on
  create, is dropped unless `-SaveAppSecret` asks for it: then the two confidential apps' secrets are
  kept through the shared record writer (DPAPI, or the SecretStore with `-UseSecretStore`),
  `Get-OneLoginAppCredential` returns them as credentials, the report shows which apps have one, and
  teardown deletes each with its app and any whose app is gone. Nothing seeded reaches anything real, and nothing real
  is pulled into the seed: the Smart Hook is always disabled and gated on a seeded role; the
  sign-up profile is always disabled, moderated, lab-domain only and given no default role or group;
  a policy is never the default and lands on seeded groups only; only seeded apps are clients of the
  seeded API servers; an app rule sits on a seeded app, names seeded roles and has a fixed action; no
  MFA factor is turned on for the account, and one is enrolled verified on seeded people only; and
  every directory identifier is under the prefix or the lab domain, with phone numbers in
  555-0100 to 555-0199, so nothing joins to a real account. Devices and risk rules are not seeded:
  OneLogin has no API to create a device, and a risk rule cannot be scoped to seeded people.

  The seed data is sized to a OneLogin trial - five roles with Default among them, five apps, twelve
  user licences with the owner among them - and built around what OneLogin does without an error,
  each found against a live trial: a person is approved only while a licence is free and is
  otherwise made Unlicensed while the create answers as if they were approved; a role grant is kept
  only for an approved person whose status is Active, Suspended, Locked, PasswordExpired or
  AwaitingPasswordReset; a rejected person is kept out of groups too; Unactivated and Unapproved do
  not stay put, nor does a Locked status sent as a status, so the locked person is locked through
  the lock call; a role grant becomes visible seconds or minutes after it is answered, and sometimes
  only when sent again; and a user listing leaves the custom fields out unless they are asked for by
  name. So ten people are
  Approved, every Bulk person is Unlicensed on purpose and spends no licence, roles go only to people
  who can hold them, the users step reads the people back and names anyone left unlicensed, and it
  waits until every role grant it sent is visible. The shared people carry exactly the shared names,
  including the writing-system cohort, and a 5.1 round trip of every Core name came back identical by
  codepoint.

  Verified live against a trial from both editions: a full seed of every object type in 1 minute
  47 seconds on Windows PowerShell 5.1 and 5 minutes 49 on PowerShell 7 (OneLogin was slower to
  show role grants that run), all 23 verification checks passing, and a teardown of 347 objects in
  about two minutes that left nothing behind.

### Fixed

- The module help page listed no PingOne command; it lists the six now, beside the OneLogin ones.
- The manifest's ReleaseNotes carries the current release only, with a link to this changelog.
  It had gained a paragraph every release and reached 12699 characters, over the Gallery's 10600,
  so the first upload of 1.5.0 was refused and nothing was published under it.
  `Publish-Module.ps1` now refuses a manifest over either Gallery length limit before it stages,
  and a contract test fails a pull request that would reach one.

## [1.4.0] - 2026-09-19

### Added

- **The module detects which PowerShell it is running on, once, and uses what that one can
  do.** Windows PowerShell 5.1 stays, because a freshly built domain controller has nothing else;
  the REST providers are better served by PowerShell 7.4. `Get-TestRuntime` in Core reads the
  edition at import and detects each capability on the cmdlet that has it - a parameter that
  exists on `Invoke-WebRequest` is one that works, whatever the build - and everything that
  differs by edition reads that object instead of testing `$PSVersionTable` for itself, which
  seven places used to do. `Get-TestEnvironmentRuntime` shows the decision: Edition, Version,
  Platform, the capabilities found, what the HTTP layer does with them, and which PowerShell is
  preferred - 7.4 or later for every provider, with 5.1 supported for the domain controller -
  said in the object so a run on the slower edition sees it without reading the help.

  What differs today: on PowerShell 7 a failed response is asked for with `-SkipHttpErrorCheck`
  and its body read like any other, and TLS is left to negotiate; on Windows PowerShell the
  cmdlet throws and the body is read once from the exception's response stream, and TLS 1.2 is
  added. HTTP/2 is not requested: `-HttpVersion 2.0` was tried on PowerShell 7 and a core-tier
  PingOne seed measured 25 seconds with it and 25 without, twice each, and a capability that
  changes nothing is noise. Either way a provider now receives one error shape - an integer
  `Response.StatusCode`, a `Response.Headers` table with each value one string, the body in
  `ErrorDetails` - so the four `Get-<Provider>ErrorDetail` helpers no longer read a stream and the
  retry loops read one header table on both editions. A transport failure with no response
  propagates untouched. Verified live against PingOne from both editions: the same 404 and the
  same validation refusal, word for word, and the headers present on both.

  What was tried and not kept: moving the Active Directory user and device steps from
  `Start-Job` onto the runspace pool. Measured on the lab domain controller, the users were
  created in 10 seconds instead of 28 and then 270 of 310 manager assignments failed with
  "invalid enumeration context", and the device step took five and a half minutes instead of 33
  seconds with 148 failures: the RSAT module keeps one ADWS session per process, and runspaces in
  one process trample its enumeration contexts. The steps stay on a process per batch, and
  `CLAUDE.md` says why.

## [1.3.0] - 2026-09-14

### Added

- **A PingOne SSO provider.** Seeds the directory and application objects of one PingOne
  environment through the platform management API, reports on them, and removes them again. It
  connects as a worker application with a client id and secret, and `-SaveSecret` keeps the
  secret for later runs.

  What it creates, reports and removes: five custom user attributes, STRING and JSON, one of them
  carrying the seed tag; four populations, one deliberately empty; 319 users, nineteen
  hand-designed and 300 generated, including Han, Cyrillic, Greek, Arabic, Devanagari and a
  decomposed name; eleven groups, nested three deep, two dynamic by filter and one scoped to a
  population, with 447 static memberships; two resources with four scopes; and six applications
  across OIDC web, single-page with PKCE, native and SAML, one of them disabled, with five
  restricted to seeded groups and three granted scopes.

  What it does not touch: sign-on, password, MFA, FIDO2, Verify, risk and flow policies; identity
  providers, agreements, roles, certificates, keys and custom domains; notifications, themes,
  forms and branding; gateways, provisioning and webhooks; the environment itself and its default
  population; PingOne's own applications and built-in resources; any object it did not create;
  and the worker application it authenticates as.

  Teardown enumerates the seeded populations. A PingOne user has no description field, so the tag
  lives in a custom attribute on every user, which still proves ownership of a user moved out of a
  seeded population by hand. Every other object needs both the tag in its description and the
  prefix on its name, and PingOne's own applications and resources are refused by type. No seeded
  population is ever made the default and no public client is created without PKCE, and neither
  has a parameter. Teardown confirms once in the body of the command, treats a session that cannot
  answer as a refusal, and lets -WhatIf beat -Force.

  Verified against a North America trial sandbox from Windows PowerShell 5.1 and PowerShell 7: a
  full seed in under four minutes with every step succeeding, every name stored byte for byte from
  both editions, -Force -WhatIf removing nothing, and teardown removing all 358 objects with no
  errors and leaving the environment as it was.

- **CI runs the unit suite under Windows PowerShell 5.1.** The desktop job only imported the
  module and checked its exports, so a test could pass on 7 and fail on the edition the module
  also targets, and the encoding faults 5.1 alone produces were checked by hand. The job now
  installs Pester and runs the whole suite there, shuffled, against the generated stubs alone.

- **Active Directory group membership rules are data.** Each row in `ADSecurityGroups.csv` with
  `AutoAssignment` set now carries its rule: `MemberFilter`, an Active Directory filter over the
  seeded users; `MemberSource`, `DeviceOwner` for the groups filled from who a computer is managed
  by; and `MemberLimit` for the small administrative groups, chosen by account name so the same
  people are picked every run. `Resolve-ADTestGroupMember` is the one place a rule is read, and it
  is unit-tested; the rules were a 68-branch regex switch on group names inside a background job,
  which no test could reach. Two rules never fired because their group names did not match their
  branch: `Test Remote Desktop Users` now gets the members its criteria describe, and
  `Laptop Users`, for which the device data has no laptops, is deliberately empty and says so. Six
  rules now follow the criteria text on their row where the code had drifted from it, among them
  `Sales Management`, which the switch filled with the whole Sales department, and `File Share
  Users`, which admitted contractors. Membership runs in process rather than in background jobs,
  so `-BatchSize` and `-ThrottleLimit` are gone from `New-ADTestSecurityGroups`; a full seed on
  the lab domain controller takes about two and a half minutes rather than two. Verified live:
  5,646 memberships reported and 5,646 held, every one an account the seed created.

- **The unit suite imports the module once per run.** Every one of the 111 test files forced a
  fresh import in its BeforeAll and removed the module in its AfterAll, at about 190 ms each: a
  quarter of the run on a workstation. A file now imports the module only if it is not loaded and
  leaves it loaded. State one file leaves behind is visible to the next, which the shuffled CI run
  catches with a seed to replay; the contract suite still forces a fresh import, because it asserts
  what a freshly imported module looks like. About 60 seconds on a workstation rather than 80.

- **One file for the shared people, and churn-free membership sampling.** The nine people written
  in other writing systems, and the nine core people every provider seeds, had their names typed
  into four generators. `Core/Data/SeedPeople.csv` is now the one place those names live; each
  generator reads it and keeps only what is its own. It already caught one drift: Owen Fitzgerald
  in Entra and PingOne was Orla in Authentik and FreeIPA, and is Owen everywhere now.
  `SeedPeople.Tests.ps1` pins the file's codepoints and reads every provider's users file against
  it. The groups nothing in the AD data decides are sampled by the hash of the group with each
  person rather than by position in a pool, so adding one person no longer rewrites every sampled
  membership in every provider; the sampled memberships move once, with this change.

- **One credential record.** Every provider that keeps a durable credential wrote and read its
  own record with its own copy of the same code: Okta, Authentik and FreeIPA each had an export,
  an import and a path helper, Okta carried private copies of the Core protect helpers as well,
  and PingOne and Entra each created the credential folder their own way. `Get-TestCredentialRoot`
  now creates and restricts the folder once, `Export-TestCredentialRecord` and
  `Import-TestCredentialRecord` write and read the record once - the protected secret or the vault
  pointer, UTF-8 with no byte order mark, folder and file restricted to the current user, a record
  that lies about its protection refused - and each provider's export and import name only the
  fields its record carries. The record files themselves are unchanged, so existing bootstraps
  keep working. Nine provider files became thin wrappers and three were removed.

- **One HTTP call.** Every REST provider's request function, and the Entra and PingOne token
  endpoints, now go through `Invoke-TestWebRequest` in Core, which is the one place the body is
  sent as UTF-8 bytes, the response is decoded from its raw bytes, TLS 1.2 is added on the Desktop
  edition and the progress bar is suppressed. Those four things were copied into four request
  functions and three token requests, and the PingOne provider shipped without them because it
  was written from scratch. A provider's own function now adds only its base URI, authorization,
  paging shape and error handling.

- **Verification is a command.** `Test-TestEnvironment` compares what the connected provider holds
  with the seed data and returns one object for every provider: every seeded user, group and other
  named object present and found the way teardown finds them, nothing the module owns that the data
  does not describe, every name equal to the data by codepoint, and every membership the data lists
  or its rules define in place. Names are compared ordinally rather than with `-eq`, which calls a
  decomposed and a precomposed name equal, so the fault the PingOne provider once shipped - accented
  names stored as U+FFFD while the service accepted every request - is caught by one command after a
  seed. Memberships are judged on what is missing only, because dynamic groups, group rules and
  automember rules add members the data never lists; object types whose count depends on a licence,
  or whose rows do not map one to one onto objects, are counted without a verdict. `-SkipMembership`
  skips the membership reads, which are the expensive part, and `-Quiet` returns the object alone.

  Verified live with `Verify/Invoke-LiveCycle.ps1`, seed then verify then teardown then verify again:
  Active Directory (311 users, 25 service accounts, 688 computers, 90 groups, 5,687 rule-defined
  memberships), Authentik (330 users, 98 groups, 9 applications, 3,886 memberships), FreeIPA (355
  users plus one staged and one preserved, 102 groups, 413 hosts, 3,917 group and 817 hostgroup
  memberships) and PingOne (330 users in 4 populations, 11 groups, 6 applications, 2 resources, 464
  memberships) each passed every check after the seed and held nothing of the module's after
  teardown. Entra reported the lab tenant as it is: every user, group, application and membership
  present and every name matching, 694 devices the tenant's permissions refused and three of four
  guests uninvited, which is the report this command exists to give. The first FreeIPA run caught
  the verifier prefixing logins the seed never prefixes, and that is why each provider's suite builds
  its fixture from the seed files by the seed's own rules.

  Each provider implements `Test-<Provider>Environment` behind the dispatcher, and a contract test
  holds every provider folder on disk to it. The Active Directory verifier evaluates the membership
  rules over the seeded directory the way the seed does and compares the result with what each group
  holds. `Verify/Invoke-LiveCycle.ps1` runs seed, verify, teardown and re-verify against a live lab
  through the exported commands alone; nothing under `Verify/` ships.

- **One report shape and one file writer.** Every provider's report now takes the same three
  parameters - `-OutputFormat Console|JSON|CSV|HTML`, `-OutputPath` and `-PassThru` - and returns
  the same object: `Provider`, `Target`, `GeneratedOn`, the provider's own facts, `Counts` (one
  number per section), `Sections` (the names in render order) and one property per section.
  `Core/Export-TestEnvironmentReport.ps1` writes the three file formats for all six, as UTF-8: JSON
  is the whole object, CSV is a folder with one `<Provider>Lab<Section>.csv` per section, an empty
  file for an empty section, and HTML is one page with a heading and a table per section, with a
  multi-valued column joined and a nested object written as compact JSON rather than as
  `System.Object[]`. The PingOne report gains the three file formats it never had. A contract test
  holds every provider folder on disk to the three parameters and the format set.

- **One name for connecting with a stored credential.** Every provider that stores a credential
  answers to `-UseStoredCredential` as well as its own switch: `-UseSecretStore` on Entra,
  `-ServiceApp` on Okta, `-ServiceAccount` on Authentik and FreeIPA, `-UseStoredSecret` on PingOne.
  The alias is mirrored through `Connect-TestEnvironment`, so a script that reconnects to whichever
  provider it is handed can use the one name. A contract test pins the alias on every provider but
  Active Directory, which stores nothing.

- **The Entra connect reads the tenant's licences once.** `Get-EntraCapability` reads the subscribed
  SKUs at connect time and records on the connection whether the tenant holds Entra ID P1 and P2
  (or Governance). `New-EntraEnvironment` then skips the Conditional Access step without P1 and the
  role eligibility step without P2, once, with one message naming the licence and the step, instead
  of nine policy refusals and three eligibility warnings that each said the same thing in Graph's
  words; each skipped step carries its `Reason` in the result. `-IncludeUnlicensed` attempts them
  regardless, and a tenant whose SKUs the app cannot read gets every step as before. The report and
  the verifier stop asking for eligibilities a tenant without P2 cannot hold, so the one read Graph
  refuses is never made.

- **The Authentik seed and teardown work several objects at a time, and the FreeIPA seed sends
  its objects in batches.** Authentik has no batch endpoint and answers in about a second per call,
  so `Invoke-TestParallel` in `Core/` runs a block over many items on a pool of four runspaces that
  have the module loaded - the mechanism `ForEach-Object -Parallel` is built on, available on
  Windows PowerShell 5.1 - and `New-AuthentikUser` and the teardown's per-type sweep use it; the
  groups sweep keeps one worker, because a group goes before the group it nests under. A worker
  runspace has the module's functions and none of the session's state, and a contract test
  refuses a `$script:` read inside a worker block. Measured on the lab instance: the seed went
  from about eight and a half minutes to six and a quarter, the teardown from seven and a half to
  four and a half.

  FreeIPA's JSON-RPC `batch` method carries many commands in one request, and `Invoke-FreeIPABatch`
  sends the 357 users, 413 hosts and 836 DNS records fifty to a request instead of one call each,
  with one answer per command in order: a command the realm refuses fails alone, one whose error
  name the caller expected is ignored, and a request the realm could not take fails every command
  in it with the same message, so nothing goes unanswered. Each row is still decided, confirmed
  and reported one at a time; only the sending is shared. Measured honestly, it bought less than
  hoped: the seed went from about thirteen and a quarter minutes to under twelve, because the
  realm's own work per user - the private group, the memberof plugin - is most of the time, not the
  round trip. The batching stays because it is the right shape and it is what a faster realm would
  reward; the number is what the lab measured.

- **`Compare-TestEnvironment` compares the people two connected providers hold, the way a
  hybrid identity match would.** The seed puts the same people into every directory it knows so
  that identity matching across two of them can be tested; this reads the seeded people from two
  providers connected in the same session and reports how they line up. People are matched by login
  key first - the login with the provider's additions stripped, so jnino is jnino everywhere the
  shared logins are kept - and then by display name, folded for case and Unicode normalisation,
  because the Active Directory data logs its people in as first name and initial and agrees with the
  others only on the names. What matches in neither way is reported as only on one side and is not a
  fault, because the providers hold deliberately different populations. For every matched pair the
  names are compared by codepoint - display names where both providers keep one, given name and
  surname where both keep only those, never a stored display name against a composed one - and a
  name that differs is the one finding the command judges; a decomposed José in one directory and
  a precomposed one in the other is found by the folded match and then reported as differing. The
  enabled state is compared and reported without a verdict, because the seed hangs different states
  on the same person on purpose. Each provider implements `Get-<Provider>IdentitySnapshot`, and a
  contract test holds every provider folder on disk to it.

  Verified live from one session against the lab tenant and the PingOne sandbox, seeded together:
  329 people matched by login key, none left to match by name, 328 names compared as given name
  and surname with none differing, one account only in PingOne, no enabled state differing, and
  the same answer with the providers the other way round. The tenant compared on the parts
  because the environment stores no display name, which is why `Get-EntraSeededObject` now selects
  the given name and surname.

- **`Repair-TestEnvironment` puts back what verification found missing.** It runs the verifier,
  works out from the failed checks which seed steps own the missing objects, re-runs those steps
  alone through the provider's orchestrator - every step is idempotent, so what exists is reused -
  and verifies again. Each provider says in its `Initialize.ps1` which step owns which check and
  which steps run alongside any repair (the units and the containment pass on Entra, the OU
  structure on Active Directory), and a test holds every map to covering every check its verifier
  judges, read from the verifier's source, so a check cannot be added without saying which step puts
  it back. What is there that the data does not describe is reported and left alone; removing an
  object the module owns stays teardown's job. `-WhatIf` names the steps and runs none.

  Verified live against the PingOne sandbox: the environment was seeded, two users were deleted
  and one pulled out of a group by hand, and verification reported two users and five
  memberships missing. `-WhatIf` named the users step alone; the repair re-ran it, and the
  second verification passed with all 319 users present. Teardown then found nothing left.

- **Every shared person exists once in every provider.** The Active Directory data logs the
  eleven people written in other writing systems in under logins of its own - `josen` for
  `jnino`, `zoem` for `zmueller` - and the four generators mapped those rows across as bulk
  people beside the core rows that already carried them, so Entra, Authentik, FreeIPA and PingOne
  each held the same eleven people twice under two logins. The generators now recognise a shared
  person by name, skip the AD row, and remember it under the shared key so a bulk person managed
  by one of them still points at them. Each of the four bulk tiers is 300 people rather than 311:
  318 Entra users, 319 Authentik and PingOne users, 346 FreeIPA users. The Active Directory data
  keeps its own logins, which is why `Compare-TestEnvironment` matches it by name.

- **`-Tier` means the same thing on every provider.** Entra, Authentik, FreeIPA and PingOne
  already took `-Tier Core` for the designed people and `-Tier Bulk` for the generated volume,
  and Active Directory and Okta took nothing, so a script written for one provider failed on the
  other two. `ADUsers.csv` now carries a `Tier` column, Core for the eleven people every provider
  holds and Bulk for the three hundred generated, and `New-ADTestUser` and `New-ADEnvironment`
  take `-Tier` to seed one tier or both; a manager left out by the tier is not set rather than
  reported missing. `OktaUsers.csv` carries the column too, every row Core, because eight
  designed people leave no room for volume, and `New-OktaUser` and `New-OktaEnvironment` accept
  `-Tier` so the same call runs everywhere. The seed-data tests pin both files.

### Changed

- **`New-ADEnvironment` runs its steps from a table.** The eight steps were eight copies of the
  same forty lines, and the order they run in - the part of the orchestrator that matters - had
  to be inferred from four hundred lines of try/catch. They are now declared as data in
  dependency order, the way the Entra and Okta orchestrators declare theirs, and one loop
  announces, gates, runs and records each of them. Nothing observable changed: the same
  `ShouldProcess` targets, the same step results under `Operations`, the password policy and DNS
  steps still judged on the errors they collect, the deny-logon policy still right after the
  service accounts and only when they succeeded, and the vault or the password file still
  written for the service accounts. One message did: a step not attempted because the domain
  controller stopped answering now says so, where it used to say "skipped as requested".

- **The Entra report takes the shared parameters.** `-Format` and `-Path` are kept as aliases of
  `-OutputFormat` and `-OutputPath`, so an existing call binds. `-Format Object` is gone: `-PassThru`
  returns the object, for every provider. A file format requires `-OutputPath` rather than defaulting
  to a file in the current directory, writes nothing to the pipeline, and its CSV is now a folder of
  one file per section rather than one file of Type, Name, Detail rows. The console format prints
  rather than returning its text. `Counts` holds one number per section; the guest, service
  principal, role assignment and role eligibility counts are properties of their own, and an
  eligibility count the tenant refused to give is `$null`, not zero.

- **The Active Directory report writes through the shared writer.** The three private writers it
  had - fifteen hundred lines that exported whole `ADUser` objects and named their files differently
  from every other provider - are gone. Each object is projected to the columns the report shows,
  the report reads only those properties rather than every property of every object, `-OutputPath`
  is required for a file format rather than defaulting to a timestamped name, and the `-PassThru`
  object is the shared shape, so `Users`, `ServiceAccounts`, `Devices`, `Groups` and `GroupMembers`
  replace `TestUsers` and friends and `Counts` replaces `Summary`.

- **The Okta report's CSV export covers every section**, eleven files rather than six, named
  `OktaLab<Section>.csv`, so `OktaLabGroupRules.csv` and `OktaLabCustomAttributes.csv` replace
  `OktaLabRules.csv` and `OktaLabAttributes.csv`. Its HTML headings carry the section name and
  count like every other provider's.

### Fixed

- **The Active Directory report counted a group of one member as empty on Windows PowerShell.**
  A single object returned by `Get-ADGroupMember` has no `Count` there, so `MemberCount` read as
  zero for every group with exactly one member. Found by the report's new suite on 5.1, which is
  why the suite runs on both editions.

- **The Active Directory group step added accounts it did not create to seeded groups.** Every
  membership query searched the whole domain rather than the seed's own OU, so a group such as
  Email Users took in every enabled account in the domain. A live run added twelve real accounts,
  Administrator among them, to seeded groups 108 times; on a production domain it would have
  added everyone. Every membership lookup, and the manager lookup in the user step, is now scoped
  to the seed's root OU, and `SeedLookupScope.Tests.ps1` fails on any search in those jobs that is
  not.

- **The Active Directory membership count was inflated.** A group whose name matches two
  membership rules collected the same people twice, and each duplicate was counted as another
  member added, so a seed reported 6,274 members added for 6,078 memberships. Members are now
  de-duplicated before they are added, and an account that is already a member is no longer
  counted as an addition. Two device-owner groups, Mobile Device Users and Laptop Users, looked up
  their owners in a way that cannot take a search base, and are fixed with it.

- **The Active Directory manager count was still undercounted.** The fix to the user and device
  counters in 1.2.0 missed the manager step, which took the same two readings of its job list.
  Two runs over 311 users, 310 of whom have a manager, reported 220 and 160 managers set. The
  membership step waited on every job in the session rather than its own, and stopped waiting
  once nothing was Running, which a job that had not started yet also satisfies. Both now take
  one reading of their own jobs.

- **Active Directory teardown printed a total lower than its own lines.** The total left out the
  password settings objects, DNS zones and Group Policy object, so a full teardown listed 1,120
  removals and printed a total of 1,114.

- **`New-TestEnvironment -PassThru` on Active Directory returned no detail for four steps.** The
  organisational units, users, devices and groups steps were called without `-PassThru`, so their
  results in the returned object were empty.

- **The Active Directory zone lookup searched the forest DNS partition under the wrong root.**
  A forest-replicated zone lives under `DC=ForestDnsZones,<forest root>`, and the lookup built
  that path from the connected domain's DN. The two are the same in a single-domain forest, which
  every lab so far has been, so it looked right; in a child domain it would have missed every
  forest-replicated zone, and a zone of the seed's name replicated that way would have read as
  missing rather than as somebody else's. The connection now records the forest root from
  `Get-ADDomain`, and the lookup searches the forest partition under it.

- **Every remaining Active Directory lookup by display name is scoped to the seed OU.** A
  device's assigned user, a service account's manager, a group's owner, the groups a nesting
  names, the group a password policy applies to and the edge-case delegate group were each found
  by name across the whole domain, so a real account or group that shared a name with a seeded one
  could have been linked to a seeded object. Each search now runs under the seed's root OU, and
  `SeedLookupScope.Tests.ps1` fails on any lookup of a user or group by display name in the seed
  steps that is not, inside a job or outside one; the only domain-wide search left is the check
  that a sAMAccountName is free, which has to be. Verified live: every device owner, group owner,
  service account manager and password policy subject the seed wrote points inside the seed OU.

- **The Active Directory seed attempted the deny-logon Group Policy after the service accounts
  step failed, and under -WhatIf.** The policy names the accounts that step creates, so it ran
  with nothing to name. It now runs only when the accounts step succeeded.

- **Three PingOne teardown tests hung a real terminal.** They expected the host to be unable to
  answer the teardown prompt, which is true under a CI runner and false in a developer's
  terminal, where the suite sat waiting for someone to type. The one teardown question every
  provider asks now goes through `Confirm-TestTeardown`, which reads a session that cannot answer
  as a refusal, and the tests mock its answer instead of relying on the host.

- **Three credential tests passed only because of what ran before them.** The FreeIPA and
  Authentik credential suites wrote a record into a folder that an earlier test in the file had
  created, so under a shuffled run order they failed on a missing folder. Each test now starts
  from a profile with no record folder and creates what it writes into. CI now runs the suite
  shuffled with a fresh seed each time and prints the seed, so an order dependency fails there
  and can be replayed.

- **The Okta seed numbered its steps from 0 to 11**, while its help numbers the same twelve steps
  from 1 to 12.

Verified live against the lab domain under Windows PowerShell 5.1: the seed reported 311 users,
688 devices, 310 managers set, 5,969 members added and 42 nestings, the directory held exactly
those, no account outside the seed was a member of any seeded group, and teardown's total equalled
the sum of its lines.

### Documentation

- **Claims checked against the code and the live labs.** Timings now say what the last measured
  runs took: the Entra seed about seven minutes and its teardown about two, the Authentik seed
  about six and its teardown about four and a half, the FreeIPA seed about twelve and its teardown
  about eight, and the unit suite
  about a minute and a half on a workstation. The test suite README no longer says the 5.1 CI job
  runs the suite, which it does not; it imports the module and checks its exports. The module
  README's shared-people and teardown paragraphs name every provider they apply to, and the Okta
  row counts eleven object types.

- **Counts brought into line with the seed data and the live labs.** The provider table in the
  module README gives each provider's object and type counts as they are now, and names six
  providers. The Entra README's sample report, containment listings and core tier count include
  the guests and the writing-system people; three live measurements taken when the seed held 305
  users say 305 again instead of a count nobody measured. The Active Directory README lists 33
  organisational units rather than 43, 5,969 memberships rather than 5,685, and the Group Policy
  object it was missing. The Authentik, FreeIPA and Entra help pages give the current core and
  application counts, and the Entra Conditional Access page describes eleven policies, one of them
  disabled, rather than eight report-only ones. The about topic covers PingOne, and the test
  suite README lists the PingOne suites.

## [1.2.0] - 2026-09-12

### Added

- **Seed data covering writing systems beyond the Latin alphabet.** Every provider's people were
  accented Latin and nothing else, so the only string bugs the seed could find were the ones
  Latin-1 exposes. Nine new people now carry Han with an ideographic space that is not U+0020, a
  surname above the basic plane where one character is two UTF-16 units, Cyrillic homoglyphs a
  duplicate check made by eye cannot see, Greek with its positional final sigma, right-to-left
  Arabic, a decomposed name that renders identically to an existing precomposed one, a Turkish
  dotless i, an eszett that upper-cases into two characters, and Devanagari combining vowel
  signs. They are hand-designed core rows in the Entra, Authentik and FreeIPA providers and real
  people in the Active Directory directory, with six more in AD alone so the same writing systems
  appear at bulk volume in every provider that maps from it. Every login stays plain ASCII: the
  key becomes a mailNickname, a userPrincipalName, a POSIX username or an API path, and the
  script belongs in the display name, which is where a real directory keeps it. Okta is capped at
  eight users by its licence and cannot take the cohort, so its one Japanese person is now written
  in kanji rather than romaji, as she now is in every other provider.

  Contract tests under each provider pin all of it - the five scripts, the decomposed name, the
  astral surname, the ideographic space and the ASCII logins - because the previous coverage was
  lost to exactly the kind of tidying these rows invite. The decomposed name is built from
  codepoints in the generators rather than typed, since an editor that normalised the file on save
  would erase the case without changing a visible character.

  Counts move with it: Active Directory 296 users to 311, Entra 305 to 329, Authentik 306 to 330,
  FreeIPA 333 to 357. Bulk group membership and contractor flags shift as a side effect, because
  the generators pick those by indexing into a pool whose size changed.

### Fixed

- **A refused confirmation did not stop an Active Directory teardown.** The guard read the
  operator's answer and, on anything other than CONFIRM, returned from `begin{}`. A `return`
  there ends the begin block and nothing else, so `process{}` ran and deleted the whole
  environment regardless. A live run printed "Operation cancelled by user", removed all 1,120
  seeded objects, reported no errors and handed back `Cancelled = $true`. Unattended it was worse:
  `Read-Host` reads EOF, never matches CONFIRM, so every non-interactive teardown took the
  cancelled path and deleted anyway. The decision is now recorded and enforced in `process{}`,
  the flag is reset per call so a cancelled run cannot cancel the next one in the same session,
  and `Cancelled` is present on both result shapes so a caller can branch on one key. A
  cancelled run now emits its result only under `-PassThru`, like a completed one. **An
  automated teardown must now pass `-Force`**, which was always the documented bypass.

- **The Active Directory batch counters undercounted, badly.** Seeding took two readings of the
  background job list: one to decide what to receive, and a second, later, to decide what to
  keep. Any job that finished between the two readings was no longer "not Completed", so it was
  dropped from tracking without ever being received, and its tally vanished while its objects
  sat in the directory. A live run reported 176 of 311 users and 569 of 688 devices created,
  with none skipped and no error raised. One reading is now taken and the same jobs are
  received, removed and untracked; verified live at 311 of 311 users and 688 of 688 devices.
  Jobs ending Failed or Stopped are drained too: they were never Completed, so the old loop
  neither received nor removed them and `while (Count -gt 0)` could not end.

- **Service account creation failed at random, about one seed run in three hundred.** Windows
  password complexity does not only count character classes: it also refuses any password
  containing the account's sAMAccountName, or a token of its display name three characters or
  longer, split on comma, full stop, hyphen, underscore, space, tab and hash. Active Directory
  reports that as "The password does not meet the length, complexity, or history requirement of
  the domain", naming none of the three, so it reads as a weak generator rather than a password
  that happened to spell a word in the account's own name. The seed prefix puts the token TEST
  on every account it creates, and several service accounts carry a three-letter word of their
  own - Web, SQL, API, CRM, ERP, Dev, Log - which is the length most likely to appear by chance
  in sixteen random characters. Measured across sixty thousand generated passwords, that refused
  about one run in three hundred, with `svc-webapp` joint-first for likelihood, which is the
  account that failed. `New-TestPassword` now takes `-NotContaining` and discards any candidate
  holding a forbidden substring, and `Get-ADTestNameToken` derives the tokens the way Windows
  splits them. Confirmed against a live domain: a password containing `Web` or `TEST` is refused
  on a seeded account and one containing a two-letter fragment, or a token belonging to a
  different account, is accepted.

- **A refused service account left a passwordless account behind.** `New-ADUser` creates the
  object before it sets the password, so a password the domain rejects leaves the account in
  place with none. The existence check at the top of the loop then skipped it on every later
  run as already made, so it stayed passwordless and unreported permanently. Anything the step
  half-creates is now removed, and only when it carries this module's seed tag.

- **Entra teardown left behind any user in a role-assignable group.** Deleting such a user is
  refused with `Authorization_RequestDenied` whatever permissions the caller holds. Deleting the
  group lifts it, and teardown already removes groups before users, but the lift is not
  immediate and the last groups go moments before the users step starts. Measured against a live
  tenant: the same delete succeeds about twenty seconds after the group is soft-deleted, with no
  recycle-bin purge needed. That one refusal is now retried once after a pause instead of being
  reported as a leftover for somebody to chase.

### Documentation

- **Entra replication lag now covers reads taken after a teardown**, which is the direction most
  easily mistaken for a defect. A user listing taken immediately after a successful teardown
  returned 45 seeded users that were already deleted; the same query minutes later returned
  none. The teardown summary is the authority on what happened, not a count taken straight
  afterwards.

## [1.1.0] - 2026-09-11

### Added

- **Active Directory provider, the parity the newer providers had gained.** Every seeded device
  now carries a unique address and resolves: two Active Directory-integrated zones of the seed's
  own, a forward zone under the domain and a reverse zone for 10.214.0.0/16, with an A record
  and its PTR for all 688 devices and eight records around them - aliases, an apex text record,
  and the shapes a review has to notice, an address with no computer, an alias with no target, a
  reverse record with no forward name. Nothing is written into the domain's own zone, and each
  zone carries the seed tag in `adminDescription` so teardown can prove it. Eight of the
  twenty-five service accounts register a service principal name against a seeded server, one on
  a DNS alias rather than the host, and one delegates constrained to the SQL principal;
  unconstrained delegation is never seeded and no switch asks for it. Three fine-grained password
  policies sit over seeded groups at three precedences, one of them with complexity off and
  reversible encryption on. `Remove-TestEnvironment -Keep` now works against Active Directory,
  which was the only provider without it. `New-ADTestDnsZone` and `New-ADTestPasswordPolicy` are
  exported.

  **Safeguards, after a live run went wrong.** A lab domain registered two controllers and
  one had been switched off for weeks. Discovery handed back the dead one part way through a
  seed, so three steps succeeded and every step after them failed the same way, and the host
  could no longer resolve its own domain accounts. Connecting now picks a controller that
  actually answers - a named one first and fatally, then the PDC emulator, then the rest,
  each proved with a real query, falling back to the DNS records when discovery itself is
  broken - and pins every later AD and DNS call to it through module-scope default
  parameters, so none of the two hundred-odd call sites depends on discovery again. If the
  pinned controller stops answering mid-run the seed stops with one sentence instead of
  repeating the same failure once per object. `Remove-TestEnvironment -Keep` covers the new
  types too.

  **Fixed as part of it:** teardown removed password settings objects matching the name
  `EdgeCase*` with no further proof, so a policy an administrator happened to name that way
  would have been deleted by a test teardown. It is claimed by the seed tag now, like everything
  else, and one that looks like ours without the tag is reported and left standing. The device
  `IPAddress` column had been read by nothing: 269 of the 688 were empty and only 305 of the rest
  were unique, so it is regenerated and now drives the DNS records. The service account step
  built a password export entry per account and discarded it, so the password documentation
  never had anything to write and the entries went to the output stream instead - `-PassThru`
  returned twenty-five loose objects ahead of the results, and the export then refused the
  collection as containing nulls. A DNS zone's directory object lives in the DomainDnsZones
  partition, which a default-scoped search cannot see, so the seed tag was never written to
  the zones it created and teardown then refused to remove its own zones; the partition is
  searched explicitly now. Removing a seeded child zone also leaves a delegation behind in
  the domain's own zone, and that is cleaned up with it.

## [1.0.0] - 2026-09-11

The first release as a standalone module, published to the PowerShell Gallery by the tag
`v1.0.0`.

### Added

- **FreeIPA provider, the authentication configuration and member managers.** Two RADIUS
  proxies and two external identity providers, created ahead of the users so that one user
  authenticates through the proxy on the legacy box and one contractor through the GitHub
  provider, each with their login there; beside them a proxy pointed at a decommissioned server
  and a Keycloak pilot at the seed's own address that nobody links to. The shared secrets and
  client secrets are random, sent once, never kept and never returned; a re-run never rotates
  them. Three core groups and two core host groups gain member managers, a user or a group who
  may change the membership without being an administrator. The automount data gains a second
  location whose map shares the first's name and whose key points at a server the realm has no
  host for. The report shows the link on each user, the managers on each group, and every
  proxy and provider with the number of users linked to it. `New-FreeIPAIdentityProvider` is
  exported; the seed is twenty steps and twenty-six seed files.
- **FreeIPA provider, DNS.** The seeded hosts resolve. The seed keeps its own zones - a forward
  zone `<prefix>lab.<domain>` that every seeded host now lives in, and a reverse zone for
  10.213.0.0/16 - and never writes into the realm's zone. Every host but the orphan carries an
  address, one /24 per office, which FreeIPA turns into an A and a PTR record on creation;
  eleven records go in around them: aliases, a mail exchanger and a text record at the apex, a
  service record, and the shapes a review has to notice - an address with no host, an alias with
  no target, a reverse record with no forward name, one name with two addresses. Ownership is
  the SOA contact both zones carry, which the server can filter on; a zone of the seed's name
  with another contact is refused, never adopted. Teardown deletes the zones whole after the
  hosts. A realm without DNS is a warning, and the hosts are created without addresses.
  `New-FreeIPADnsZone` is exported; the host name a seeded object carries changes from
  `zz-test-web01.<domain>` to `zz-test-web01.zz-test-lab.<domain>`.
- **FreeIPA provider, certificates.** Every certificate the seed shows is a real one from the
  realm's own CA: four CA ACLs, one of which is what lets a user certificate be issued at all,
  one a paused pilot that is disabled, one scoped beside the stock rule, one granted to nobody;
  ten certificates issued against requests built with in-box .NET and a throwaway key, six on
  users, three on services and one on a host, each added to its entry, with one revoked for key
  compromise beside its replacement on the same user, one on certificate hold, one service
  certificate revoked as ceased, and a valid one on the disabled account; and a third mapping
  rule that maps the realm CA's certificates back to their users by the certificate itself.
  Ownership of a certificate is its owner: the CA is asked for the certificates the seeded
  users, services and hosts hold, never for a subject pattern. Teardown revokes what is still
  valid, by the hex serial the CA returns, because a CA has no delete and Windows PowerShell
  cannot hold the decimal serial exactly. The stock CA ACL and the shipped profiles join the
  list of objects the seed never names. `New-FreeIPACaAcl` and `New-FreeIPACertificate` are
  exported, eighteen steps and twenty-four seed files.
- **FreeIPA provider, the identity detail.** The last layer: two ID views, one applied to the
  legacy host with a user renamed and given a different UID, shell and home, a second user's
  shell alone, and a group renamed with a new GID, and one applied to nothing; four OTP tokens
  enrolled on their users by the administrator, one disabled, one expired, with the secret the
  realm mints never read back; five automember rules that agree with the memberships the data
  already lists, with the seeded users and hosts rebuilt against them by name and never the
  realm at large; an automount location with two indirect maps and three keys pointing at the
  seeded NFS host under the realm's domain; three SELinux user maps, one scoped by an HBAC
  rule and one disabled; and two certificate mapping rules, one matched by the certificate
  data a seeded user carries. Teardown unapplies a view from its hosts before deleting it and
  removes the rest in reverse; the report shows each view's hosts and overrides, each token's
  expiry, and every automount key. The Default Trust View, the default automount location and
  the automember default groups join the list of objects the seed never names.
  `New-FreeIPAIdView`, `New-FreeIPAOtpToken`, `New-FreeIPAAutomemberRule`,
  `New-FreeIPAAutomount`, `New-FreeIPASelinuxUserMap` and `New-FreeIPACertMapRule` are exported,
  which completes the provider at twenty-two seed files and sixteen steps.
- **FreeIPA provider, the access layers.** Over the directory: four netgroups, one built from a
  group and two host groups and one that contains only other netgroups; three custom HBAC
  services and three service groups, and seven HBAC rules including an allow-everything rule
  that is switched off, a rule bound to nothing, a user admitted twice by name and by group, and
  a disabled user still named; eight sudo commands and four command groups, and seven sudo
  rules including an editor granted to contractors without a password, a run-as of a local
  account FreeIPA stores as external, a disabled rule for a disabled user, and an allow and a
  deny in one rule; three permissions, the one that writes scoped by the seed tag, three
  privileges and four roles, one held by a host and one by nobody; three password policies at
  three priorities, one that never expires a password; and four Kerberos services on seeded
  hosts with constrained delegation between two of them. A stock PAM service or privilege may
  be a member of a seeded rule or role and is never changed; a sudo command that already exists
  in the realm is reused and left behind; and no request ever names a rule the realm shipped
  with, which is the FreeIPA analogue of the two safety properties with no parameter. Teardown
  removes every layer in the reverse order and the report describes them all, with a category
  of all shown as the clause it is. `New-FreeIPANetgroup`, `New-FreeIPAHbacRule`,
  `New-FreeIPASudoRule`, `New-FreeIPARole`, `New-FreeIPAPasswordPolicy` and
  `New-FreeIPAService` are exported.
- **FreeIPA provider, the directory layer.** Connects to a realm over its JSON-RPC API with an
  administrator's credential or the service account `New-TestServiceApp` creates: a user with
  no shell in the admins group, whose password is made current as the user (FreeIPA expires
  every password an administrator sets on the spot), pushed ten years out so the realm's
  policy cannot expire it under a run, and kept DPAPI-protected or in the SecretStore. The
  realm's own certificate authority is pinned from a PEM at connect time and carried in the
  record, so a server certificate from that CA is trusted without touching the machine's
  store; the pinning runs in a small compiled validator because a PowerShell callback handed
  to the HTTP client runs on a thread with no runspace. Seeds the directory layer of the
  data: 102 groups nested through membership as POSIX, non-POSIX and external, 333 users
  across FreeIPA's four lifecycle states with the preserved one placed before it is preserved
  so the preservation strips something, 30 host groups and 413 hosts as forced records that
  never touch DNS or a keytab, each in a host group for its kind and one for its office.
  Every object carries the tag in `userclass` or the marker in its description, and teardown
  finds them by exactly that, deleting in batches of fifty while still confirming every one
  by name. Verified against a FreeIPA 4.13 realm: the full seed in eleven minutes, the report
  reading back every designed state, and teardown returning the realm to its baseline.
  `New-FreeIPAGroup`, `New-FreeIPAUser`, `New-FreeIPAHostgroup` and `New-FreeIPAHost` are
  exported. The credential-protection helpers the Authentik provider had - DPAPI at rest, the
  record and its folder restricted to the current user - moved to `Core` as
  `Protect-TestSecret`, `Unprotect-TestSecret` and `Protect-TestFile`, and both providers use
  them.
- **FreeIPA provider, seed data.** The provider folder, its seed data and the tool that
  generates the bulk tier. About 950 objects across twenty-two files: users in all four
  lifecycle states, POSIX, non-POSIX and external groups, hosts and host groups, netgroups,
  HBAC services and rules, sudo commands and rules, permissions, privileges and roles, password
  policies, service principals, ID views and overrides, OTP tokens, automember rules, an
  automount location, SELinux user maps, certificate mapping rules and service delegation.
  The users, groups, hosts and host groups are the AD provider's directory mapped across at
  parity, so the same people and machines exist in every lab. A seed data suite pins the
  shapes and every reference between files, and that no row names an object FreeIPA created at
  install. `Connect-TestEnvironment` lists `FreeIPA`; connecting, seeding, reporting and
  teardown follow in later changes.
- An interactive Entra session can now be a complete way to run, not only a way to bootstrap
  the service app. `Connect-TestEnvironment -Provider Entra -Interactive -FullAccess` asks for
  the delegated form of every permission the service app is granted, derived from the same CSV,
  so the first sign-in shows one consent screen and the session can then seed and tear down as
  the signed-in person. A tenant owner who does not want an application registration left
  behind never has to create one. Without the switch, `-Interactive` asks for nothing beyond
  what the client is already consented for, which is all a bootstrap needs; `-Scope` names an
  explicit list.
- **Authentik provider.** About five hundred objects across seventeen types on any Authentik
  instance: 98 groups and 306 users in the two tiers the Entra provider uses, a hand-designed
  core of edge cases and the AD provider's directory mapped across as the bulk, so the same
  people exist in three labs and `-Tier Core` is the fast loop. The core groups nest three
  deep and the bulk carries AD's own nesting, including groups with more than one parent;
  users of every type sit under a path of their own with free-form lab attributes;
  applications run over OAuth2 and proxy providers plus one with no provider and one hidden;
  expression policies bind to applications with one binding disabled; and notification rules
  deliver to webhook transports. `Tools\New-AuthentikTestSeedData.ps1` regenerates the bulk
  deterministically and a test fails if the committed files drift from what it writes.
  Above the directory: three RBAC roles with view and password-reset permissions, assigned
  through groups with one held by nobody; three OAuth2 scope mappings that turn the lab
  attributes into claims, attached to the seeded providers without dropping the standard
  scopes; six application entitlements, one granted to nobody; policies of five types, with a
  password policy bound to nothing and an event matcher bound to a notification rule; eleven
  bindings that grant access by group and by user directly, chosen so the mechanisms disagree
  with the expression policies on purpose; three user tokens covering never-expires, expiring
  and already-expired, with no secret ever read back, and three invitations, one of them
  reusable and one with a year to run. Teardown removes
  every layer in dependency order and proves ownership of each: entitlements by their
  application and the tag, tokens by the slug prefix and a seeded owner, invitations by the
  prefix and the tag in their fixed data. `New-AuthentikRole`, `New-AuthentikScopeMapping`,
  `New-AuthentikEntitlement`, `New-AuthentikBinding`, `New-AuthentikToken` and
  `New-AuthentikInvitation` are exported alongside the earlier five. The integration surface
  is complete too: a SAML provider whose responses are signed by a self-signed keypair the seed
  generates and owns, an LDAP provider and a RADIUS provider with a generated shared secret
  that never touches the CSV, and three outposts carrying the proxy, LDAP and RADIUS providers
  with no service connection, so nothing is deployed. `New-AuthentikOutpost` is exported;
  provider-specific settings ride in a Settings cell of the applications file. Every provider
  is created with the property mappings the admin UI would have selected for it, since the API
  attaches none and a provider without them cannot be signed in through. Teardown also
  removes the hidden per-user role Authentik creates for each outpost's service account and
  leaves behind when the outpost is deleted, so an instance returns to its exact baseline.
  Flows last: six stages and three flows built from them, a sign-in flow with an optional
  second factor attached to the SAML and proxy providers, an authorization flow with expiring
  consent on the expenses client, and an enrolment flow that only refuses, tied to the
  reusable invitation. A seeded flow never becomes anyone's default: `New-AuthentikFlow`
  never writes to the brand or to an unprefixed flow, a test pins it, and there is no switch
  to change it, the same shape as the Entra rule that a Conditional Access policy is never
  enforcing. `New-AuthentikFlow` is exported.
  Connects with an API token or the service account `New-TestServiceApp` creates, which is a
  superuser service account with a non-expiring token kept DPAPI-protected or in the
  SecretStore. Teardown proves ownership
  by the seed tag in attributes, the marker in an application's description, and a
  provider's attachment to a seeded application, and keeps the service account unless told
  otherwise. `New-AuthentikGroup`, `New-AuthentikUser`, `New-AuthentikApplication`,
  `New-AuthentikPolicy` and `New-AuthentikNotificationRule` are exported for rebuilding one
  type at a time.
- After an interactive Entra sign-in, `Connect-TestEnvironment` reports whether the tenant
  already holds a bootstrapped service app and whether this machine has its credential, and
  prints the exact next command for the case it found: connect app-only, create the app, or
  replace one whose key is elsewhere. A delegated token that cannot list applications is
  reported as unknown with both options rather than as "nothing yet".
- Command help is compiled. The Markdown under `docs/TestEnvironment/` is the source, built by
  `Build/Build-Help.ps1` with Microsoft.PowerShell.PlatyPS into `en-US/TestEnvironment-Help.xml`,
  which every exported command names through `.EXTERNALHELP`. `about_TestEnvironment` covers
  the concepts no single command owns: the provider model, the prefix and seed tag, the two
  safety properties with no parameter, teardown's ownership proof and the shared SecretStore.
  A CI gate fails on a placeholder, a missing or orphaned page, a lost keyword, or committed
  MAML that no longer matches the Markdown.

First release as a standalone module, split out of the private repository where it was
assembled. Before the split it was three separate modules - `ADTestEnvironment`,
`EntraTestEnvironment` and `OktaTestEnvironment` - each of which had its own SecretStore
handling, its own password generator and its own certificate persistence, converging on the
same lessons at its own pace. Those now live in `Core` once, and each directory keeps only what
genuinely differs about it under `Providers/`.

- `Connect-TestEnvironment` names the provider once. Everything after it -
  `New-TestEnvironment`, `Get-TestEnvironmentReport`, `Remove-TestEnvironment`,
  `Get-TestAccessToken`, `New-TestServiceApp`, `Get-TestServiceApp`,
  `Update-TestContainment` - reads the active connection and mirrors the provider command's
  own parameters, so tab completion and binding errors come from the real command.
- **Entra provider.** Roughly 1,150 objects held in administrative units: users, guests,
  groups with real nesting, devices, applications and service principals, named locations,
  directory extensions, authentication strengths, custom directory roles, PIM role
  eligibilities that are eligible and never active, and Conditional Access policies that are
  report-only or disabled and can never be made to enforce. Authenticates with a client
  assertion signed by in-box .NET types, so it needs no Graph SDK.
- **Active Directory provider.** Roughly 1,100 objects under `OU=TestData`, sharing its
  people with the Entra data so hybrid matching is testable. Stamps `adminDescription` on
  every object it creates and proves ownership before deleting anything. RSAT is imported at
  connect time rather than declared, so the module still imports where it is absent.
- **Okta provider.** About sixty objects across ten types inside a trial org's ten-user
  ceiling, seed-tagged through a custom profile attribute, with an OAuth service app
  bootstrapped once from an API token.
- `RequiredModules` is empty, and a contract test keeps it that way: the providers do not
  share a platform, and importing this module installs nothing.
- 1,234 Pester tests with every Graph call, RSAT cmdlet and Okta request mocked. The AD
  provider's suites bind against generated stubs under `Tests/Stubs`, appended to
  `PSModulePath`, so they run on a host without RSAT.

### Fixed

- `Remove-EntraEnvironment` judges what the identity can remove before it prompts for
  anything. A run confirmed the deletion of seven service principals one by one and watched
  each refused with a 403. The token's permissions and the identity's directory roles are now
  read up front; a layer the identity cannot delete is set aside with one warning and never
  reaches a prompt, and under `Application.ReadWrite.OwnedBy` the applications it does not
  own are set aside by reading their owners first. An identity whose rights cannot be read is
  allowed everything, and `-SkipPermissionCheck` attempts everything regardless.
- `Remove-EntraEnvironment` no longer stops at the first step that cannot enumerate its
  objects. A delegated token without `Policy.Read.All` was refused the authentication
  strengths with a 403, the exception escaped the whole teardown after the Conditional Access
  policies were already gone, and the tenant was left half torn down. Every step now records
  a read failure as a failure of its own, warns, and lets the steps after it run; the summary
  says what was not attempted. The role-eligibility step keeps its stricter rule and still
  refuses to delete role definitions it cannot prove unreferenced.

### Changed

- `Providers\Entra\Tools\New-EntraTestSeedData.ps1` reads the AD provider's seed data from this
  repository by default rather than from a sibling checkout of the module it was split from. The
  output is byte-identical.
- The README is split. The root now describes what every provider shares - the one
  connect-seed-report-teardown surface, the guarantees, installation, command help, tests and
  architecture - and lists the providers with a link to each. Everything specific to a
  directory lives in that provider's own page: `Providers/Entra/README.md`,
  `Providers/AD/README.md`, `Providers/Okta/README.md` and `Providers/Authentik/README.md`. The
  provider pages ship with the module, since `Providers/` is staged whole.
- Credential records now live under `~/.testenvironment`. Records written by the three earlier
  modules under their own folders are still read when no newer record exists, so nothing
  needs re-bootstrapping.
- The per-user SecretStore is opened with this module's default password first, then with
  each of the three defaults the earlier modules used, because one machine has one store
  shared by everything that has ever configured it.

### Compatibility

The three earlier modules survive as compatibility shims in the repository this one was split
from. Each forwards every name it used to export to an installed copy of this module, so
scripts written against `Connect-EntraTestEnvironment` or `New-OktaTestUser` keep working.
