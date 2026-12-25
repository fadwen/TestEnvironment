#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    OneLogin answers a failure in three shapes, one for each generation of its API, and the
    request function reduces each to one OneLoginErrorDetail. Invoke-OneLoginRequest.Tests.ps1
    pins the messages that reach a caller; this pins the object they are built from.

    Nothing is mocked and nothing is sent: each case is an error record built here.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-OneLoginErrorDetail' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'reads the status, the error name and the message from the <Shape> shape' -ForEach @(
            @{
                Shape = 'users'
                Body = '{"name":"UnprocessableEntityError","message":"Validation failed","statusCode":422}'
                Status = 422
                Summary = 'UnprocessableEntityError: Validation failed'
            }
            @{
                Shape = 'roles'
                Body = '{"status":404,"error":"NotFoundError","description":"Resource not found"}'
                Status = 404
                Summary = 'NotFoundError: Resource not found'
            }
            @{
                Shape = 'version 1'
                Body = '{"status":{"error":true,"code":400,"type":"bad request","message":"Bad input"}}'
                Status = 400
                Summary = 'bad request: Bad input'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Body = $Body; Status = $Status; Summary = $Summary } {
                param($Body, $Status, $Summary)
                $category = [System.Management.Automation.ErrorCategory]::InvalidResult
                $record = [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new('The request failed.'), 'OneLoginTestFailure', $category, $null)
                $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($Body)

                $detail = Get-OneLoginErrorDetail -ErrorRecord $record

                $detail | Should-HaveType 'OneLoginErrorDetail'
                $detail.Status | Should-Be $Status
                $detail.Summary | Should-Be $Summary
            }
        }
    }
}
