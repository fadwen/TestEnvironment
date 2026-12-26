#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What a credential record that cannot be used tells its reader to do. The shared reader said
    "Re-run New-TestServiceApp -Force" for every provider, and two providers' records are not
    written by a service app at all: the OneLogin and PingOne connects write theirs, and a
    seeded OneLogin app's secret is written when the app is created. Their readers were sent to
    a command that could not fix the record.

    The sentence is now a mandatory parameter of the shared reader, so a reader cannot be added
    without one, and every reader in the module is run here against each failure that writing
    the record again fixes, raised for real from a record written into TestDrive: a required
    field missing, a secret that is empty, a secret stored unprotected, a protected value this
    user cannot decrypt, a record marked protected with no protected value, a record with no
    secret at all, a vault pointer that names no vault, a vault pointer on a machine without
    SecretManagement, and a vault that no longer holds the secret. A record that is not JSON
    and a vault that is locked are not fixed that way and carry no such sentence. A record that
    lies about its protection is refused rather than guessed at. The round trip itself is in
    Export-TestCredentialRecord.Tests.ps1.
#>

BeforeDiscovery {
    # Read here, because -Skip is decided before any BeforeAll runs.
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/StandInEncryption.ps1')
    $script:OnWindows = Test-TestWindowsHost
    $script:Failure = @(
        @{ Failure = 'has a required field missing'; Kind = 'Field'; WindowsOnly = $false }
        @{ Failure = 'yields an empty secret'; Kind = 'Empty'; WindowsOnly = $false }
        @{ Failure = 'holds the secret unprotected'; Kind = 'Unprotected'; WindowsOnly = $false }
        @{ Failure = 'cannot be decrypted by this user'; Kind = 'Dpapi'; WindowsOnly = $true }
        @{ Failure = 'is marked protected and has no protected value'; Kind = 'DpapiEmpty'; WindowsOnly = $false }
        @{ Failure = 'has no secret in any form'; Kind = 'NoSecret'; WindowsOnly = $false }
        @{ Failure = 'points to a vault it does not name'; Kind = 'VaultUnnamed'; WindowsOnly = $false }
        @{ Failure = 'points to a vault and SecretManagement is not installed'; Kind = 'Vault'; WindowsOnly = $false }
        @{ Failure = 'points to a vault that no longer holds the secret'; Kind = 'VaultGone'; WindowsOnly = $false }
    )
    $serviceApp = '*Re-run New-TestServiceApp -Force*'
    $script:Reader = @(
        @{
            Reader = 'Import-AuthentikCredential'
            Fields = @{ baseUrl = 'https://x.example.com'; username = 'svc'; userPk = '7' }
            Drop = 'username'
            SecretField = 'tokenProtected'
            Value = 'value'
            ServiceApp = $true
            Hint = $serviceApp
        }
        @{
            Reader = 'Import-FreeIPACredential'
            Fields = @{ baseUrl = 'https://x.example.com'; username = 'svc' }
            Drop = 'username'
            SecretField = 'passwordProtected'
            Value = 'value'
            ServiceApp = $true
            Hint = $serviceApp
        }
        @{
            Reader = 'Import-OktaAppCredential'
            Fields = @{ orgUrl = 'https://x.example.com'; clientId = 'client-1'; appId = 'app-1' }
            Drop = 'clientId'
            SecretField = 'privateJwkProtected'
            Value = '{"kty":"RSA"}'
            ServiceApp = $true
            Hint = $serviceApp
        }
        @{
            Reader = 'Import-OneLoginCredential'
            Fields = @{ subdomain = 'contoso'; clientId = 'client-1' }
            Drop = 'clientId'
            SecretField = 'clientSecretProtected'
            Value = 'value'
            ServiceApp = $false
            Hint = '*Connect again with Connect-TestEnvironment -Provider OneLogin, giving -ClientId, -ClientSecret and -SaveSecret.*'
        }
        @{
            Reader = 'Import-PingOneCredential'
            Fields = @{ environmentId = '0e2469df-9492-43bf-b8d6-8b9023795e55'; clientId = 'client-1' }
            Drop = 'clientId'
            SecretField = 'clientSecretProtected'
            Value = 'value'
            ServiceApp = $false
            Hint = '*Connect again with Connect-TestEnvironment -Provider PingOne, giving -ClientSecret and -SaveSecret.*'
        }
        @{
            Reader = 'Get-OneLoginAppCredential'
            Fields = @{ appId = '42'; clientId = 'client-1' }
            Drop = 'clientId'
            SecretField = 'clientSecretProtected'
            Value = 'value'
            ServiceApp = $false
            Hint = '*Remove the app and seed again with New-TestEnvironment -SaveAppSecret; Remove-TestEnvironment removes it with the rest of the seed. OneLogin returns a secret only when it creates the app.*'
        }
    )
}

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/StandInEncryption.ps1')
    $script:OnWindows = Test-TestWindowsHost

    # Writes a record that fails in the way named, and returns the messages reading it produced:
    # the error when it threw, and every warning.
    function Get-RecordFailureMessage {
        param(
            [Parameter(Mandatory)]
            [string]$Kind,

            [Parameter(Mandatory)]
            [hashtable]$Fields,

            [Parameter(Mandatory)]
            [string]$Drop,

            [Parameter(Mandatory)]
            [string]$SecretField,

            [Parameter(Mandatory)]
            [string]$Value,

            [Parameter(Mandatory)]
            [scriptblock]$Read
        )

        $record = @{} + $Fields
        switch ($Kind) {
            'Field' { $record.Remove($Drop); $record['protection'] = 'None'; $record[$SecretField] = $Value }
            'Empty' { $record['protection'] = 'None'; $record[$SecretField] = '' }
            'Unprotected' { $record['protection'] = 'None'; $record[$SecretField] = $Value }
            'Dpapi' {
                $record['protection'] = 'DPAPI'
                $record[$SecretField] = '01000000d08c9ddf0115d1118c7a00c04fc297eb0100000000'
            }
            'DpapiEmpty' { $record['protection'] = 'DPAPI' }
            'NoSecret' { $record['protection'] = 'None' }
            'VaultUnnamed' { $record['protection'] = 'SecretStore'; $record['secretName'] = 'Lab-x' }
            'Vault' { $record['protection'] = 'SecretStore'; $record['vaultName'] = 'Lab'; $record['secretName'] = 'Lab-x' }
            'VaultGone' { $record['protection'] = 'SecretStore'; $record['vaultName'] = 'Lab'; $record['secretName'] = 'Lab-x' }
        }
        InModuleScope TestEnvironment -Parameters @{ Installed = ($Kind -eq 'VaultGone') } {
            $script:VaultInstalled = $Installed
        }
        $path = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [Guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllText($path, ($record | ConvertTo-Json))

        $messages = [System.Collections.Generic.List[string]]::new()
        try {
            $output = & $Read $path 3>&1
            foreach ($item in @($output)) {
                if ($item -is [System.Management.Automation.WarningRecord]) { $messages.Add($item.Message) }
            }
        } catch {
            $messages.Add($_.Exception.Message)
        }
        , $messages.ToArray()
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'AppRecordPath', 'TestRecord', 'VaultInstalled', 'WriteRecord'
        )
    }
}


