#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The record is found again by the host of the instance it belongs to, so the name has to
    come from the host alone and never from text that is not a URL.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-AuthentikCredentialPath' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'names the record by the instance host in the shared credential folder' {
            InModuleScope TestEnvironment {
                # Where that folder is belongs to Export-TestCredentialRecord.Tests.ps1.
                Mock Get-TestCredentialRoot { 'TestDrive:/.testenvironment' }

                Get-AuthentikCredentialPath -BaseUrl 'https://auth.example.com:9443/' |
                    Should-Be (Join-Path -Path 'TestDrive:/.testenvironment' -ChildPath 'auth.example.com.serviceaccount.json')
            }
        }

        It 'returns a caller-supplied path without the white space around it' {
            InModuleScope TestEnvironment {
                Get-AuthentikCredentialPath -BaseUrl 'https://auth.example.com' -Path ' C:\elsewhere\x.json ' |
                    Should-Be 'C:\elsewhere\x.json'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses text that is not a URL' {
            InModuleScope TestEnvironment {
                { Get-AuthentikCredentialPath -BaseUrl 'not a url' } | Should-Throw -ExceptionMessage '*is not a usable URL*'
            }
        }
    }
}
