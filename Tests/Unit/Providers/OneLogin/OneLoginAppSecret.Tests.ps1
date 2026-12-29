#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Saved app secrets: New-OneLoginApp -SaveAppSecret, Get-OneLoginAppCredential, and teardown.

    OneLogin shows an app's client secret once, when the app is created. By default the seed drops
    it. With -SaveAppSecret it keeps the secrets of the confidential clients it creates - the two
    that authenticate with one - through the shared record writer, and nothing else: not a public
    or native client's, not the SAML app's, never one for an app it did not create in this run.

    The point of the teardown half is that saved secrets do not build up: each record goes with its
    app, and a record whose app is no longer in the account goes too. It must not go while its app
    lives, must not go under -WhatIf, must not be read at all under -Keep Apps, and a file that is
    not one of this account's records - another account's, or one whose content disagrees with its
    name - is never touched.

    The records are written for real into TestDrive:, with the credential folder pointed there, so
    the round trip is the real writer and reader. Every OneLogin call is mocked.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'AppDeleted', 'CredentialRoot', 'LockedPath', 'NextApp', 'OwnPassword', 'Sent', 'TestLeft'
        )
    }
}

# Exception to TST-01: this suite tests the four files that save, read and remove an app secret
# record together, as one feature, so no one file name fits it.
Describe 'Saved OneLogin app secrets' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        $root = Join-Path -Path $TestDrive -ChildPath ([Guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        InModuleScope TestEnvironment -Parameters @{ Root = $root } {
            param($Root)
            $script:CredentialRoot = $Root
            Mock Get-TestCredentialRoot { $script:CredentialRoot }
            Mock Protect-TestFile { }
            Mock Get-OneLoginConnection { @{ Subdomain = 'contoso'; ApiHost = 'contoso.onelogin.com'; Prefix = 'ZZ-TEST-'; EmailDomain = 'onelogin-lab.example.com' } }
            Mock Invoke-OneLoginRequest { throw "Escaped the mocks: $Method $Path" }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
        }
    }

    Context 'The record, written and read back' {

        Context 'Core Functionality' {

            It 'writes a record the reader lists and the credential command returns as a PSCredential, with no secret on the pipeline' {
                InModuleScope TestEnvironment {
                    $secret = 'app-secret-' + [char]0xE9 + '-42'
                    $secretArgs = @{
                        Subdomain = 'Contoso'
                        AppId = 4001
                        AppKey = 'expenses'
                        AppName = 'ZZ-TEST-Expenses Web'
                        ClientId = 'client-4001'
                        ClientSecret = ConvertTo-TestSecureString -PlainText $secret
                        Confirm = $false
                        WarningAction = 'SilentlyContinue'
                    }
                    $written = Export-OneLoginAppSecret @secretArgs
                    $written | Should-HaveType 'TestCredentialRecordFile'

                    $path = Join-Path -Path $script:CredentialRoot -ChildPath 'contoso.onelogin-app.4001.json'
                    Test-Path -LiteralPath $path | Should-BeTrue
                    [IO.File]::ReadAllText($path).Contains($secret) |
                        Should-BeFalse -Because 'the record holds the secret protected'

                    $records = @(Get-OneLoginAppSecretRecord -Subdomain contoso)
                    $records.Count | Should-Be 1
                    $records[0] | Should-HaveType 'OneLoginAppSecretRecord'
                    $records[0].AppKey | Should-Be 'expenses'
                    ($records[0].PSObject.Properties.Value -contains $secret) | Should-BeFalse

                    $app = @(Get-OneLoginAppCredential -WarningAction SilentlyContinue)
                    $app.Count | Should-Be 1
                    $app[0] | Should-HaveType 'OneLoginAppCredential'
                    $app[0].Credential.UserName | Should-Be 'client-4001'
                    [string]::Equals($app[0].Credential.GetNetworkCredential().Password, $secret, [StringComparison]::Ordinal) | Should-BeTrue
                    ($app[0] | Select-Object Key, Name, AppId, Subdomain, Protection | ConvertTo-Json) | Should-NotMatchString ([regex]::Escape($secret))
                }
            }

            It 'filters by key, and reads nothing for another account' {
                InModuleScope TestEnvironment {
                    foreach ($entry in @(@{ Id = 1; Key = 'expenses' }, @{ Id = 2; Key = 'payroll' })) {
                        $secretArgs = @{
                            Subdomain = 'contoso'
                            AppId = $entry.Id
                            AppKey = $entry.Key
                            AppName = "ZZ-TEST-$($entry.Key)"
                            ClientId = "c$($entry.Id)"
                            ClientSecret = ConvertTo-TestSecureString -PlainText "s$($entry.Id)"
                            Confirm = $false
                            WarningAction = 'SilentlyContinue'
                        }
                        $null = Export-OneLoginAppSecret @secretArgs
                    }
                    @(Get-OneLoginAppCredential -Key payroll -WarningAction SilentlyContinue).Key | Should-BeCollection @('payroll')
                    @(Get-OneLoginAppCredential -Subdomain fabrikam) | Should-BeCollection -Count 0
                }
            }

            It 'removes the record, and the vault secret it points to, only when ShouldProcess allows' {
                InModuleScope TestEnvironment {
                    $secretArgs = @{
                        Subdomain = 'contoso'
                        AppId = 9
                        AppKey = 'expenses'
                        AppName = 'ZZ-TEST-Expenses Web'
                        ClientId = 'c'
                        ClientSecret = ConvertTo-TestSecureString -PlainText 's'
                        Confirm = $false
                        WarningAction = 'SilentlyContinue'
                    }
                    $null = Export-OneLoginAppSecret @secretArgs
                    $record = @(Get-OneLoginAppSecretRecord -Subdomain contoso)[0]

                    Remove-OneLoginAppSecret -Record $record -WhatIf | Should-BeFalse
                    Test-Path -LiteralPath $record.Path | Should-BeTrue

                    Mock Remove-TestVaultSecret { $true }
                    $pointer = '{"protection":"SecretStore","vaultName":"OneLoginEnvironment",' +
                        '"secretName":"OneLoginEnvironment-contoso-app-9"}'
                    [System.IO.File]::WriteAllText($record.Path, $pointer)
                    $vaulted = [PSCustomObject]@{ Path = $record.Path; AppId = '9'; AppName = 'x'; Protection = 'SecretStore'; VaultName = 'OneLoginEnvironment'; SecretName = 'OneLoginEnvironment-contoso-app-9' }
                    Remove-OneLoginAppSecret -Record $vaulted -Confirm:$false | Should-BeTrue
                    Test-Path -LiteralPath $record.Path | Should-BeFalse
                    Should-Invoke Remove-TestVaultSecret -Times 1 -Exactly -ParameterFilter { $VaultName -eq 'OneLoginEnvironment' -and $SecretName -eq 'OneLoginEnvironment-contoso-app-9' }
                }
            }
        }

        Context 'Error Handling' {

            It 'ignores a file whose content names another app than its file name' {
                InModuleScope TestEnvironment {
                    $secretArgs = @{
                        Subdomain = 'contoso'
                        AppId = 7
                        AppKey = 'expenses'
                        AppName = 'ZZ-TEST-Expenses Web'
                        ClientId = 'c'
                        ClientSecret = ConvertTo-TestSecureString -PlainText 's'
                        Confirm = $false
                        WarningAction = 'SilentlyContinue'
                    }
                    $null = Export-OneLoginAppSecret @secretArgs
                    Rename-Item -LiteralPath (Join-Path -Path $script:CredentialRoot -ChildPath 'contoso.onelogin-app.7.json') -NewName 'contoso.onelogin-app.8.json'
                    @(Get-OneLoginAppSecretRecord -Subdomain contoso -WarningAction SilentlyContinue) | Should-BeCollection -Count 0
                }
            }
        }
    }

    Context 'Removing records from the pipeline' {

        Context 'Core Functionality' {

            It 'removes every record Get-OneLoginAppSecretRecord pipes to it, as it removes one passed by parameter' {
                # The help's own example pipes the reader into it; teardown passes one record at a time.
                InModuleScope TestEnvironment {
                    foreach ($appId in 11, 12, 13) {
                        $secretArgs = @{
                            Subdomain = 'contoso'
                            AppId = $appId
                            AppKey = 'expenses'
                            AppName = 'ZZ-TEST-Expenses Web'
                            ClientId = 'c'
                            ClientSecret = ConvertTo-TestSecureString -PlainText 's'
                            Confirm = $false
                            WarningAction = 'SilentlyContinue'
                        }
                        $null = Export-OneLoginAppSecret @secretArgs
                    }
                    $records = @(Get-OneLoginAppSecretRecord -Subdomain contoso)
                    $records | Should-BeCollection -Count 3
                    $single = @($records | Where-Object { [string]$_.AppId -eq '13' })[0]
                    $rest = @($records | Where-Object { [string]$_.AppId -ne '13' })

                    $piped = @($rest | Remove-OneLoginAppSecret -Confirm:$false)
                    $piped | Should-BeCollection -Count 2
                    @($piped | Where-Object { $_ -eq $true }) | Should-BeCollection -Count 2
                    @($rest | Where-Object { Test-Path -LiteralPath $_.Path }) | Should-BeCollection -Count 0

                    Test-Path -LiteralPath $single.Path | Should-BeTrue
                    Remove-OneLoginAppSecret -Record $single -Confirm:$false | Should-BeTrue
                    Test-Path -LiteralPath $single.Path | Should-BeFalse
                }
            }

            It 'gives one result for each record of an array passed by parameter, as it does for a piped one' {
                InModuleScope TestEnvironment {
                    foreach ($appId in 21, 22) {
                        $secretArgs = @{
                            Subdomain = 'contoso'
                            AppId = $appId
                            AppKey = 'expenses'
                            AppName = 'ZZ-TEST-Expenses Web'
                            ClientId = 'c'
                            ClientSecret = ConvertTo-TestSecureString -PlainText 's'
                            Confirm = $false
                            WarningAction = 'SilentlyContinue'
                        }
                        $null = Export-OneLoginAppSecret @secretArgs
                    }
                    $records = @(Get-OneLoginAppSecretRecord -Subdomain contoso |
                            Where-Object { [string]$_.AppId -in '21', '22' })
                    $records | Should-BeCollection -Count 2

                    $declined = @(Remove-OneLoginAppSecret -Record $records -WhatIf)
                    $declined | Should-BeCollection -Count 2
                    @($declined | Where-Object { $_ -eq $false }) | Should-BeCollection -Count 2

                    $removed = @(Remove-OneLoginAppSecret -Record $records -Confirm:$false)
                    $removed | Should-BeCollection -Count 2
                    @($removed | Where-Object { $_ -eq $true }) | Should-BeCollection -Count 2
                    @($records | Where-Object { Test-Path -LiteralPath $_.Path }) | Should-BeCollection -Count 0
                }
            }
        }

        Context 'Error Handling' {

            It 'reports a record it cannot remove as an error and still removes the next one' {
                InModuleScope TestEnvironment {
                    foreach ($appId in 31, 32) {
                        $secretArgs = @{
                            Subdomain = 'contoso'
                            AppId = $appId
                            AppKey = 'expenses'
                            AppName = 'ZZ-TEST-Expenses Web'
                            ClientId = 'c'
                            ClientSecret = ConvertTo-TestSecureString -PlainText 's'
                            Confirm = $false
                            WarningAction = 'SilentlyContinue'
                        }
                        $null = Export-OneLoginAppSecret @secretArgs
                    }
                    $records = @(Get-OneLoginAppSecretRecord -Subdomain contoso |
                            Where-Object { [string]$_.AppId -in '31', '32' } |
                            Sort-Object -Property AppId)
                    $records | Should-BeCollection -Count 2
                    $script:LockedPath = $records[0].Path
                    Mock Remove-Item { [System.IO.File]::Delete($LiteralPath) }
                    Mock Remove-Item -ParameterFilter { $LiteralPath -eq $script:LockedPath } {
                        throw [System.IO.IOException]::new('The file is in use.')
                    }

                    $output = @(Remove-OneLoginAppSecret -Record $records -Confirm:$false -ErrorAction Continue 2>&1)
                    $errorRecords = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $results = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

                    $errorRecords | Should-BeCollection -Count 1
                    $errorRecords[0].Exception.Message | Should-BeLikeString '*The file is in use.*'
                    $results | Should-BeCollection -Count 1
                    $results[0] | Should-BeTrue
                    Test-Path -LiteralPath $records[0].Path | Should-BeTrue
                    Test-Path -LiteralPath $records[1].Path | Should-BeFalse
                }
            }

            It 'keeps a record whose vault secret could not be removed, and goes on, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    # The record is the only pointer to the secret: deleted, it would leave the
                    # secret in the shared store with nothing to find it by.
                    $kept = Join-Path -Path $TestDrive -ChildPath "onelogin-kept-$Preference.json"
                    $next = Join-Path -Path $TestDrive -ChildPath "onelogin-next-$Preference.json"
                    $pointer = '{"protection":"SecretStore","vaultName":"OneLoginEnvironment",' +
                        '"secretName":"OneLoginEnvironment-contoso-33"}'
                    [System.IO.File]::WriteAllText($kept, $pointer)
                    [System.IO.File]::WriteAllText($next, '{"protection":"DPAPI"}')
                    $records = @(
                        [PSCustomObject]@{ Path = $kept; AppId = 33; AppName = 'ZZ-TEST-Expenses Web' }
                        [PSCustomObject]@{ Path = $next; AppId = 34; AppName = 'ZZ-TEST-Payroll Web' }
                    )
                    Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                    $received = [System.Collections.Generic.List[object]]::new()
                    $reported = $null
                    try {
                        $removeArgs = @{ Confirm = $false; ErrorAction = $Preference; ErrorVariable = 'written' }
                        $records | Remove-OneLoginAppSecret @removeArgs 2>$null |
                            ForEach-Object { $received.Add($_) }
                        $reported = @($written | Where-Object {
                                $_.FullyQualifiedErrorId -eq 'TestCredentialSecretNotRemoved,Remove-OneLoginAppSecret'
                            })
                    } catch {
                        $reported = @($_)
                    }

                    $reported | Should-BeCollection -Count 1
                    $reported[0].FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialSecretNotRemoved*'
                    $received | Should-BeCollection -Count 1
                    $received[0] | Should-BeTrue
                    Test-Path -LiteralPath $kept | Should-BeTrue
                    Test-Path -LiteralPath $next | Should-BeFalse
                }
            }
        }
    }

    Context 'New-OneLoginApp -SaveAppSecret' {

        BeforeEach {
            InModuleScope TestEnvironment {
                $script:Sent = [System.Collections.Generic.List[object]]::new()
                Mock Get-OneLoginSeededObject -ParameterFilter { $Type -eq 'Roles' } {
                    [PSCustomObject]@{ id = 31; name = 'ZZ-TEST-All Staff' }
                    [PSCustomObject]@{ id = 32; name = 'ZZ-TEST-Finance' }
                    [PSCustomObject]@{ id = 33; name = 'ZZ-TEST-Contractors' }
                }
                Mock Invoke-OneLoginRequest -ParameterFilter { $Path -like 'roles/*/apps' } { }
                Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'apps' } { }
                $script:NextApp = 800
                Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'POST' -and $Path -eq 'apps' } {
                    $script:NextApp++
                    [PSCustomObject]@{ id = $script:NextApp; name = $Body.name; sso = [PSCustomObject]@{ client_id = "cid-$script:NextApp"; client_secret = "secret-$script:NextApp" } }
                }
                Mock Export-OneLoginAppSecret { $script:Sent.Add([PSCustomObject]@{ AppKey = $AppKey; ClientId = $ClientId; ClientSecret = (ConvertFrom-TestSecureString -SecureString $ClientSecret); UseSecretStore = [bool]$UseSecretStore }) }
            }
        }

        Context 'Core Functionality' {

            It 'keeps nothing without the switch' {
                InModuleScope TestEnvironment {
                    $result = New-OneLoginApp -PassThru -Confirm:$false
                    Should-NotInvoke Export-OneLoginAppSecret
                    $result.SecretsSaved | Should-Be 0
                }
            }

            It 'saves the two confidential clients only, from the create answer, and never returns a secret' {
                InModuleScope TestEnvironment {
                    $result = New-OneLoginApp -SaveAppSecret -PassThru -Confirm:$false
                    ($script:Sent.AppKey | Sort-Object) | Should-BeCollection @('expenses', 'payroll')
                    foreach ($saved in $script:Sent) { $saved.ClientSecret | Should-MatchString '^secret-\d+$'; $saved.ClientId | Should-MatchString '^cid-\d+$' }
                    $result.SecretsSaved | Should-Be 2
                    ($result | ConvertTo-Json -Depth 6) | Should-NotMatchString 'secret-\d'
                }
            }

            It 'passes -UseSecretStore and the vault password through' {
                InModuleScope TestEnvironment {
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                    $vaultArgs = @{ UseSecretStore = $true; VaultPassword = $script:OwnPassword }
                    $null = New-OneLoginApp -Key expenses -SaveAppSecret @vaultArgs -Confirm:$false
                    $script:Sent[0].UseSecretStore | Should-BeTrue
                    Should-Invoke Export-OneLoginAppSecret -Times 1 -Exactly -ParameterFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                }
            }

            It 'says an app that already existed has no secret to save, and saves nothing for it' {
                InModuleScope TestEnvironment {
                    Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'apps' } {
                        [PSCustomObject]@{ id = 55; name = 'ZZ-TEST-Expenses Web'; description = 'Seeded by TestEnvironment. Safe to delete. [ZZ-TEST-seed]' }
                    }
                    $result = New-OneLoginApp -Key expenses -SaveAppSecret -PassThru -Confirm:$false -WarningVariable warned -WarningAction SilentlyContinue
                    Should-NotInvoke Export-OneLoginAppSecret
                    @($result.SecretsUnavailable) | Should-BeCollection @('expenses')
                    ($warned -join ' ') | Should-MatchString 'only when the app is created'
                }
            }

            It 'does not warn about an existing app whose secret is already saved' {
                InModuleScope TestEnvironment {
                    Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'apps' } {
                        [PSCustomObject]@{ id = 55; name = 'ZZ-TEST-Expenses Web'; description = 'Seeded by TestEnvironment. Safe to delete. [ZZ-TEST-seed]' }
                    }
                    Mock Get-OneLoginAppSecretRecord { [PSCustomObject]@{ AppId = '55'; AppKey = 'expenses' } }
                    $result = New-OneLoginApp -Key expenses -SaveAppSecret -PassThru -Confirm:$false -WarningVariable warned
                    @($result.SecretsUnavailable) | Should-BeCollection -Count 0
                    @($warned) | Should-BeCollection -Count 0
                }
            }

            It 'saves nothing under -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = New-OneLoginApp -SaveAppSecret -WhatIf
                    Should-NotInvoke Export-OneLoginAppSecret
                    Should-NotInvoke Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'POST' }
                }
            }

            It 'is passed on by the orchestrator only when asked for' {
                InModuleScope TestEnvironment {
                    foreach ($step in 'New-OneLoginCustomAttribute', 'New-OneLoginRole', 'New-OneLoginGroup', 'New-OneLoginPolicy', 'New-OneLoginAppRule',
                        'New-OneLoginApiAuthorization', 'New-OneLoginMapping', 'New-OneLoginSmartHook', 'New-OneLoginSelfRegistration', 'New-OneLoginUser', 'New-OneLoginMfaFactor') {
                        Mock $step { [PSCustomObject]@{ Errors = @() } }
                    }
                    Mock New-OneLoginApp { [PSCustomObject]@{ Errors = @() } }
                    $null = New-OneLoginEnvironment -Confirm:$false
                    Should-Invoke New-OneLoginApp -Times 1 -Exactly -ParameterFilter { -not $SaveAppSecret }
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                    $vaultArgs = @{ UseSecretStore = $true; VaultPassword = $script:OwnPassword }
                    $null = New-OneLoginEnvironment -SaveAppSecret @vaultArgs -Confirm:$false
                    Should-Invoke New-OneLoginApp -Times 1 -Exactly -ParameterFilter {
                        $SaveAppSecret -and $UseSecretStore -and
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                }
            }
        }
    }

    Context 'Teardown removes saved secrets with their apps' {

        BeforeEach {
            InModuleScope TestEnvironment {
                # Seeded app 50 is deleted; app 60 is somebody else's and stays in the account;
                # app 70 is already gone. Every app has a saved record, and another account has one too.
                foreach ($entry in @(@{ Id = 50; Sub = 'contoso' }, @{ Id = 60; Sub = 'contoso' }, @{ Id = 70; Sub = 'contoso' }, @{ Id = 50; Sub = 'fabrikam' })) {
                    $secretArgs = @{
                        Subdomain = $entry.Sub
                        AppId = $entry.Id
                        AppKey = 'expenses'
                        AppName = "app $($entry.Id)"
                        ClientId = 'c'
                        ClientSecret = ConvertTo-TestSecureString -PlainText 's'
                        Confirm = $false
                        WarningAction = 'SilentlyContinue'
                    }
                    $null = Export-OneLoginAppSecret @secretArgs
                }
                Mock Get-OneLoginSeededObject -ParameterFilter { $Unproven } { }
                Mock Get-OneLoginSeededObject -ParameterFilter { -not $Unproven } {
                    if ($Type -eq 'Apps') { [PSCustomObject]@{ id = 50; name = 'ZZ-TEST-Expenses Web' } }
                }
                $script:AppDeleted = $false
                Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'DELETE' } { if ($Path -eq 'apps/50') { $script:AppDeleted = $true } }
                Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'apps' } {
                    [PSCustomObject]@{ id = 60 }
                    if (-not $script:AppDeleted) { [PSCustomObject]@{ id = 50 } }
                }
                $script:TestLeft = { @(Get-ChildItem -LiteralPath $script:CredentialRoot -Filter '*.onelogin-app.*.json' | ForEach-Object Name | Sort-Object) }
            }
        }

        Context 'Core Functionality' {

            It 'deletes the deleted app''s record and the orphan''s, and keeps the live app''s and the other account''s' {
                InModuleScope TestEnvironment {
                    $result = Remove-OneLoginEnvironment -Force -PassThru
                    $result.AppSecretsRemoved | Should-Be 2
                    (& $script:TestLeft) | Should-BeCollection @('contoso.onelogin-app.60.json', 'fabrikam.onelogin-app.50.json')
                    $result.TotalRemoved | Should-Be 1 -Because 'a saved secret is not an object in the account'
                }
            }

            It 'hands -VaultPassword to the removal of each saved secret' {
                InModuleScope TestEnvironment {
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                    Mock Remove-OneLoginAppSecret { $true }

                    $null = Remove-OneLoginEnvironment -Force -VaultPassword $script:OwnPassword

                    # The secret of the app that is deleted, and that of the one already gone.
                    Should-Invoke Remove-OneLoginAppSecret -Times 2 -Exactly
                    Should-Invoke Remove-OneLoginAppSecret -Times 2 -Exactly -ParameterFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                }
            }

            It 'deletes nothing under -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $result = Remove-OneLoginEnvironment -Force -WhatIf -PassThru
                    $result.AppSecretsRemoved | Should-Be 0
                    @(& $script:TestLeft).Count | Should-Be 4
                }
            }

            It 'reads no saved secret at all under -Keep Apps' {
                InModuleScope TestEnvironment {
                    Mock Get-OneLoginAppSecretRecord { throw 'Records must not be read when the apps are kept.' }
                    $result = Remove-OneLoginEnvironment -Force -Keep Apps -PassThru
                    $result.AppSecretsRemoved | Should-Be 0
                    @(& $script:TestLeft).Count | Should-Be 4
                }
            }
        }

        Context 'Error Handling' {

            It 'keeps the secret of an app that stays because a role could not be deleted, and removes the orphan''s' {
                InModuleScope TestEnvironment {
                    Mock Get-OneLoginSeededObject -ParameterFilter { $Type -eq 'Roles' -and -not $Unproven } {
                        [PSCustomObject]@{ id = 1; name = 'ZZ-TEST-All Staff' }
                    }
                    Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'DELETE' -and $Path -eq 'roles/1' } {
                        throw 'HTTP 503'
                    }

                    $result = Remove-OneLoginEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    $result.AppSecretsRemoved | Should-Be 1
                    $kept = @('contoso.onelogin-app.50.json', 'contoso.onelogin-app.60.json',
                        'fabrikam.onelogin-app.50.json')
                    (& $script:TestLeft) | Should-BeCollection $kept
                }
            }

            It 'records a saved secret it cannot delete among the errors, and still deletes the orphan''s' {
                InModuleScope TestEnvironment {
                    $script:LockedPath = Join-Path -Path $script:CredentialRoot -ChildPath (
                        'contoso.onelogin-app.50.json')
                    Mock Remove-Item { [System.IO.File]::Delete($LiteralPath) }
                    Mock Remove-Item -ParameterFilter { $LiteralPath -eq $script:LockedPath } {
                        throw [System.IO.IOException]::new('The file is in use.')
                    }
                    $result = Remove-OneLoginEnvironment -Force -PassThru -WarningAction SilentlyContinue
                    $result.AppSecretsRemoved | Should-Be 1
                    $failures = @($result.Errors |
                            Where-Object { $_ -like '*Could not delete the saved client secret*' })
                    $failures | Should-BeCollection -Count 1
                    $failures[0] | Should-BeLikeString '*contoso.onelogin-app.50.json*The file is in use*'
                    $kept = @('contoso.onelogin-app.50.json', 'contoso.onelogin-app.60.json',
                        'fabrikam.onelogin-app.50.json')
                    (& $script:TestLeft) | Should-BeCollection $kept
                }
            }

            It 'leaves the orphans when the account''s apps cannot be listed, and says so' {
                InModuleScope TestEnvironment {
                    Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'apps' } { throw 'HTTP 503' }
                    $result = Remove-OneLoginEnvironment -Force -PassThru -WarningAction SilentlyContinue
                    $result.AppSecretsRemoved | Should-Be 1
                    $left = & $script:TestLeft
                    ($left -contains 'contoso.onelogin-app.70.json') | Should-BeTrue -Because 'the orphan cannot be told from a live app without the listing'
                    ($left -contains 'contoso.onelogin-app.60.json') | Should-BeTrue
                    @($result.Errors | Where-Object { $_ -like '*Could not list the account''s apps*' }) | Should-BeCollection -Count 1
                }
            }
        }
    }
}
