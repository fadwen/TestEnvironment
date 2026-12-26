#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The bootstrap creates a superuser credential, so these tests are mostly about what it
    refuses to do and the order it does the rest in: no replacement without -Force, the
    vault proven before the account exists, the account stamped and given rights before its
    token is written, and success reported only after the token has authenticated.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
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
            'Calls', 'DeleteAnswer', 'LeftOverGone', 'OldAccountExists', 'OwnPassword',
            'RoleListFails', 'SignedInAs'
        )
    }
}


Describe 'New-AuthentikServiceApp' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Identity = $script:SignedInAs; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Write-TestInformation { }
            $script:SignedInAs = 'akadmin'
            Mock Get-AuthentikCredentialPath { Join-Path -Path $TestDrive -ChildPath 'auth.example.com.serviceaccount.json' }
            Mock Export-AuthentikCredential { [PSCustomObject]@{ Path = $Path; Protection = 'DPAPI'; VaultName = $null; SecretName = $null } }
            Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }

            $script:Calls = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-AuthentikRequest {
                $script:Calls.Add("$Method $Path")
                if ($Method -eq 'GET' -and $Path -eq '/core/users/') {
                    if ($Query['is_superuser']) { return @() }
                    return @()
                }
                if ($Method -eq 'GET' -and $Path -eq '/core/groups/') { return @([PSCustomObject]@{ pk = 'admins'; name = 'authentik Admins' }) }
                if ($Method -eq 'POST' -and $Path -eq '/core/users/service_account/') {
                    return [PSCustomObject]@{ username = 'zz-test-automation'; token = 'app-password-token'; user_pk = 42 }
                }
                if ($Method -eq 'GET' -and $Path -eq '/core/tokens/') { return @([PSCustomObject]@{ identifier = 'service-account-zz-test-automation-password' }) }
                if ($Method -eq 'POST' -and $Path -eq '/core/tokens/') { return [PSCustomObject]@{ identifier = $Body.identifier } }
                if ($Method -eq 'GET' -and $Path -eq '/core/tokens/zz-test-automation-api/view_key/') { return [PSCustomObject]@{ key = 'new-token' } }
                if ($Method -eq 'GET' -and $Path -eq '/core/users/me/') {
                    if ($Connection.AuthorizationHeader -eq 'Bearer new-token') { return [PSCustomObject]@{ user = [PSCustomObject]@{ username = 'zz-test-automation' } } }
                }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the account, stamps it, grants it superuser rights, writes the record and proves the token' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikServiceApp -PassThru -Confirm:$false

                $r.Username | Should-Be 'zz-test-automation'
                $r.UserPk | Should-Be 42
                $r.SuperuserGroup | Should-Be 'authentik Admins'
                $r.HandoverVerified | Should-BeTrue
                @($r.Warnings).Count | Should-Be 0

                $script:Calls.IndexOf('POST /core/users/service_account/') | Should-BeLessThan $script:Calls.IndexOf('PATCH /core/users/42/')
                $script:Calls.IndexOf('PATCH /core/users/42/') | Should-BeLessThan $script:Calls.IndexOf('POST /core/groups/admins/add_user/')
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' -and $Body.path -eq 'zz-test' -and $Body.attributes.labSeedTag -eq 'ZZ-TEST-seed' }
                Should-Invoke Export-AuthentikCredential -Times 1 -Exactly -ParameterFilter { (ConvertFrom-TestSecureString -SecureString $Token) -eq 'new-token' -and $UserPk -eq 42 }
            }
        }

        Context 'Replacing an account with -Force' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # The account 7 with its hidden role, and the hidden role of somebody else. The
                    # account goes when its deletion works, also when the answer says otherwise.
                    $script:OldAccountExists = $true
                    $script:DeleteAnswer = $null
                    $script:RoleListFails = $false
                    Mock Invoke-TestParallel {
                        foreach ($item in @($InputObject)) {
                            $failure = $null
                            try { $null = & $ScriptBlock $item $Parameter } catch { $failure = $_.Exception.Message }
                            [PSCustomObject]@{ Input = $item; Error = $failure; Success = ($null -eq $failure) }
                        }
                    }
                    Mock Invoke-AuthentikRequest {
                        $script:Calls.Add("$Method $Path")
                        switch ("$Method $Path") {
                            'GET /core/users/' { return [PSCustomObject]@{ pk = 7; username = 'zz-test-automation' } }
                            'GET /core/users/me/' {
                                $name = if ($Connection.AuthorizationHeader -eq 'Bearer new-token') {
                                    'zz-test-automation'
                                } else { 'somebody' }
                                return [PSCustomObject]@{
                                    user = [PSCustomObject]@{ username = $name }
                                }
                            }
                            'DELETE /core/users/7/' {
                                if ($script:DeleteAnswer -ne 'Refused') { $script:OldAccountExists = $false }
                                if ($script:DeleteAnswer -eq 'ReplyLost' -and $IgnoreStatus -contains 404) { return }
                                if ($script:DeleteAnswer) { throw "Authentik DELETE failed: $($script:DeleteAnswer)" }
                                return
                            }
                            'GET /core/users/7/' {
                                if ($script:OldAccountExists) { return [PSCustomObject]@{ pk = 7 } }
                                return
                            }
                            'GET /rbac/roles/' {
                                if ($script:RoleListFails) { throw 'HTTP 502' }
                                return @(
                                    [PSCustomObject]@{ pk = 'mr-7'; name = 'ak-managed-role--user-7' }
                                    [PSCustomObject]@{ pk = 'mr-2'; name = 'ak-managed-role--user-2' }
                                )
                            }
                            'GET /core/groups/' { return [PSCustomObject]@{ pk = 'admins'; name = 'authentik Admins' } }
                            'POST /core/users/service_account/' { return [PSCustomObject]@{ user_pk = 42 } }
                            'GET /core/tokens/' { return [PSCustomObject]@{ identifier = 'left-over' } }
                            'DELETE /core/tokens/left-over/' {
                                if ($IgnoreStatus -notcontains 404) { throw 'HTTP 404' }
                                $script:LeftOverGone = $true
                                return
                            }
                            'GET /core/tokens/zz-test-automation-api/view_key/' {
                                return [PSCustomObject]@{ key = 'new-token' }
                            }
                        }
                    }
                }
            }

            It 'deletes the account, then its hidden role and no other, and then makes the new one: <Answer>' -ForEach @(
                @{ Answer = 'Answered' }
                @{ Answer = 'ReplyLost' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Answer = $Answer } {
                    param($Answer)
                    if ($Answer -eq 'ReplyLost') { $script:DeleteAnswer = $Answer }
                    $script:LeftOverGone = $false

                    $result = New-AuthentikServiceApp -Force -PassThru -Confirm:$false -ErrorAction Stop

                    $result.UserPk | Should-Be 42
                    @($result.Warnings) | Should-BeCollection -Count 0
                    $account = $script:Calls.IndexOf('DELETE /core/users/7/')
                    $role = $script:Calls.IndexOf('DELETE /rbac/roles/mr-7/')
                    $account | Should-BeGreaterThan (-1)
                    $role | Should-BeGreaterThan $account
                    $script:Calls.IndexOf('POST /core/users/service_account/') | Should-BeGreaterThan $role
                    $script:Calls | Should-NotContainCollection @('DELETE /rbac/roles/mr-2/')
                    $script:LeftOverGone | Should-BeTrue
                }
            }

            It 'removes the role only of an account that is gone when the deletion <Answer>, and ends, under <Preference>' -ForEach @(
                foreach ($preference in 'Stop', 'Continue') {
                    @{ Answer = 'Refused'; RoleDeletes = 0; Preference = $preference }
                    @{ Answer = 'WorkedWithError'; RoleDeletes = 1; Preference = $preference }
                }
            ) {
                $case = @{ Answer = $Answer; RoleDeletes = $RoleDeletes; Preference = $Preference }
                InModuleScope TestEnvironment -Parameters $case {
                    param($Answer, $RoleDeletes, $Preference)
                    $script:DeleteAnswer = $Answer
                    $appArgs = @{ Force = $true; Confirm = $false; ErrorAction = $Preference }

                    { New-AuthentikServiceApp @appArgs } |
                        Should-Throw -ExceptionMessage "*$Answer*"

                    $deletes = @($script:Calls | Where-Object { $_ -like 'DELETE /rbac/*' })
                    $deletes | Should-BeCollection -Count $RoleDeletes
                    $script:Calls | Should-NotContainCollection @('POST /core/users/service_account/')
                }
            }

            It 'still makes the new account, and names the role in a warning, when the roles cannot be listed' {
                InModuleScope TestEnvironment {
                    $script:RoleListFails = $true

                    $appArgs = @{ Force = $true; PassThru = $true; Confirm = $false; ErrorAction = 'Stop' }
                    $output = @(New-AuthentikServiceApp @appArgs 3>&1)
                    $warned = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                    $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })

                    $warned | Should-BeCollection -Count 1
                    "$($warned[0])" | Should-BeLikeString '*ak-managed-role--user-7*by hand*HTTP 502*'
                    $result[0].UserPk | Should-Be 42
                    $result[0].Warnings | Should-BeCollection -Count 1
                }
            }

            It 'changes nothing in a session signed in as <Case>, under <Preference>' -ForEach @(
                foreach ($preference in 'Stop', 'Continue') {
                    @{ Case = 'the account it would replace'; User = 'ZZ-test-automation'
                        Id = 'AuthentikServiceAccountInUse,*'; Preference = $preference
                    }
                    @{ Case = 'a user it does not know'; User = ''
                        Id = 'AuthentikIdentityUnknown,*'; Preference = $preference
                    }
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ User = $User; Id = $Id; Preference = $Preference } {
                    param($User, $Id, $Preference)
                    $script:SignedInAs = $User
                    $appArgs = @{ Force = $true; Confirm = $false; ErrorAction = $Preference }

                    { New-AuthentikServiceApp @appArgs } | Should-Throw -FullyQualifiedErrorId $Id

                    @($script:Calls | Where-Object { $_ -notlike 'GET *' }) | Should-BeCollection -Count 0
                }
            }

            It 'deletes nothing under -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = New-AuthentikServiceApp -Force -WhatIf

                    @($script:Calls | Where-Object { $_ -notlike 'GET *' }) | Should-BeCollection -Count 0
                }
            }
        }

        It 'asks for no group of its own' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikServiceApp -Confirm:$false
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/core/users/service_account/' -and $Body.create_group -eq $false
                }
            }
        }

        It 'replaces the app-password token with a non-expiring api-intent token and stores that key' {
            # The creation call's token is refused as a bearer credential: a live run answered
            # 'Token invalid/expired'. The api-intent token is the one that works, and its key
            # is only ever handed back by view_key.
            InModuleScope TestEnvironment {
                $null = New-AuthentikServiceApp -Confirm:$false

                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Path -eq '/core/tokens/service-account-zz-test-automation-password/' }
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/core/tokens/' -and $Body.intent -eq 'api' -and $Body.expiring -eq $false -and $Body.user -eq 42
                }
                Should-Invoke Export-AuthentikCredential -Times 1 -Exactly -ParameterFilter { (ConvertFrom-TestSecureString -SecureString $Token) -eq 'new-token' }
                # Decrypted before it is compared: a SecureString is never equal to text, so a
                # comparison of the two could not fail whichever token was stored.
                Should-NotInvoke Export-AuthentikCredential -ParameterFilter {
                    (ConvertFrom-TestSecureString -SecureString $Token) -eq 'app-password-token'
                }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikServiceApp -WhatIf
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -ne 'GET' }
                Should-NotInvoke Export-AuthentikCredential
            }
        }
    }

    Context 'Error Handling' {

        Context 'With -ErrorAction SilentlyContinue and no try around the call' {

            # A throw is stepped over only where no try is on the stack, and Pester runs every test
            # inside one. A runspace of its own has none, and a mock does not reach it, so the
            # functions the command calls are replaced in its own copy of the module.
            BeforeAll {
                $script:Shell = [powershell]::Create()
                $setup = {
                    param($ManifestPath, $StandInRoot)
                    Import-Module -Name $ManifestPath
                    & (Get-Module -Name TestEnvironment) {
                        param($StandInRoot)
                        # The real folder may hold a person's records. TestDrive is not a drive in this
                        # runspace, so its path comes in as text.
                        $script:StandInCredentialRoot = $StandInRoot
                        function script:Get-TestCredentialRoot { $script:StandInCredentialRoot }
                        function script:Get-AuthentikConnection {
                            @{ BaseUrl = 'https://auth.example.com'; Identity = $script:User; Prefix = 'ZZ-TEST-'
                                AuthorizationHeader = 'Bearer t'; EmailDomain = 'lab.example.com'
                                SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'
                            }
                        }
                        # A mock does not reach this runspace, and the subject is what comes after the
                        # guard, which refuses off Windows.
                        function script:Assert-TestSecretProtection { }
                        function script:Initialize-TestSecretVault { [PSCustomObject]@{ Available = $false } }
                        function script:Remove-AuthentikManagedRole { [PSCustomObject]@{ Message = $null } }
                        function script:Export-AuthentikCredential { $script:Sent.Add('RECORD') }
                        function script:Invoke-AuthentikRequest {
                            # The other arguments of a call are not read, and land in the rest.
                            param($Method, $Path)
                            $script:Sent.Add("$Method $Path")
                            if ("$Method $Path" -eq $script:Fails) { throw "$Method $Path failed with HTTP 502" }
                            if ("$Method $Path" -eq 'GET /core/users/') { return [PSCustomObject]@{ pk = 7 } }
                            if ("$Method $Path" -eq $script:Empty) { return [PSCustomObject]@{ detail = 'ok' } }
                            if ($Path -eq '/core/users/service_account/') { return [PSCustomObject]@{ user_pk = 42 } }
                        }
                    } $StandInRoot
                }
                $standInRoot = Join-Path -Path $TestDrive -ChildPath '.testenvironment'
                $manifestPath = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'
                $null = $script:Shell.AddScript($setup.ToString()).AddArgument($manifestPath).AddArgument(
                    $standInRoot).Invoke()
            }

            AfterAll {
                $script:Shell.Dispose()
            }

            It 'ends at once, with <Id>, when <Case>' -ForEach @(
                @{ Case = 'the account exists and -Force is not given'; AppArgs = @{}
                    User = 'akadmin'; Fails = ''; Id = 'AuthentikServiceAccountExists'; Writes = @()
                }
                @{ Case = 'the accounts cannot be listed'; AppArgs = @{ Force = $true }
                    User = 'akadmin'; Fails = 'GET /core/users/'; Id = 'GET /core/users/ failed'; Writes = @()
                }
                @{ Case = 'the session runs on the account'; AppArgs = @{ Force = $true }
                    User = 'zz-test-automation'; Fails = ''; Id = 'AuthentikServiceAccountInUse'; Writes = @()
                }
                @{ Case = 'the user of the session is not known'; AppArgs = @{ Force = $true }
                    User = ''; Fails = ''; Id = 'AuthentikIdentityUnknown'; Writes = @()
                }
                @{ Case = 'the vault is not usable'; AppArgs = @{ Force = $true; UseSecretStore = $true }
                    User = 'akadmin'; Fails = ''; Id = 'AuthentikVaultNotUsable'; Writes = @()
                }
                @{ Case = 'the deletion is refused'; AppArgs = @{ Force = $true }
                    User = 'akadmin'; Fails = 'DELETE /core/users/7/'; Id = 'DELETE /core/users/7/ failed'
                    Writes = @('DELETE /core/users/7/')
                }
                @{ Case = 'the new account cannot be made'; AppArgs = @{ Force = $true }
                    User = 'akadmin'; Fails = 'POST /core/users/service_account/'
                    Id = 'POST /core/users/service_account/ failed'
                    Writes = @('DELETE /core/users/7/', 'POST /core/users/service_account/')
                }
                @{ Case = 'the answer names no new account'; AppArgs = @{ Force = $true }
                    User = 'akadmin'; Fails = ''; Empty = 'POST /core/users/service_account/'
                    Id = 'AuthentikNoUserReturned'
                    Writes = @('DELETE /core/users/7/', 'POST /core/users/service_account/')
                }
                @{ Case = 'the new token has no key'; AppArgs = @{ Force = $true }
                    User = 'akadmin'; Fails = ''; Id = 'AuthentikNoTokenKeyReturned'
                    Writes = @('DELETE /core/users/7/', 'POST /core/users/service_account/', 'POST /core/tokens/')
                }
            ) {
                $script:Shell.Commands.Clear()
                $script:Shell.Streams.ClearStreams()
                $run = {
                    param($AppArgs, $User, $Fails, $Empty)
                    & (Get-Module -Name TestEnvironment) {
                        param($AppArgs, $User, $Fails, $Empty)
                        $script:User = $User
                        $script:Fails = $Fails
                        $script:Empty = $Empty
                        $script:Sent = [System.Collections.Generic.List[string]]::new()
                        New-AuthentikServiceApp @AppArgs -Confirm:$false -ErrorAction SilentlyContinue
                    } $AppArgs $User $Fails $Empty
                    & (Get-Module -Name TestEnvironment) { $script:Sent }
                }
                $null = $script:Shell.AddScript($run.ToString()).AddArgument($AppArgs).AddArgument(
                    $User).AddArgument($Fails).AddArgument("$Empty")
                $sent = @($script:Shell.Invoke() | ForEach-Object { "$_" })

                @($sent | Where-Object { $_ -notlike 'GET *' }) -join '; ' | Should-Be ($Writes -join '; ')
                $script:Shell.Streams.Error[0].FullyQualifiedErrorId | Should-BeLikeString "*$Id*"
            }
        }

        It 'refuses to replace an existing account without -Force' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/core/users/') { return @([PSCustomObject]@{ pk = 7; username = 'zz-test-automation' }) }
                    throw "unexpected $Method $Path"
                }

                { New-AuthentikServiceApp -Confirm:$false } | Should-Throw -ExceptionMessage '*already exists*'
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'POST' }
            }
        }

        It 'hands the vault and its password to the record writer' {
            InModuleScope TestEnvironment {
                Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $vaultArgs = @{
                    UseSecretStore = $true
                    VaultName = 'LabVault'
                    VaultPassword = $script:OwnPassword
                }

                $null = New-AuthentikServiceApp @vaultArgs -Confirm:$false

                Should-Invoke Export-AuthentikCredential -Times 1 -Exactly -ParameterFilter {
                    $UseSecretStore -and $VaultName -eq 'LabVault' -and
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'hands on the vault password without -UseSecretStore, for the token of the previous record' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'

                $null = New-AuthentikServiceApp -VaultPassword $script:OwnPassword -Confirm:$false

                Should-Invoke Export-AuthentikCredential -Times 1 -Exactly -ParameterFilter {
                    -not $UseSecretStore -and [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'proves the vault before creating anything under -UseSecretStore' {
            InModuleScope TestEnvironment {
                Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $false } }

                { New-AuthentikServiceApp -UseSecretStore -Confirm:$false } | Should-Throw -ExceptionMessage '*not usable*'
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'POST' }
            }
        }

        It 'reports the handover unverified when the new token does not authenticate' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/core/users/') { return @() }
                    if ($Method -eq 'GET' -and $Path -eq '/core/groups/') { return @([PSCustomObject]@{ pk = 'admins'; name = 'authentik Admins' }) }
                    if ($Path -eq '/core/users/service_account/') { return [PSCustomObject]@{ token = 'x'; user_pk = 42 } }
                    if ($Method -eq 'GET' -and $Path -eq '/core/tokens/') { return @() }
                    if ($Path -like '*/view_key/') { return [PSCustomObject]@{ key = 'new-token' } }
                    if ($Path -eq '/core/users/me/') { throw 'Authentik GET /core/users/me/ failed with HTTP 403: Invalid token.' }
                    return $null
                }

                $r = New-AuthentikServiceApp -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.HandoverVerified | Should-BeFalse
                @($r.Warnings).Count | Should-Be 1
            }
        }
    }
}
