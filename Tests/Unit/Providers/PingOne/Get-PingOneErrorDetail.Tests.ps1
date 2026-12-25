#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Reading a failed PingOne response. The function takes an error record and returns one object,
    so nothing is mocked: each test builds the record Invoke-TestWebRequest would have thrown, with
    the body in ErrorDetails, and reads what comes back.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'NewFailure'
        )
    }
}

Describe 'Get-PingOneErrorDetail' -Tag 'Unit', 'Private' {

    BeforeAll {
        InModuleScope TestEnvironment {
            $script:NewFailure = {
                param([int]$StatusCode, [string]$Body)
                $errorArgs = @{
                    Method = 'POST'
                    Uri = 'https://api.pingone.example/v1/environments/e/groups'
                    StatusCode = $StatusCode
                    Body = $Body
                }
                New-TestWebRequestError @errorArgs
            }
        }
    }

    Context 'Parameter Validation' {

        It 'requires the error record' {
            InModuleScope TestEnvironment {
                $expectedType = [System.Management.Automation.ErrorRecord]
                Get-Command -Name Get-PingOneErrorDetail |
                    Should-HaveParameter -ParameterName ErrorRecord -Type $expectedType -Mandatory
            }
        }
    }

    Context 'Core Functionality' {

        It 'returns a PingOneErrorDetail with the code, the first detail and the correlation id' {
            InModuleScope TestEnvironment {
                $body = '{"id":"c0ffee","code":"INVALID_DATA","message":"The request could not be completed.",' +
                    '"details":[{"code":"UNIQUENESS_VIOLATION","target":"name","message":"taken"}]}'
                $record = & $script:NewFailure 400 $body

                $detail = @(Get-PingOneErrorDetail -ErrorRecord $record)

                $detail | Should-BeCollection -Count 1
                $detail[0] | Should-HaveType 'PingOneErrorDetail'
                $detail[0].Status | Should-Be 400
                $detail[0].Code | Should-Be 'INVALID_DATA'
                $detail[0].Target | Should-Be 'name'
                $detail[0].Message | Should-Be 'taken'
                $detail[0].CorrelationId | Should-Be 'c0ffee'
                $detail[0].Summary | Should-Be 'INVALID_DATA on name: taken (correlation id c0ffee)'
                $names = $detail[0].PSObject.Properties.Name -join ','
                $names | Should-Be 'Status,Code,Message,Target,CorrelationId,Summary'
            }
        }

        It 'keeps the top-level message when the body has no details' {
            InModuleScope TestEnvironment {
                $record = & $script:NewFailure 404 '{"id":"abc","code":"NOT_FOUND","message":"gone"}'

                $detail = Get-PingOneErrorDetail -ErrorRecord $record

                $detail | Should-HaveType 'PingOneErrorDetail'
                $detail.Status | Should-Be 404
                $detail.Code | Should-Be 'NOT_FOUND'
                $detail.Target | Should-BeNull
                $detail.Summary | Should-Be 'NOT_FOUND: gone (correlation id abc)'
            }
        }
    }

    Context 'Error Handling' {

        It 'uses a body that is not JSON as the message, on one line' {
            InModuleScope TestEnvironment {
                $record = & $script:NewFailure 502 "Bad`r`n  Gateway"

                $detail = Get-PingOneErrorDetail -ErrorRecord $record

                $detail | Should-HaveType 'PingOneErrorDetail'
                $detail.Status | Should-Be 502
                $detail.Code | Should-BeNull
                $detail.Message | Should-Be 'Bad Gateway'
                $detail.Summary | Should-Be 'Bad Gateway'
            }
        }

        It 'falls back to the exception message when there is no response and no body' {
            InModuleScope TestEnvironment {
                $exception = [System.InvalidOperationException]::new('The remote name could not be resolved')
                $category = [System.Management.Automation.ErrorCategory]::ConnectionError
                $record = [System.Management.Automation.ErrorRecord]::new($exception, 'NoReply', $category, $null)

                $detail = Get-PingOneErrorDetail -ErrorRecord $record

                $detail | Should-HaveType 'PingOneErrorDetail'
                $detail.Status | Should-Be 0
                $detail.Code | Should-BeNull
                $detail.Summary | Should-Be 'The remote name could not be resolved'
            }
        }
    }
}
