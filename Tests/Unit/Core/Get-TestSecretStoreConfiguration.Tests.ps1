#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }
<#
.SYNOPSIS
    Tests for the function that reads the SecretStore configuration without a prompt

.DESCRIPTION
    A mock does not reach the runspace the function makes, so the tests give it a module of their
    own, which has the two commands and asks through the host as SecretStore does.

.NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
#>

BeforeAll {
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '../../../TestEnvironment.psd1')
    }

    $script:NewStoreModule = {
        param([string]$Body)
        $modulePath = Join-Path -Path $TestDrive -ChildPath "$([guid]::NewGuid()).psm1"
        $text = "function Get-SecretStoreConfiguration { [CmdletBinding()] param() $Body }"
        [System.IO.File]::WriteAllText($modulePath, $text)
        $modulePath
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'StorePath'
        )
    }
}

Describe 'Get-TestSecretStoreConfiguration' -Tag 'Unit', 'Safety' {

    Context 'Core Functionality' {

        It 'returns what the cmdlet of the loaded module returns' {
            $path = & $script:NewStoreModule '[PSCustomObject]@{ Authentication = "None"; Interaction = "Prompt" }'
            InModuleScope TestEnvironment -Parameters @{ StorePath = $path } {
                param($StorePath)
                $script:StorePath = $StorePath
                Mock Get-Module { [PSCustomObject]@{ Path = $script:StorePath } }

                $configuration = @(Get-TestSecretStoreConfiguration)

                $configuration | Should-BeCollection -Count 1
                $configuration[0].Authentication | Should-Be 'None'
                $configuration[0].Interaction | Should-Be 'Prompt'
            }
        }
    }

    Context 'Error Handling' {

        # The host of the session that runs the tests can ask, or is started with -NonInteractive. In
        # both cases the question has to fail in the runspace.
        It 'lets a question for the password fail, where no prompt can be shown' {
            $path = & $script:NewStoreModule '$Host.UI.ReadLineAsSecureString()'
            InModuleScope TestEnvironment -Parameters @{ StorePath = $path } {
                param($StorePath)
                $script:StorePath = $StorePath
                Mock Get-Module { [PSCustomObject]@{ Path = $script:StorePath } }

                { Get-TestSecretStoreConfiguration } | Should-Throw -ExceptionMessage '*user interaction*'
            }
        }

        It 'keeps the exception of an error that is <Kind>' -ForEach @(
            @{
                Kind = 'terminating'
                Body = '$PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(' +
                    '[System.IO.IOException]::new("The file is in use."), "InUse", "ReadError", $null))'
            }
            @{
                Kind = 'not terminating'
                Body = '$PSCmdlet.WriteError([System.Management.Automation.ErrorRecord]::new(' +
                    '[System.IO.IOException]::new("The file is in use."), "InUse", "ReadError", $null))'
            }
        ) {
            $path = & $script:NewStoreModule $Body
            InModuleScope TestEnvironment -Parameters @{ StorePath = $path } {
                param($StorePath)
                $script:StorePath = $StorePath
                Mock Get-Module { [PSCustomObject]@{ Path = $script:StorePath } }

                { Get-TestSecretStoreConfiguration } |
                    Should-Throw -ExceptionType ([System.IO.IOException]) -ExceptionMessage 'The file is in use.'
            }
        }
    }
}
