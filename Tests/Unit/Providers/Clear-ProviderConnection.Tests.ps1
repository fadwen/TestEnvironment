#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The local half of a disconnect, for the four providers whose connection holds more than a
    variable. Each Disconnect command and the module's OnRemove handler call the same helper,
    so what is pinned here holds for both. The removal itself is in Module.Contract.Tests.ps1.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'SavedDefault'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'Provider connection cleanup' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        # Every test clears connections, so each one gets back what the one before it found.
        $script:SavedTestConnection = Save-TestModuleConnection
        InModuleScope TestEnvironment {
            $script:SavedDefault = $script:PSDefaultParameterValues
            $script:PSDefaultParameterValues = @{}
            Mock Write-Verbose { }
            # Disconnect-OneLoginEnvironment revokes the token before it clears the connection.
            Mock Invoke-TestWebRequest { }
        }
    }

    AfterEach {
        Restore-TestModuleConnection -Saved $script:SavedTestConnection
        InModuleScope TestEnvironment {
            $script:PSDefaultParameterValues = $script:SavedDefault
        }
    }

    Context 'Core Functionality' {
        It 'zeroes the <Provider> client secret and forgets the connection, through <Command>' -ForEach @(
            @{ Provider = 'PingOne'; Command = 'Clear-PingOneConnection' }
            @{ Provider = 'PingOne'; Command = 'Disconnect-PingOneEnvironment' }
            @{ Provider = 'OneLogin'; Command = 'Clear-OneLoginConnection' }
            @{ Provider = 'OneLogin'; Command = 'Disconnect-OneLoginEnvironment' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Provider = $Provider; Command = $Command } {
                $secret = ConvertTo-TestSecureString -PlainText 'example-value'
                $connection = @{
                    EnvironmentId = 'example'
                    Subdomain = 'example'
                    ApiHost = 'example.onelogin.test'
                    ClientId = 'example'
                    ClientSecret = $secret
                    AccessToken = 'example'
                }
                Set-Variable -Name "${Provider}Connection" -Scope Script -Value $connection

                $arguments = @{}
                if ((Get-Command -Name $Command).Parameters.ContainsKey('Confirm')) { $arguments['Confirm'] = $false }
                & $Command @arguments

                # A method call on a disposed SecureString throws; a property read does not.
                $failure = $null
                try { $secret.AppendChar('x') } catch { $failure = $_.Exception.GetBaseException() }
                $failure | Should-HaveType ([System.ObjectDisposedException])
                $null -eq $connection.AccessToken | Should-BeTrue
                # Left assigned and empty, not removed: under strict mode a read of a variable
                # nothing has set fails, and every check for a connection reads it.
                $left = @(Get-Variable -Name "${Provider}Connection" -Scope Script -ErrorAction SilentlyContinue)
                $left | Should-BeCollection -Count 1
                $null -eq $left[0].Value | Should-BeTrue
            }
        }

        It 'disposes the FreeIPA client and forgets the connection, through <Command>' -ForEach @(
            @{ Command = 'Clear-FreeIPAConnection' }
            @{ Command = 'Disconnect-FreeIPAEnvironment' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command } {
                $client = [PSCustomObject]@{ Disposed = 0 }
                $client | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.Disposed++ }
                $script:FreeIPAConnection = @{ BaseUrl = 'https://ipa.example.test'; Identity = 'example'; Client = $client }

                $arguments = @{}
                if ((Get-Command -Name $Command).Parameters.ContainsKey('Confirm')) { $arguments['Confirm'] = $false }
                & $Command @arguments

                $client.Disposed | Should-Be 1
                $null -eq $script:FreeIPAConnection | Should-BeTrue
            }
        }

        It 'removes the domain controller pin and forgets the AD connection, through <Command>' -ForEach @(
            @{ Command = 'Clear-ADTestConnection' }
            @{ Command = 'Disconnect-ADEnvironment' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command } {
                Set-ADTestServerPin -Server 'dc01.example.test'
                $script:ADConnection = [PSCustomObject]@{ DNSName = 'example.test' }
                $script:PSDefaultParameterValues['Other-Command:Name'] = 'kept'

                $arguments = @{}
                if ((Get-Command -Name $Command).Parameters.ContainsKey('Confirm')) { $arguments['Confirm'] = $false }
                & $Command @arguments

                $script:PSDefaultParameterValues.ContainsKey('*-AD*:Server') | Should-BeFalse
                $script:PSDefaultParameterValues.ContainsKey('*-DnsServer*:ComputerName') | Should-BeFalse
                $script:PSDefaultParameterValues['Other-Command:Name'] | Should-Be 'kept'
                $null -eq $script:ADConnection | Should-BeTrue
            }
        }
    }

    Context 'Error Handling' {
        It 'does nothing when <Name> holds no connection, and leaves it assigned' -ForEach @(
            @{ Name = 'ADConnection'; Command = 'Clear-ADTestConnection' }
            @{ Name = 'FreeIPAConnection'; Command = 'Clear-FreeIPAConnection' }
            @{ Name = 'PingOneConnection'; Command = 'Clear-PingOneConnection' }
            @{ Name = 'OneLoginConnection'; Command = 'Clear-OneLoginConnection' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Name = $Name; Command = $Command } {
                # Not connected is the variable holding $null, as the module leaves it when it loads.
                Set-Variable -Name $Name -Scope Script -Value $null

                & $Command -ErrorAction Stop

                $left = @(Get-Variable -Name $Name -Scope Script -ErrorAction SilentlyContinue)
                $left | Should-BeCollection -Count 1
                $null -eq $left[0].Value | Should-BeTrue
            }
        }
    }
}
