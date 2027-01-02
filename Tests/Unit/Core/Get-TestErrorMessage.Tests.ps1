#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Messages that quote another error put one period after it. This is the function that makes
    that one period, whatever the quoted text ends with.
#>

BeforeDiscovery {
    $script:Messages = @(
        @{ Why = 'a message with no period'; Message = 'The vault is locked'; Expected = 'The vault is locked' }
        @{ Why = 'a message ending with a period'; Message = 'The vault is locked.'; Expected = 'The vault is locked' }
        @{ Why = 'a message ending with a period and a line break'; Message = "The vault is locked.`r`n"; Expected = 'The vault is locked' }
        @{ Why = 'a message ending with an ellipsis'; Message = 'Still waiting...'; Expected = 'Still waiting' }
        @{ Why = 'a message ending with a period and a space'; Message = 'The vault is locked. '; Expected = 'The vault is locked' }
        @{ Why = 'a message ending with periods between spaces'; Message = 'The vault is locked. .'; Expected = 'The vault is locked' }
        @{ Why = 'a message ending with periods between line breaks'; Message = "The vault is locked.`r`n."; Expected = 'The vault is locked' }
        @{ Why = 'a message ending with a non-breaking space'; Message = "The vault is locked.$([char]0x00A0)"; Expected = 'The vault is locked' }
        @{ Why = 'a message with periods inside it'; Message = 'Version 1.2.3 is not supported.'; Expected = 'Version 1.2.3 is not supported' }
        @{ Why = 'a message ending with a question mark'; Message = 'Is the vault locked?'; Expected = 'Is the vault locked?' }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-TestErrorMessage' -Tag 'Unit', 'Private' {

    Context 'Parameter Validation' {

        It 'takes an error record or a text, and one of them is mandatory' {
            InModuleScope TestEnvironment {
                $command = Get-Command -Name Get-TestErrorMessage
                $command |
                    Should-HaveParameter -ParameterName ErrorRecord -Type ([System.Management.Automation.ErrorRecord]) -Mandatory
                $command | Should-HaveParameter -ParameterName Text -Type ([string]) -Mandatory
                $command.DefaultParameterSet | Should-Be 'ErrorRecord'
            }
        }
    }

    Context 'Core Functionality' {

        It 'returns <Why> without its trailing periods' -ForEach $script:Messages {
            InModuleScope TestEnvironment -Parameters @{ Message = $Message; Expected = $Expected } {
                $record = [System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($Message), 'Test',
                    [System.Management.Automation.ErrorCategory]::NotSpecified, $null)

                $result = Get-TestErrorMessage -ErrorRecord $record

                $result | Should-HaveType ([string])
                [string]::Equals($result, $Expected, [System.StringComparison]::Ordinal) | Should-BeTrue
            }
        }

        It 'returns <Why> without its trailing periods when it is given as text' -ForEach $script:Messages {
            InModuleScope TestEnvironment -Parameters @{ Message = $Message; Expected = $Expected } {
                $result = Get-TestErrorMessage -Text $Message

                $result | Should-HaveType ([string])
                [string]::Equals($result, $Expected, [System.StringComparison]::Ordinal) | Should-BeTrue
            }
        }

        It 'returns an empty string for a text that says nothing' -ForEach @(
            @{ Message = '' }
            @{ Message = ' . ' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Message = $Message } {
                $result = Get-TestErrorMessage -Text $Message

                Should-HaveType -Actual $result -Expected ([string])
                $result | Should-Be ''
            }
        }

        It 'gives one period where a message quotes an error caught in a catch block' {
            InModuleScope TestEnvironment {
                $sentence = try {
                    throw [System.IO.IOException]::new('The file is in use.')
                } catch {
                    "Could not write it: $(Get-TestErrorMessage -ErrorRecord $_). It is skipped."
                }

                $sentence | Should-Be 'Could not write it: The file is in use. It is skipped.'
            }
        }

        It 'reads the exception and not the error details, which can hold a response body' {
            InModuleScope TestEnvironment {
                $record = [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new('Request failed.'), 'Test',
                    [System.Management.Automation.ErrorCategory]::NotSpecified, $null)
                $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"secret":"body"}')

                Get-TestErrorMessage -ErrorRecord $record | Should-Be 'Request failed'
            }
        }

        It 'names the exception type when the message is <Why>' -ForEach @(
            @{ Why = 'only periods'; Message = '...' }
            @{ Why = 'only whitespace'; Message = '   ' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Message = $Message } {
                $record = [System.Management.Automation.ErrorRecord]::new(
                    [System.TimeoutException]::new($Message), 'Test',
                    [System.Management.Automation.ErrorCategory]::NotSpecified, $null)

                Get-TestErrorMessage -ErrorRecord $record | Should-Be 'System.TimeoutException'
            }
        }
    }
}