Describe 'Import-TestCredentialRecord' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ Drive = $TestDrive } {
            param($Drive)
            # Every test starts from a profile with no record folder, whichever ran before it.
            $script:TestRecord = Join-Path -Path (Join-Path -Path $Drive -ChildPath 'creds') -ChildPath 'example.record.json'
            Remove-Item -LiteralPath (Split-Path -Path $script:TestRecord -Parent) -Recurse -Force -ErrorAction SilentlyContinue
            $script:WriteRecord = {
                param([string]$Json)
                $null = New-Item -ItemType Directory -Path (Split-Path -Path $script:TestRecord -Parent) -Force
                [System.IO.File]::WriteAllText($script:TestRecord, $Json)
            }

            # The machine that runs the suite may have SecretManagement and a real store. The
            # vault is absent, or present and empty, as the case says, and never the real one.
            $script:VaultInstalled = $false
            Mock Get-Module {
                if ($script:VaultInstalled -and "$Name" -eq 'Microsoft.PowerShell.SecretManagement') {
                    [PSCustomObject]@{ Name = 'stub' }
                }
            } -ParameterFilter { $ListAvailable -and "$Name" -like 'Microsoft.PowerShell.Secret*' }
            Mock Import-Module { } -ParameterFilter { "$Name" -like 'Microsoft.PowerShell.Secret*' }
            Mock Get-Secret { }
        }
    }

    Context 'Parameter Validation' {

        It 'makes <Name> mandatory, so no reader takes a sentence written for another record' -ForEach @(
            @{ Name = 'RewriteHint' }
            @{ Name = 'MissingRecordMessage' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Name = $Name } {
                $parameter = (Get-Command -Name Import-TestCredentialRecord).Parameters[$Name]
                $attributes = @($parameter.Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] })

                $attributes | Should-BeCollection -Count 1
                $attributes[0].Mandatory | Should-BeTrue
            }
        }
    }

    Context 'Core Functionality' {

        It 'ends the message with what the caller passed as -RewriteHint when the record <Failure>' -ForEach $script:Failure {
            if ($WindowsOnly -and -not $script:OnWindows) {
                Set-ItResult -Skipped -Because 'the protected value is bound to a Windows user'
                return
            }
            $fields = @{ baseUrl = 'https://x.example.com'; username = 'svc' }
            $read = {
                param($Path)
                InModuleScope TestEnvironment -Parameters @{ Path = $Path } {
                    $readArgs = @{
                        Path = $Path
                        Required = 'baseUrl', 'username'
                        SecretField = 'clientSecretProtected'
                        MissingRecordMessage = 'Connect first.'
                        RewriteHint = 'Connect again and save the secret.'
                    }
                    Import-TestCredentialRecord @readArgs
                }
            }
            $failureArgs = @{
                Kind = $Kind
                Fields = $fields
                Drop = 'username'
                SecretField = 'clientSecretProtected'
                Value = 'value'
                Read = $read
            }

            $messages = Get-RecordFailureMessage @failureArgs

            $messages | Should-BeCollection -Count 1
            $messages[0] | Should-BeLikeString '*. Connect again and save the secret.*'
            $messages[0] | Should-NotBeLikeString '*New-TestServiceApp*'
        }

        It 'warns when the secret is stored unprotected, and still returns it' {
            InModuleScope TestEnvironment {
                & $script:WriteRecord (@{ baseUrl = 'x'; protection = 'None'; tokenProtected = 'plain' } | ConvertTo-Json)
                $read = Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -SecretField tokenProtected -SecretLabel token -WarningVariable warnings -WarningAction SilentlyContinue
                $read | Should-HaveType 'TestCredentialRecord'
                $read.Secret | Should-Be 'plain'
                $read.Protection | Should-Be 'None'
                @($warnings | Where-Object { $_ -like '*token*unprotected*' }).Count | Should-Be 1
            }
        }

        Context 'A record <Reader> reads' -ForEach $script:Reader {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Get-OneLoginAppCredential finds its records through this; the path is set by
                    # the test.
                    Mock Get-OneLoginAppSecretRecord {
                        [PSCustomObject]@{
                            Path = $script:AppRecordPath
                            AppKey = 'portal'
                            AppName = 'ZZ-TEST-portal'
                            AppId = '42'
                            Subdomain = 'contoso'
                            Protection = 'None'
                            ClientId = 'client-1'
                        }
                    }
                }
                $script:Read = {
                    param($Path)
                    InModuleScope TestEnvironment -Parameters @{ Path = $Path; Reader = $Reader } {
                        if ($Reader -eq 'Get-OneLoginAppCredential') {
                            $script:AppRecordPath = $Path
                            Get-OneLoginAppCredential -Subdomain 'contoso'
                        } else {
                            & $Reader -Path $Path
                        }
                    }
                }
                $script:FailureArgs = @{
                    Fields = $Fields
                    Drop = $Drop
                    SecretField = $SecretField
                    Value = $Value
                    Read = $script:Read
                }
            }

            It 'names the way that record is written when it <Failure>' -ForEach $script:Failure {
                if ($WindowsOnly -and -not $script:OnWindows) {
                    Set-ItResult -Skipped -Because 'the protected value is bound to a Windows user'
                    return
                }

                $messages = Get-RecordFailureMessage -Kind $Kind @script:FailureArgs

                $messages | Should-BeCollection -Count 1
                $messages[0] | Should-BeLikeString $Hint
                if (-not $ServiceApp) {
                    $messages[0] | Should-NotBeLikeString '*New-TestServiceApp*'
                }
            }

            It 'writes the unprotected warning as whole sentences, the instruction first' {
                $messages = Get-RecordFailureMessage -Kind 'Unprotected' @script:FailureArgs

                $messages | Should-BeCollection -Count 1
                $expected = '* is stored unprotected. To encrypt it, write the record again with -UseSecretStore. ' +
                    $Hint.Trim('*')
                if ($ServiceApp) { $expected += '*' }
                $messages[0] | Should-BeLikeString $expected
                if ($Reader -eq 'Get-OneLoginAppCredential') {
                    $messages[0] | Should-BeLikeString '*New-TestEnvironment -SaveAppSecret*'
                }
            }
        }
    }

    Context 'Error Handling' {

        BeforeEach {
            # The cases above read a vault pointer through the real function. A record refused
            # here must never get that far.
            InModuleScope TestEnvironment { Mock Get-TestVaultSecret { } }
        }

        It 'names the command to run when there is no record' {
            InModuleScope TestEnvironment {
                { Import-TestCredentialRecord -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -SecretField tokenProtected -MissingRecordMessage 'Run New-TestServiceApp first.' } |
                    Should-Throw -ExceptionMessage '*Run New-TestServiceApp first.*'
            }
        }

        It 'refuses a record missing a field the caller requires' {
            InModuleScope TestEnvironment {
                & $script:WriteRecord (@{ baseUrl = 'https://x.example.com'; protection = 'None'; tokenProtected = 'plain' } | ConvertTo-Json)
                { Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -Required baseUrl, username -SecretField tokenProtected } |
                    Should-Throw -ExceptionMessage "*'username'*"
            }
        }

        It 'refuses a record that is not JSON' {
            InModuleScope TestEnvironment {
                & $script:WriteRecord 'not json at all'
                { Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -SecretField tokenProtected } | Should-Throw -ExceptionMessage '*not valid JSON*'
            }
        }

        It 'gives no way to write the record again when the record is not JSON' {
            $path = Join-Path -Path $TestDrive -ChildPath 'broken.json'
            [System.IO.File]::WriteAllText($path, 'not json at all')

            InModuleScope TestEnvironment -Parameters @{ Path = $path } {
                $readArgs = @{
                    Path = $Path
                    SecretField = 'clientSecretProtected'
                    MissingRecordMessage = 'Connect first.'
                    RewriteHint = 'Connect again and save the secret.'
                }
                $failure = $null
                try { $null = Import-TestCredentialRecord @readArgs } catch { $failure = $_.Exception.Message }

                $failure | Should-BeLikeString '*is not valid JSON*'
                $failure | Should-NotBeLikeString '*Connect again*'
            }
        }

        It 'refuses a vault pointer that names no vault or secret' {
            InModuleScope TestEnvironment {
                & $script:WriteRecord (@{ baseUrl = 'x'; protection = 'SecretStore'; vaultName = 'LabVault' } | ConvertTo-Json)
                { Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -SecretField tokenProtected -SecretLabel key } |
                    Should-Throw -ExceptionMessage '*does not name the vault or secret*'
                Should-NotInvoke Get-TestVaultSecret
            }
        }

        It 'refuses a record marked protected that carries no protected value' {
            InModuleScope TestEnvironment {
                & $script:WriteRecord (@{ baseUrl = 'x'; protection = 'DPAPI' } | ConvertTo-Json)
                { Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -SecretField privateJwkProtected -SecretLabel key } |
                    Should-Throw -ExceptionMessage '*no protected key*'
            }
        }

        It 'explains a record that another user or machine wrote rather than failing opaquely' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                & $script:WriteRecord (@{ baseUrl = 'x'; protection = 'DPAPI'; tokenProtected = '01000000d08c9ddf0115d1118c7a00c04fc297eb0100000000' } | ConvertTo-Json)
                { Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -SecretField tokenProtected } | Should-Throw -ExceptionMessage '*could not be decrypted*'
            }
        }

        It 'refuses a record that yields an empty secret' {
            InModuleScope TestEnvironment {
                & $script:WriteRecord (@{ baseUrl = 'x'; protection = 'None'; tokenProtected = '' } | ConvertTo-Json)
                { Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -SecretField tokenProtected -WarningAction SilentlyContinue } |
                    Should-Throw -ExceptionMessage '*yielded no secret*'
            }
        }
    }
}
