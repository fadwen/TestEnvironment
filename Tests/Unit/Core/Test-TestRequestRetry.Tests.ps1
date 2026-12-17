#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The rule every REST provider asks before it sends a failed request again.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Test-TestRequestRetry' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'answers <Expected> for <Method> with status <Status> and the error <ErrorId>' -ForEach @(
            foreach ($verb in 'GET', 'DELETE', 'POST', 'PUT', 'PATCH') {
                @{ Method = $verb; Status = 429; ErrorId = 'TestWebRequest.HTTP429'; Expected = $true }
                @{ Method = $verb; Status = 500; ErrorId = 'TestWebRequest.HTTP500'; Expected = $true }
                @{ Method = $verb; Status = 503; ErrorId = 'TestWebRequest.HTTP503'; Expected = $true }
                @{ Method = $verb; Status = 404; ErrorId = 'TestWebRequest.HTTP404'; Expected = $false }
                @{ Method = $verb; Status = 0; ErrorId = 'Dropped'; Expected = $verb -in 'GET', 'DELETE' }
                @{ Method = $verb; Status = 0; ErrorId = 'TestWebRequestRedirectRefused,Invoke-TestWebRequest'; Expected = $false }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Method = $Method; Status = $Status; ErrorId = $ErrorId; Expected = $Expected } {
                param($Method, $Status, $ErrorId, $Expected)
                $record = [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new('failed'), $ErrorId, 'ConnectionError', $null)

                $answer = Test-TestRequestRetry -ErrorRecord $record -Method $Method -StatusCode $Status

                $answer | Should-HaveType ([bool])
                $answer | Should-Be $Expected
            }
        }
    }
}
