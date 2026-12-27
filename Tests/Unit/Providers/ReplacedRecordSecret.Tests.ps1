#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A bootstrap writes its record over the one before, which can be the only thing that names a secret in
    a vault. What happens to that secret is part of the one question that the command asks, and a vault
    that cannot be looked up ends it before its first change. The writer removes the secret in the end,
    which Export-TestCredentialRecord.Tests.ps1 holds, and New-EntraServiceApp.Tests.ps1 holds both for
    Entra.

    A mock cannot answer a prompt, so each command runs in a runspace whose host does, with stand-ins for
    the service.
#>

BeforeAll {
    $testRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path $testRoot -Parent
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/AnsweringHost.ps1')

    function Invoke-Bootstrap {
        param([string]$Provider, [hashtable]$OldRecord, [hashtable]$Arguments, [string]$Answer, [bool]$LookupFails)

        $recordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
        [System.IO.File]::WriteAllText($recordPath, ($OldRecord | ConvertTo-Json))
        $manifest = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'
        $answers = @{ Answer = $Answer; Argument = $manifest, $recordPath, $Provider, $Arguments, $LookupFails }
        Invoke-WithAnswer @answers -ScriptBlock {
            param($Manifest, $RecordPath, $Provider, $Arguments, $LookupFails)
            Import-Module -Name $Manifest
            & (Get-Module -Name TestEnvironment) {
                param($RecordPath, $Provider, $Arguments, $LookupFails)
                $script:Sent = [System.Collections.Generic.List[string]]::new()
                $script:RecordPathInModule = $RecordPath
                $script:LookupFails = $LookupFails
                function script:Assert-TestSecretProtection { }
                function script:Get-AuthentikCredentialPath { $script:RecordPathInModule }
                function script:Get-FreeIPACredentialPath { $script:RecordPathInModule }
                function script:Get-OktaCredentialPath { $script:RecordPathInModule }
                function script:Get-AuthentikConnection {
                    @{ BaseUrl = 'https://lab.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed' }
                }
                function script:Get-FreeIPAConnection {
                    @{ BaseUrl = 'https://lab.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed' }
                }
                function script:Get-OktaConnection {
                    @{ OrgUrl = 'https://lab.example.com'; Prefix = 'ZZ-TEST'; AuthType = 'ApiToken' }
                }
                function script:Get-TestSecretVault {
                    param($VaultName)
                    if ($script:LookupFails) { throw 'The registry cannot be read.' }
                    [PSCustomObject]@{ Name = $VaultName; ModuleName = 'Microsoft.PowerShell.SecretStore' }
                }
                function script:Initialize-TestSecretVault { $script:Sent.Add('VAULT') }
                function script:Invoke-AuthentikRequest {
                    param($Method, $Path)
                    if ($Method -ne 'GET') { $script:Sent.Add("$Method $Path") }
                }
                function script:Invoke-OktaRequest {
                    param($Method, $Path)
                    if ($Method -ne 'GET') { $script:Sent.Add("$Method $Path") }
                }
                function script:Invoke-FreeIPARequest {
                    param($Method)
                    if ($Method -ne 'user_show') { $script:Sent.Add($Method) }
                }
                $failure = $null
                try {
                    $null = & "New-${Provider}ServiceApp" @Arguments
                } catch {
                    $failure = $_.Exception.Message
                }
                [PSCustomObject]@{ Sent = $script:Sent.ToArray(); Failure = $failure }
            } $RecordPath $Provider $Arguments $LookupFails
        }
    }
}

Describe 'The vault secret of a record that a bootstrap replaces' -Tag 'Unit', 'Providers', 'Safety' {

    BeforeEach {
        # The account that the record names is gone, or is the one that is made again.
        $script:OldRecord = @{
            baseUrl = 'https://lab.example.com'; orgUrl = 'https://lab.example.com'
            username = 'zz-test-automation'; userPk = 7
            clientId = 'old'; appId = 'old'; label = 'old'; protection = 'SecretStore'; vaultName = 'OldVault'
            secretName = 'old-key'
        }
    }

    Context 'Core Functionality' {

        It 'is named in the question of New-<Provider>ServiceApp, and a No changes nothing' -ForEach @(
            @{ Provider = 'Authentik' }
            @{ Provider = 'FreeIPA' }
            @{ Provider = 'Okta' }
        ) {
            $runArgs = @{ Provider = $Provider; OldRecord = $script:OldRecord; Arguments = @{ Confirm = $true } }

            $run = Invoke-Bootstrap @runArgs -Answer 'No' -LookupFails $false

            $run.Question | Should-BeCollection -Count 1
            $expected = "*, and remove the secret 'old-key' of the previous record in vault 'OldVault'*"
            $run.Question[0] | Should-BeLikeString $expected
            $run.Output | Should-BeCollection -Count 1
            $run.Output[0].Failure | Should-BeNull
            @($run.Output[0].Sent) | Should-BeCollection -Count 0
        }

        It 'is said to be written over by New-<Provider>ServiceApp when the new one goes there' -ForEach @(
            @{ Provider = 'Authentik' }
            @{ Provider = 'FreeIPA' }
        ) {
            $script:OldRecord['secretName'] = "${Provider}Environment-lab.example.com-zz-test-automation"
            $arguments = @{ Confirm = $true; UseSecretStore = $true; VaultName = 'NewVault' }
            $runArgs = @{ Provider = $Provider; OldRecord = $script:OldRecord; Arguments = $arguments }

            $run = Invoke-Bootstrap @runArgs -Answer 'No' -LookupFails $false

            $run.Question | Should-BeCollection -Count 1
            $run.Question[0] | Should-BeLikeString "*, and write over the secret '*-zz-test-automation' of*"
            $run.Output[0].Failure | Should-BeNull
            @($run.Output[0].Sent) | Should-BeCollection -Count 0
        }
    }

    Context 'Error Handling' {

        It 'ends New-<Provider>ServiceApp before any change when its vault cannot be looked up' -ForEach @(
            @{ Provider = 'Authentik' }
            @{ Provider = 'FreeIPA' }
        ) {
            $script:OldRecord['secretName'] = "${Provider}Environment-lab.example.com-zz-test-automation"
            $arguments = @{ Confirm = $true; UseSecretStore = $true; VaultName = 'NewVault' }
            $runArgs = @{ Provider = $Provider; OldRecord = $script:OldRecord; Arguments = $arguments }

            $run = Invoke-Bootstrap @runArgs -Answer 'Yes' -LookupFails $true

            $run.Question | Should-BeCollection -Count 0
            $run.Output | Should-BeCollection -Count 1
            $run.Output[0].Failure | Should-Be 'The registry cannot be read.'
            @($run.Output[0].Sent) | Should-BeCollection -Count 0
        }
    }
}
