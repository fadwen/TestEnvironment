#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    How long a provider waits before it sends a failed request again.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-TestRetryDelay' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'waits <Expected> seconds after attempt <Attempt> with the Retry-After header <Header>' -ForEach @(
            @{ Attempt = 1; Header = $null; Expected = 2 }
            @{ Attempt = 3; Header = $null; Expected = 8 }
            @{ Attempt = 9; Header = $null; Expected = 60 }
            @{ Attempt = 1; Header = '7'; Expected = 7 }
            @{ Attempt = 1; Header = '3600'; Expected = 60 }
            @{ Attempt = 2; Header = '0'; Expected = 4 }
            @{ Attempt = 2; Header = 'Wed, 21 Oct 2026 07:28:00 GMT'; Expected = 4 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Attempt = $Attempt; Header = $Header; Expected = $Expected } {
                param($Attempt, $Header, $Expected)
                $headers = @{}
                if ($Header) { $headers['Retry-After'] = $Header }
                $record = New-TestWebRequestError -Method GET -Uri 'https://lab.example.com' -StatusCode 503 -Headers $headers

                $seconds = Get-TestRetryDelay -ErrorRecord $record -Attempt $Attempt

                $seconds | Should-HaveType ([int])
                $seconds | Should-Be $Expected
            }
        }

        It 'backs off when no answer arrived' {
            InModuleScope TestEnvironment {
                $record = [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new('closed'), 'Dropped', 'ConnectionError', $null)

                Get-TestRetryDelay -ErrorRecord $record -Attempt 2 | Should-Be 4
            }
        }

        It 'waits <Expected> seconds after attempt <Attempt> for a Retry-After value of <Value>' -ForEach @(
            @{ Attempt = 1; Value = '37'; Expected = 37 }
            @{ Attempt = 1; Value = '3600'; Expected = 60 }
            @{ Attempt = 3; Value = ''; Expected = 8 }
            @{ Attempt = 3; Value = 'soon'; Expected = 8 }
        ) {
            # A request inside a Graph batch gives the value itself, not an error record.
            InModuleScope TestEnvironment -Parameters @{ Attempt = $Attempt; Value = $Value; Expected = $Expected } {
                param($Attempt, $Value, $Expected)
                $seconds = Get-TestRetryDelay -RetryAfter $Value -Attempt $Attempt

                $seconds | Should-HaveType ([int])
                $seconds | Should-Be $Expected
            }
        }
    }
}
