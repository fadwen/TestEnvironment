#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The error record for a failure the module detects itself.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-TestErrorRecord' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'carries the message, the ID, the category and the target' {
            InModuleScope TestEnvironment {
                $record = New-TestErrorRecord -Message 'It exists.' -ErrorId 'ThingExists' -Category ResourceExists -TargetObject 'thing'

                $record | Should-HaveType ([System.Management.Automation.ErrorRecord])
                $record.Exception | Should-HaveType ([System.InvalidOperationException])
                $record.Exception.Message | Should-Be 'It exists.'
                $record.FullyQualifiedErrorId | Should-Be 'ThingExists'
                "$($record.CategoryInfo.Category)" | Should-Be 'ResourceExists'
                $record.TargetObject | Should-Be 'thing'
                $record.Exception.InnerException | Should-BeNull
            }
        }

        It 'keeps the failure it adds context to as the inner exception' {
            InModuleScope TestEnvironment {
                $original = [System.Net.WebException]::new('HTTP 403')
                $record = New-TestErrorRecord -Message 'Could not create it.' -ErrorId 'NotCreated' -Category NotSpecified -InnerException $original

                $record.Exception.Message | Should-Be 'Could not create it.'
                $record.Exception.InnerException | Should-BeSame $original
            }
        }
    }
}
