#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The service accounts, and the two things a live run found that no mock had caught.

    The password export entry was built and thrown away. That broke the feature it belonged
    to - the documentation had nothing to write, so it silently never wrote any - and it also
    put twenty-five loose objects on the output stream, so -PassThru returned those followed
    by the results object. A caller reading .PasswordData off that array got a null for every
    entry, and the export then refused the whole collection. It only ever happened on a run
    that actually created accounts, which is why it survived until the first clean live seed.

    The principal names are the other half: eight of the twenty-five hold one, the host part
    resolves to a seeded server in the seed's own DNS zone, and delegation is constrained or
    absent - never unconstrained, which is a live weakness rather than test data.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Delegated', 'Named', 'OrphanTag', 'OuChecks', 'OwnPassword', 'Refused', 'TestCreated', 'TestNotFound',
            'TestLookupFails', 'TestSeedTag', 'TestExists'
        )
    }
}


Describe 'New-ADTestServiceAccount' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Write-Progress { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            Mock Get-ADOrganizationalUnit { [PSCustomObject]@{ DistinguishedName = 'OU=ServiceAccounts,OU=ZZ-TEST-TestData,DC=contoso,DC=com' } }
            Mock Get-ADUser { $null }
            # A manager the data names is a seeded person under the seed root. Without this the
            # default above answers the manager lookup too, so every account would warn that its
            # manager is missing and the manager would never be set.
            Mock Get-ADUser -ParameterFilter { $Filter -like 'Name -eq *' } {
                $name = $Filter -replace "^Name -eq '(.*)'$", '$1'
                [PSCustomObject]@{ Name = $name; DistinguishedName = "CN=$name,OU=Users,OU=ZZ-TEST-TestData,DC=contoso,DC=com" }
            }
            Mock Get-ADGroup { $null }
            Mock Get-ADObject { @() }
            Mock Set-ADObject { }
            Mock Set-ADUser { }
            Mock New-ADTestGroupPolicy { [PSCustomObject]@{ Warnings = @() } }
            Mock Export-TestPasswordDocumentation { 'C:\out\TestAccountPW.txt' }

            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            Mock New-ADUser {
                $script:TestCreated.Add(@{
                        Name = $Name
                        Sam = $SamAccountName
                        Spns = $ServicePrincipalNames
                        Manager = $Manager
                    })
                [PSCustomObject]@{ DistinguishedName = "CN=$Name,OU=ServiceAccounts,DC=contoso,DC=com"; SamAccountName = $SamAccountName }
            }
            $script:Delegated = [System.Collections.Generic.List[object]]::new()
            $script:Named = [System.Collections.Generic.List[object]]::new()
            Mock Set-ADUser {
                if ($Add -and $Add.ContainsKey('msDS-AllowedToDelegateTo')) {
                    $script:Delegated.Add(@{ Identity = $Identity; Targets = $Add['msDS-AllowedToDelegateTo'] })
                }
                if ($Add -and $Add.ContainsKey('servicePrincipalName')) {
                    # Together with the delegations already written, so that the order can be read.
                    $script:Named.Add(@{ Names = $Add['servicePrincipalName']; After = $script:Delegated.Count })
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'warns once that -GlobalVault has no effect, and only when it is given' {
            InModuleScope TestEnvironment {
                $null = New-ADTestServiceAccount -Confirm:$false -GlobalVault -WarningVariable withSwitch -WarningAction SilentlyContinue
                $null = New-ADTestServiceAccount -Confirm:$false -WarningVariable withoutSwitch -WarningAction SilentlyContinue

                @($withSwitch | Where-Object { "$_" -like '-GlobalVault has no effect*' }) |
                    Should-BeCollection -Count 1
                @($withoutSwitch | Where-Object { "$_" -like '*GlobalVault*' }) | Should-BeCollection -Count 0
            }
        }

        It 'returns one results object, not the results object behind a pile of password entries' {
            InModuleScope TestEnvironment {
                $result = New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false

                # The regression: the entry builder's output used to land here too.
                @($result).Count | Should-Be 1
                $result | Should-HaveType 'ADTestServiceAccountResult'
                $result.CreatedAccounts | Should-Be 25
                @($result.PasswordData).Count | Should-Be 25
                @($result.PasswordData | Where-Object { $null -eq $_ }) | Should-BeCollection -Count 0
            }
        }

        Context 'An account that exists and lost its manager' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADUser -ParameterFilter { $SearchBase -like 'OU=Users,*' } {
                        [PSCustomObject]@{ Name = 'Christine Koch'; DistinguishedName = 'CN=Christine Koch,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' }
                    }
                    Mock Get-ADUser -ParameterFilter { $Filter -eq "SamAccountName -eq 'svc-sqlengine'" } {
                        [PSCustomObject]@{ SamAccountName = 'svc-sqlengine' }
                    }
                    Mock Get-ADObject -ParameterFilter { $SearchBase -like 'OU=ServiceAccounts,*' } {
                        [PSCustomObject]@{ Name = 'ZZ-TEST-SQL Database Engine Service'; DistinguishedName = 'CN=sql,DC=contoso,DC=com'; manager = $null; adminDescription = 'ZZ-TEST-seed' }
                    }
                }
            }

            It 'gets it back, and no new password' {
                InModuleScope TestEnvironment {
                    $r = New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false

                    $r.OwnersUpdated | Should-Be 1
                    $r.SkippedAccounts | Should-Be 1
                    @($r.PasswordData) | Should-BeCollection -Count 24
                    Should-Invoke Set-ADObject -Times 1 -Exactly -ParameterFilter {
                        $Identity -eq 'CN=sql,DC=contoso,DC=com' -and $Replace['manager'] -like 'CN=Christine Koch,*'
                    }
                }
            }

            It 'is reported after the passwords of the others are returned when it is refused, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Set-ADObject { throw 'Access is denied' }
                    $received = [System.Collections.Generic.List[object]]::new()
                    $run = {
                        New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    }

                    if ($Preference -eq 'Stop') {
                        $run | Should-Throw -FullyQualifiedErrorId 'ADTestOwnerNotSet,New-ADTestServiceAccount'
                    } else {
                        & $run
                        $received | Should-BeCollection -Count 2
                    }

                    @($received[0].PasswordData) | Should-BeCollection -Count 24
                    @($received[0].Errors) | Should-BeCollection -Count 1
                }
            }
        }

        It 'holds each generated password as a SecureString in the result, never as text' {
            InModuleScope TestEnvironment {
                $result = New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false

                $passwords = @($result.PasswordData | ForEach-Object { $_.Password })
                $passwords | Should-BeCollection -Count 25
                $passwords | Should-All { $_ -is [System.Security.SecureString] -and $_.Length -eq 16 }
            }
        }

        It 'writes no password file unless -ExportPasswordFile is given, and says the passwords were not kept' {
            InModuleScope TestEnvironment {
                $null = New-ADTestServiceAccount -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue

                Should-NotInvoke Export-TestPasswordDocumentation
                $notKept = @($warnings | Where-Object { "$_" -like '*25 generated service account passwords were not kept*' })
                $notKept | Should-BeCollection -Count 1
                # No result was returned, so the warning may not send the reader to one.
                "$($notKept[0])" | Should-BeLikeString '*not returned either, because -PassThru was not given*cannot be recovered*'
                Should-NotInvoke Write-TestInformation -ParameterFilter { "$MessageData" -like '*results object*' }
                Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { "$MessageData" -like '*Passwords Kept: none*' }
            }
        }

        It 'says the passwords are in the result when -PassThru returned it' {
            InModuleScope TestEnvironment {
                $result = New-ADTestServiceAccount -PassThru -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue

                $result.PasswordsKept | Should-BeFalse
                $notKept = @($warnings | Where-Object { "$_" -like '*25 generated service account passwords were not kept*' })
                $notKept | Should-BeCollection -Count 1
                "$($notKept[0])" | Should-BeLikeString '*in the PasswordData of the result this command returned*'
            }
        }

        It 'generates no password to keep under -WhatIf' {
            InModuleScope TestEnvironment {
                $result = New-ADTestServiceAccount -WhatIf -PassThru -WarningVariable warnings -WarningAction SilentlyContinue

                @($result.PasswordData) | Should-BeCollection -Count 0
                @($warnings | Where-Object { "$_" -like '*were not kept*' }) | Should-BeCollection -Count 0
            }
        }

        It 'gives the password file every generated password when -ExportPasswordFile asks for it' {
            InModuleScope TestEnvironment {
                $result = New-ADTestServiceAccount -WarningAction SilentlyContinue -ExportPasswordFile -PassThru -Confirm:$false

                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ParameterFilter {
                    @($PasswordData).Count -eq 25
                }
                $result.PasswordFile | Should-Be 'C:\out\TestAccountPW.txt'
            }
        }

        It 'stores the passwords in the vault under -UseSecretStore and writes no file' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 25; Errors = @() } }
                $result = New-ADTestServiceAccount -UseSecretStore -VaultName 'Lab' -PassThru -Confirm:$false

                Should-Invoke Invoke-ADTestSecretStoreOrchestration -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'Lab' -and @($PasswordData).Count -eq 25
                }
                $result.SecretStoreResult.PasswordsStored | Should-Be 25
                $result.VaultName | Should-Be 'Lab'
                $result.PasswordFile | Should-BeNull
                Should-NotInvoke Export-TestPasswordDocumentation
            }
        }

        It 'hands the password of the vault to the function that keeps the passwords' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                Mock Save-ADTestServiceAccountPassword {
                    [PSCustomObject]@{
                        PasswordFile = $null
                        SecretStoreResult = $null
                        Stored = $true
                        StoredCount = 25
                        Kept = $true
                    }
                }

                $null = New-ADTestServiceAccount -UseSecretStore -VaultPassword $script:OwnPassword -Confirm:$false

                Should-Invoke Save-ADTestServiceAccountPassword -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'says in the summary that the passwords are in the vault when the vault took them' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 25; Errors = @() } }

                $null = New-ADTestServiceAccount -UseSecretStore -VaultName 'Lab' -Confirm:$false

                Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { "$MessageData" -like '*Passwords Stored In Vault: Lab' }
            }
        }

        It 'registers a principal name on some accounts and not most, each against a seeded server' {
            InModuleScope TestEnvironment {
                $null = New-ADTestServiceAccount -Confirm:$false -WarningVariable stepWarnings -WarningAction SilentlyContinue

                # The one warning is the step's own: no vault or file was asked for. A missing
                # organisational unit, a failed delegation or a missing manager would be another.
                @($stepWarnings | Where-Object { "$_" -notlike '*generated service account passwords were not kept*' }) |
                    Should-BeCollection -Count 0

                $withSpn = @($script:TestCreated | Where-Object { $_.Spns })
                $withSpn.Count | Should-Be 8
                $withSpn.Count | Should-BeLessThan $script:TestCreated.Count

                $sql = ($script:TestCreated | Where-Object { $_.Sam -eq 'svc-sqlengine' }).Spns
                @($sql) | Should-BeCollection @('MSSQLSvc/zz-test-sea-sql-001.zz-test-lab.contoso.com:1433')
                # The placeholders are resolved, never sent as written.
                @($script:TestCreated | Where-Object { $_.Spns -like '*{*' }) | Should-BeCollection -Count 0
            }
        }

        It 'delegates constrained where the data says so, and never unconstrained' {
            InModuleScope TestEnvironment {
                $null = New-ADTestServiceAccount -Confirm:$false -WarningVariable stepWarnings -WarningAction SilentlyContinue

                # The one warning is the step's own: no vault or file was asked for. A missing
                # organisational unit, a failed delegation or a missing manager would be another.
                @($stepWarnings | Where-Object { "$_" -notlike '*generated service account passwords were not kept*' }) |
                    Should-BeCollection -Count 0

                $script:Delegated.Count | Should-Be 1
                @($script:Delegated[0].Targets) | Should-BeCollection @('MSSQLSvc/zz-test-sea-sql-001.zz-test-lab.contoso.com:1433')
                # Unconstrained delegation is the account flag, and nothing here ever sets it.
                Should-NotInvoke Set-ADUser -ParameterFilter { $TrustedForDelegation }
                (Get-Command New-ADTestServiceAccount).Parameters.Keys |
                    Should-NotContainCollection @('TrustedForDelegation', 'Unconstrained')
            }
        }

        It 'sets the manager the data names, found under the seed root, on each account' {
            InModuleScope TestEnvironment {
                $null = New-ADTestServiceAccount -Confirm:$false -WarningAction SilentlyContinue

                $sql = $script:TestCreated | Where-Object { $_.Sam -eq 'svc-sqlengine' }
                $sql.Manager | Should-Be 'CN=Christine Koch,OU=Users,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                # The manager is looked up once for each account that names her.
                $dataFolder = $script:TestEnvironmentProvider['AD'].DataPath
                $dataPath = Join-Path -Path $dataFolder -ChildPath 'ADServiceAccounts.csv'
                $managed = @(Import-Csv -LiteralPath $dataPath |
                        Where-Object { $_.Manager -eq 'CN=Christine Koch' })
                $managed.Count | Should-BeGreaterThan 0
                Should-Invoke Get-ADUser -Times $managed.Count -Exactly -ParameterFilter {
                    $Filter -eq "Name -eq 'Christine Koch'" -and $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-ADTestServiceAccount -WhatIf
                Should-NotInvoke New-ADUser
            }
        }
    }

    Context 'Error Handling' {

        It 'writes no file when the vault step fails, and still returns the passwords' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration { throw 'vault locked' }

                $result = New-ADTestServiceAccount -WarningAction SilentlyContinue -UseSecretStore -PassThru -Confirm:$false

                $result.PasswordFile | Should-BeNull
                @($result.PasswordData).Count | Should-Be 25
                Should-NotInvoke Export-TestPasswordDocumentation
            }
        }

        It 'does not say the passwords are in a vault that refused them, when the file was written' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 0; Errors = @('denied') } }

                $null = New-ADTestServiceAccount -WarningAction SilentlyContinue -UseSecretStore -VaultName 'Lab' -ExportPasswordFile -Confirm:$false

                Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter {
                    "$MessageData" -like '*Password File (plain text): C:\out\TestAccountPW.txt'
                }
                Should-NotInvoke Write-TestInformation -ParameterFilter { "$MessageData" -like '*Passwords Stored In Vault*' }
                Should-NotInvoke Write-TestInformation -ParameterFilter { "$MessageData" -like '*Passwords Kept: none*' }
            }
        }

        It 'keeps no password for an account that was not created' {
            # The list of passwords is the one input to the vault, the file, the result and the
            # count in the warning. An account skipped for a missing OU, and one whose creation
            # failed, used to stay in it.
            InModuleScope TestEnvironment {
                $script:OuChecks = 0
                Mock Get-ADOrganizationalUnit {
                    $script:OuChecks++
                    if ($script:OuChecks -eq 2) { throw 'Directory object not found' }
                    [PSCustomObject]@{ DistinguishedName = 'OU=ServiceAccounts,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                }
                Mock New-ADUser {
                    if ($SamAccountName -eq 'svc-sqlengine') { throw 'The password does not meet the requirements of the domain' }
                    $script:TestCreated.Add(@{ Name = $Name; Sam = $SamAccountName; Spns = $ServicePrincipalNames })
                    [PSCustomObject]@{ DistinguishedName = "CN=$Name,OU=ServiceAccounts,DC=contoso,DC=com"; SamAccountName = $SamAccountName }
                }

                $accountArgs = @{
                    ExportPasswordFile = $true
                    PassThru = $true
                    Confirm = $false
                    ErrorAction = 'SilentlyContinue'
                    WarningAction = 'SilentlyContinue'
                }
                $result = New-ADTestServiceAccount @accountArgs

                $result.CreatedAccounts | Should-Be 23
                $script:TestCreated | Should-BeCollection -Count 23
                $kept = @($result.PasswordData | ForEach-Object { $_.ServiceAccountName } | Sort-Object)
                $made = @($script:TestCreated | ForEach-Object { $_.Sam } | Sort-Object)
                $kept | Should-BeCollection -Count 23
                ($kept -join ',') | Should-Be ($made -join ',')
                $kept | Should-NotContainCollection @('svc-sqlengine')
                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ParameterFilter {
                    @($PasswordData).Count -eq 23 -and
                    @($PasswordData | Where-Object { $_.ServiceAccountName -eq 'svc-sqlengine' }).Count -eq 0
                }

                # The count in the warning is the same list.
                $script:OuChecks = 0
                $script:TestCreated.Clear()
                $warnArgs = @{
                    Confirm = $false
                    ErrorAction = 'SilentlyContinue'
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }
                $null = New-ADTestServiceAccount @warnArgs
                @($warnings | Where-Object { "$_" -like 'The 23 generated service account passwords were not kept*' }) |
                    Should-BeCollection -Count 1
            }
        }

        Context 'What an account needs is not there, or was not read' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:TestNotFound = [System.Management.Automation.ErrorRecord]::new(
                        [System.Exception]::new('Directory object not found'), 'NotFound',
                        [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null)
                    Mock Update-ADTestOwner { @{ Updated = @(); Failures = @() } }
                }
            }

            It 'keeps each account without a unit in Errors, and goes on, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Get-ADOrganizationalUnit { throw $script:TestNotFound }

                    $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                    $r = New-ADTestServiceAccount @runArgs -WarningAction SilentlyContinue

                    $r.Errors | Should-BeCollection -Count 25
                    $r.Errors | Should-All { $_ -like 'OU not found:*' }
                    # The help says that this counts the accounts that exist.
                    $r.SkippedAccounts | Should-Be 0
                    Should-NotInvoke New-ADUser
                }
            }

            It 'takes a unit that is not there for no failure of a preview' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit { throw $script:TestNotFound }

                    $r = New-ADTestServiceAccount -PassThru -WhatIf

                    @($r.Errors) | Should-BeCollection @()
                    Should-NotInvoke New-ADUser
                }
            }

            It 'creates no account when the <Lookup> could not be read, under <Preference>' -ForEach @(
                @{ Lookup = 'unit'; Preference = 'Stop' }
                @{ Lookup = 'unit'; Preference = 'Continue' }
                @{ Lookup = 'account itself'; Preference = 'Stop' }
                @{ Lookup = 'account itself'; Preference = 'Continue' }
                @{ Lookup = 'manager'; Preference = 'Stop' }
                @{ Lookup = 'manager'; Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Lookup = $Lookup; Preference = $Preference } {
                    param($Lookup, $Preference)
                    # Written as a cmdlet writes it, so that a caller who silences it gets nothing back.
                    $refusal = { Write-Error 'The server is busy' -Category ResourceUnavailable }
                    if ($Lookup -eq 'unit') { Mock Get-ADOrganizationalUnit $refusal }
                    if ($Lookup -eq 'account itself') {
                        Mock Get-ADUser $refusal -ParameterFilter {
                            $Filter -like 'SamAccountName -eq*' -and -not $Properties
                        }
                    }
                    if ($Lookup -eq 'manager') {
                        Mock Get-ADUser $refusal -ParameterFilter { $Filter -like 'Name -eq *' }
                    }

                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        New-ADTestServiceAccount -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    } catch {
                        $received.Add($_)
                    }

                    Should-NotInvoke New-ADUser
                    # One entry for each row: nothing was tried, so nothing half-created is looked for.
                    $received[0].Errors | Should-BeCollection -Count 25
                    $received[0].Errors | Should-All {
                        $_ -like 'Service account creation error for *The server is busy'
                    }
                    $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestServiceAccountNotCreated*'
                }
            }

            It 'leaves a complete account alone when <Fault>, under <Preference>' -ForEach @(
                @{ Fault = 'its lookup failed'; Lookup = $true; Preference = 'Stop' }
                @{ Fault = 'its lookup failed'; Lookup = $true; Preference = 'Continue' }
                @{ Fault = 'the directory says that it exists'; Lookup = $false; Preference = 'Stop' }
                @{ Fault = 'the directory says that it exists'; Lookup = $false; Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Lookup = $Lookup; Preference = $Preference } {
                    param($Lookup, $Preference)
                    # Every account is there and carries the tag. The first lookup of one is refused, or
                    # finds nothing, and the lookup of a cleanup would find the account.
                    $script:TestLookupFails = $Lookup
                    $script:TestSeedTag = (Get-ADTestSeedMarker).Tag
                    Mock Get-ADUser {
                        if ("$Filter" -like "*'svc-sqlengine'*" -and -not $Properties) {
                            if ($script:TestLookupFails) { throw 'The server is busy' }
                            return
                        }
                        [PSCustomObject]@{ SamAccountName = 'svc'; adminDescription = $script:TestSeedTag }
                    }
                    $script:TestExists = [System.Management.Automation.ErrorRecord]::new(
                        [System.Exception]::new('The specified account already exists'),
                        'ActiveDirectoryServer:1316',
                        [System.Management.Automation.ErrorCategory]::ResourceExists, $null)
                    Mock New-ADUser { throw $script:TestExists }
                    Mock Remove-ADUser { }

                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        New-ADTestServiceAccount -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    } catch {
                        $received.Add($_)
                    }

                    Should-NotInvoke Remove-ADUser
                    $received | Should-BeCollection -Count 2
                    $received[0].Errors | Should-BeCollection -Count 1
                    $received[0].SkippedAccounts | Should-Be 24
                }
            }

            It 'creates the accounts whose manager is not seeded, names them, and counts no error' {
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { } -ParameterFilter { $Filter -like 'Name -eq *' }

                    $runArgs = @{
                        PassThru = $true; Confirm = $false; ErrorAction = 'Continue'
                        WarningVariable = 'said'; WarningAction = 'SilentlyContinue'
                    }
                    $r = New-ADTestServiceAccount @runArgs

                    $r.CreatedAccounts | Should-Be 25
                    @($r.OwnersNotFound) | Should-BeCollection -Count 25
                    @($r.Errors) | Should-BeCollection @()
                    @($said | Where-Object { "$_" -like '25 service account(s) were created without*22 more.' }) |
                        Should-BeCollection -Count 1
                }
            }

            It 'keeps a refused delegation in Errors, and the account, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Set-ADUser { throw 'Access is denied' } -ParameterFilter {
                        $Add -and $Add.ContainsKey('msDS-AllowedToDelegateTo')
                    }

                    $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                    $r = New-ADTestServiceAccount @runArgs -WarningAction SilentlyContinue

                    @($r.Errors) | Should-BeCollection -Count 1
                    $r.Errors[0] | Should-BeLikeString 'Could not set constrained delegation on *Access is denied'
                    $r.CreatedAccounts | Should-Be 25
                    @($r.PasswordData) | Should-BeCollection -Count 25
                }
            }

            It 'sets on the next run what an account lacks, or says that it could not, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    # Every account exists and is the seed's; none has a principal name or a delegation.
                    Mock Get-ADUser {
                        [PSCustomObject]@{
                            DistinguishedName = 'CN=there,DC=contoso,DC=com'
                            adminDescription = 'ZZ-TEST-seed'
                            servicePrincipalName = @()
                            'msDS-AllowedToDelegateTo' = @()
                        }
                    } -ParameterFilter { "$Filter" -like 'SamAccountName -eq *' }
                    $runArgs = @{
                        PassThru = $true; Confirm = $false; ErrorAction = $Preference
                        WarningAction = 'SilentlyContinue'
                    }

                    $allowed = New-ADTestServiceAccount @runArgs
                    Mock Set-ADUser { throw 'Access is denied' }
                    $refused = New-ADTestServiceAccount @runArgs

                    $script:Delegated | Should-BeCollection -Count 1
                    $script:Delegated[0].Identity | Should-Be 'CN=there,DC=contoso,DC=com'
                    @($script:Delegated[0].Targets) |
                        Should-BeCollection @('MSSQLSvc/zz-test-sea-sql-001.zz-test-lab.contoso.com:1433')
                    $allowed.SkippedAccounts | Should-Be 25
                    $script:Named | Should-BeCollection -Count 8
                    @($script:Named[0].Names) |
                        Should-BeCollection @('MSSQLSvc/zz-test-sea-sql-001.zz-test-lab.contoso.com:1433')
                    # The web account holds a name of its own, which goes before its delegation.
                    $ownName = 'HTTP/reports.zz-test-lab.contoso.com'
                    @($script:Named | Where-Object { $_.Names -contains $ownName }).After | Should-Be 0
                    $allowed.PrincipalNamesUpdated | Should-Be 8
                    $allowed.DelegationsUpdated | Should-Be 1
                    @($allowed.Errors) | Should-BeCollection -Count 0
                    $refused.PrincipalNamesUpdated | Should-Be 0
                    $refused.DelegationsUpdated | Should-Be 0
                    @($refused.Errors) | Should-BeCollection -Count 9
                    $unnamed = 'Could not add the service principal names of svc-*: Access is denied'
                    @($refused.Errors | Where-Object { $_ -like $unnamed }) | Should-BeCollection -Count 8
                    $undelegated = 'Could not set constrained delegation on svc-webapp: Access is denied'
                    $refused.Errors | Should-ContainCollection @($undelegated)
                }
            }

            It 'says nothing of what a foreign account lacks in a domain without the seed, <Case>' -ForEach @(
                @{ Case = 'in a preview'; Preview = $true }
                @{ Case = 'in a run'; Preview = $false }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preview = $Preview } {
                    param($Preview)
                    # The existence check asks the whole domain, the two updates only the seed OU.
                    Mock Get-ADUser {
                        if ($SearchBase) {
                            throw [System.Management.Automation.ErrorRecord]::new(
                                [System.InvalidOperationException]::new('Directory object not found'), 'NoBase',
                                [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null)
                        }
                        [PSCustomObject]@{ DistinguishedName = 'CN=foreign,DC=contoso,DC=com' }
                    }
                    $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = 'Stop'; WhatIf = $Preview }

                    $r = New-ADTestServiceAccount @runArgs

                    $r.SkippedAccounts | Should-Be 25
                    $r.PrincipalNamesUpdated | Should-Be 0
                    $r.DelegationsUpdated | Should-Be 0
                    @($r.Errors) | Should-BeCollection -Count 0
                    $script:Named | Should-BeCollection -Count 0
                    $script:Delegated | Should-BeCollection -Count 0
                }
            }
        }

        Context 'One account the domain refuses' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:Refused = 'svc-sqlengine'
                    Mock New-ADUser {
                        if ($SamAccountName -eq $script:Refused) {
                            throw 'The password does not meet the requirements of the domain'
                        }
                        $script:TestCreated.Add(@{ Name = $Name; Sam = $SamAccountName; Spns = $ServicePrincipalNames })
                        [PSCustomObject]@{ DistinguishedName = "CN=$Name,OU=ServiceAccounts,DC=contoso,DC=com"; SamAccountName = $SamAccountName }
                    }
                    # The refused create leaves the object behind, as a live domain does. The
                    # existence check at the top of the loop has no Properties; the cleanup asks
                    # for adminDescription.
                    $script:OrphanTag = (Get-ADTestSeedMarker).Tag
                    Mock Get-ADUser {
                        if ($Properties -and "$Filter" -like "*'$($script:Refused)'*") {
                            return [PSCustomObject]@{
                                SamAccountName = $script:Refused
                                adminDescription = $script:OrphanTag
                            }
                        }
                    }
                    Mock Remove-ADUser { }
                }
            }

            It 'goes on to every other account, keeps their passwords and only then ends under -ErrorAction Stop' {
                InModuleScope TestEnvironment {
                    $received = [System.Collections.Generic.List[object]]::new()

                    {
                        New-ADTestServiceAccount -WarningAction SilentlyContinue -ExportPasswordFile -PassThru -Confirm:$false -ErrorAction Stop |
                            ForEach-Object { $received.Add($_) }
                    } | Should-Throw -FullyQualifiedErrorId 'ADTestServiceAccountNotCreated,New-ADTestServiceAccount'

                    $script:TestCreated | Should-BeCollection -Count 24
                    $received | Should-BeCollection -Count 1
                    $received[0] | Should-HaveType 'ADTestServiceAccountResult'
                    $received[0].CreatedAccounts | Should-Be 24
                    @($received[0].PasswordData) | Should-BeCollection -Count 24
                    @($received[0].Errors | Where-Object { $_ -like 'Service account creation error for svc-sqlengine:*' }) |
                        Should-BeCollection -Count 1
                    Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ParameterFilter {
                        @($PasswordData).Count -eq 24
                    }
                }
            }

            It 'fills -OutVariable with the result under -ErrorAction Stop, and leaves an assigned variable as it was' {
                InModuleScope TestEnvironment {
                    $assigned = 'the previous run'
                    $kept = $null
                    $caught = $null
                    try {
                        $assigned = New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false -ErrorAction Stop -OutVariable kept
                    } catch {
                        $caught = $_
                    }

                    $caught.FullyQualifiedErrorId | Should-Be 'ADTestServiceAccountNotCreated,New-ADTestServiceAccount'
                    $assigned | Should-Be 'the previous run'
                    @($kept) | Should-BeCollection -Count 1
                    $kept[0] | Should-HaveType 'ADTestServiceAccountResult'
                    @($kept[0].PasswordData) | Should-BeCollection -Count 24
                }
            }

            It 'returns the result and then one error for the account under -ErrorAction Continue' {
                InModuleScope TestEnvironment {
                    $output = @(New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                    $output | Should-BeCollection -Count 2
                    $output[0] | Should-HaveType 'ADTestServiceAccountResult'
                    $output[0].CreatedAccounts | Should-Be 24
                    $output[1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
                    $output[1].FullyQualifiedErrorId | Should-Be 'ADTestServiceAccountNotCreated,New-ADTestServiceAccount'
                    "$($output[1])" | Should-BeLikeString 'Failed to create service account svc-sqlengine:*requirements of the domain'
                    $output[1].TargetObject | Should-Be 'svc-sqlengine'
                }
            }

            It 'removes the half-created account when it carries the seed tag, under -ErrorAction Stop as well' {
                InModuleScope TestEnvironment {
                    { New-ADTestServiceAccount -WarningAction SilentlyContinue -Confirm:$false -ErrorAction Stop } |
                        Should-Throw -FullyQualifiedErrorId 'ADTestServiceAccountNotCreated,New-ADTestServiceAccount'

                    Should-Invoke Remove-ADUser -Times 1 -Exactly -ParameterFilter {
                        $Identity.SamAccountName -eq 'svc-sqlengine'
                    }
                }
            }

            It 'says the account could not be removed when it was found and the removal failed' {
                InModuleScope TestEnvironment {
                    Mock Remove-ADUser { throw 'Access is denied' }

                    $result = New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                    @($result.Errors | Where-Object { $_ -like 'Could not remove the half-created account svc-sqlengine:*Access is denied*' }) |
                        Should-BeCollection -Count 1
                    @($result.Errors | Where-Object { $_ -like 'Could not check*' }) | Should-BeCollection -Count 0
                }
            }

            It 'lets a failure further down the pipeline through as itself' {
                InModuleScope TestEnvironment {
                    $caught = $null
                    try {
                        New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false -ErrorAction Continue 2>$null |
                            ForEach-Object { throw 'downstream broke' }
                    } catch {
                        $caught = $_
                    }

                    "$caught" | Should-Be 'downstream broke'
                    "$caught" | Should-NotBeLikeString '*Failed to create service accounts*'
                }
            }

            It 'leaves an account of that name alone when it does not carry the seed tag' {
                InModuleScope TestEnvironment {
                    $script:OrphanTag = 'somebody-elses'

                    $result = New-ADTestServiceAccount -WarningAction SilentlyContinue -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                    Should-NotInvoke Remove-ADUser
                    $result.CreatedAccounts | Should-Be 24
                }
            }

            It 'records a cleanup that could not look the account up, and still goes on and keeps the passwords' {
                InModuleScope TestEnvironment {
                    # Written and not thrown: a lookup that silences the error gets nothing back.
                    Mock Get-ADUser {
                        if ($Properties) { Write-Error 'Unable to contact the server' }
                    }

                    $result = New-ADTestServiceAccount -WarningAction SilentlyContinue -ExportPasswordFile -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                    $result.CreatedAccounts | Should-Be 24
                    # The lookup failed, so no account was found: the line may not say one was.
                    $cleanup = 'Could not check whether a half-created account was left behind for svc-sqlengine:*contact the server*'
                    @($result.Errors | Where-Object { $_ -like $cleanup }) | Should-BeCollection -Count 1
                    @($result.Errors | Where-Object { $_ -like 'Could not remove*' }) | Should-BeCollection -Count 0
                    Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ParameterFilter {
                        @($PasswordData).Count -eq 24
                    }
                }
            }
        }

        It 'shows how many passwords the vault took when it took only some, and none kept when it took none' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 1; Errors = @() } }
                $null = New-ADTestServiceAccount -WarningAction SilentlyContinue -UseSecretStore -VaultName 'Lab' -Confirm:$false

                Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { "$MessageData" -like '*Passwords Stored In Vault: Lab (1 of 25)' }
                Should-NotInvoke Write-TestInformation -ParameterFilter { "$MessageData" -like '*Passwords Kept: none*' }

                $partial = New-ADTestServiceAccount -WarningAction SilentlyContinue -UseSecretStore -VaultName 'Lab' -PassThru -Confirm:$false
                $partial.PasswordsStored | Should-Be 1
                $partial.PasswordsKept | Should-BeFalse

                # No error and nothing stored: every entry was skipped.
                Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 0; Errors = @() } }
                $null = New-ADTestServiceAccount -WarningAction SilentlyContinue -UseSecretStore -VaultName 'Lab' -Confirm:$false

                Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { "$MessageData" -like '*Passwords Kept: none*' }
                Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { "$MessageData" -like '*Passwords Stored In Vault*' }
            }
        }
    }
}
