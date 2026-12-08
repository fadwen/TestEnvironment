#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    What a credential record that cannot be used tells its reader to do. The shared reader said
    "Re-run New-TestServiceApp -Force" for every provider, and two providers' records are not
    written by a service app at all: the OneLogin and PingOne connects write theirs, and a
    seeded OneLogin app's secret is written when the app is created. Their readers were sent to
    a command that could not fix the record.

    Each failure a record can produce is raised for real here, from a record written into
    TestDrive: a required field missing, a secret that is empty, a secret stored unprotected, a
    protected value this user cannot decrypt, and a vault pointer on a machine without
    SecretManagement. The round trip itself is in Export-TestCredentialRecord.Tests.ps1.
#>

BeforeDiscovery {
    $script:Failure = @(
        @{ Failure = 'has a required field missing'; Kind = 'Field'; WindowsOnly = $false }
        @{ Failure = 'yields an empty secret'; Kind = 'Empty'; WindowsOnly = $false }
        @{ Failure = 'holds the secret unprotected'; Kind = 'Unprotected'; WindowsOnly = $false }
        @{ Failure = 'cannot be decrypted by this user'; Kind = 'Dpapi'; WindowsOnly = $true }
        @{ Failure = 'points to a vault and SecretManagement is not installed'; Kind = 'Vault'; WindowsOnly = $false }
    )
    $script:Reader = @(
        @{
            Reader = 'Import-OneLoginCredential'
            Fields = @{ subdomain = 'contoso'; clientId = 'client-1' }
            Drop = 'clientId'
            Hint = '*Connect again with Connect-TestEnvironment -Provider OneLogin, giving -ClientId, -ClientSecret and -SaveSecret.*'
        }
        @{
            Reader = 'Import-PingOneCredential'
            Fields = @{ environmentId = '0e2469df-9492-43bf-b8d6-8b9023795e55'; clientId = 'client-1' }
            Drop = 'clientId'
            Hint = '*Connect again with Connect-TestEnvironment -Provider PingOne, giving -ClientSecret and -SaveSecret.*'
        }
        @{
            Reader = 'Get-OneLoginAppCredential'
            Fields = @{ appId = '42'; clientId = 'client-1' }
            Drop = 'clientId'
            Hint = '*remove the seeded apps with Remove-TestEnvironment, then seed again with -SaveAppSecret.*'
        }
    )
}

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    $script:OnWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or ($env:OS -eq 'Windows_NT')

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
            [scriptblock]$Read
        )

        $record = @{} + $Fields
        switch ($Kind) {
            'Field' { $record.Remove($Drop); $record['protection'] = 'None'; $record['clientSecretProtected'] = 'value' }
            'Empty' { $record['protection'] = 'None'; $record['clientSecretProtected'] = '' }
            'Unprotected' { $record['protection'] = 'None'; $record['clientSecretProtected'] = 'value' }
            'Dpapi' {
                $record['protection'] = 'DPAPI'
                $record['clientSecretProtected'] = '01000000d08c9ddf0115d1118c7a00c04fc297eb0100000000'
            }
            'Vault' { $record['protection'] = 'SecretStore'; $record['vaultName'] = 'Lab'; $record['secretName'] = 'Lab-x' }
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


Describe 'Import-TestCredentialRecord' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # The machine that runs the suite may have SecretManagement; the vault case is the
            # one without it.
            Mock Get-Module { } -ParameterFilter { $ListAvailable -and "$Name" -eq 'Microsoft.PowerShell.SecretManagement' }
        }
    }

    Context 'A record a service app wrote' {

        It 'says to run New-TestServiceApp again when the record <Failure>' -ForEach $script:Failure {
            if ($WindowsOnly -and -not $script:OnWindows) {
                Set-ItResult -Skipped -Because 'the protected value is bound to a Windows user'
                return
            }
            $fields = @{ baseUrl = 'https://x.example.com'; username = 'svc' }
            $read = {
                param($Path)
                InModuleScope TestEnvironment -Parameters @{ Path = $Path } {
                    Import-TestCredentialRecord -Path $Path -Required baseUrl, username -SecretField clientSecretProtected
                }
            }

            $messages = Get-RecordFailureMessage -Kind $Kind -Fields $fields -Drop 'username' -Read $read

            $messages | Should-BeCollection -Count 1
            $messages[0] | Should-BeLikeString '*Re-run New-TestServiceApp -Force.*'
        }

        It 'says what the caller passed as -RewriteHint, and not the default, when the record <Failure>' -ForEach $script:Failure {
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
                        RewriteHint = 'Connect again and save the secret.'
                    }
                    Import-TestCredentialRecord @readArgs
                }
            }

            $messages = Get-RecordFailureMessage -Kind $Kind -Fields $fields -Drop 'username' -Read $read

            $messages | Should-BeCollection -Count 1
            $messages[0] | Should-BeLikeString '*Connect again and save the secret.*'
            $messages[0] | Should-NotBeLikeString '*New-TestServiceApp*'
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
        }

        It 'names the way that record is written, and no service app, when it <Failure>' -ForEach $script:Failure {
            if ($WindowsOnly -and -not $script:OnWindows) {
                Set-ItResult -Skipped -Because 'the protected value is bound to a Windows user'
                return
            }
            $read = {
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

            $messages = Get-RecordFailureMessage -Kind $Kind -Fields $Fields -Drop $Drop -Read $read

            $messages | Should-BeCollection -Count 1
            $messages[0] | Should-BeLikeString $Hint
            $messages[0] | Should-NotBeLikeString '*New-TestServiceApp*'
        }
    }
}
