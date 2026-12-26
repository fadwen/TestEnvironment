#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Until it runs, the session's password and cookie sit in a module variable. Pinned: that it
    clears the variable itself, and that it is silent when nothing is connected.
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
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Disconnect-FreeIPAEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    Context 'Core Functionality' {

        It 'clears the connection, and says which' {
            InModuleScope TestEnvironment {
                $script:FreeIPAConnection = @{ BaseUrl = 'https://ipa.example.com'; Identity = 'admin'; Client = $null }
                $r = Disconnect-FreeIPAEnvironment -PassThru -Confirm:$false
                $r.BaseUrl | Should-Be 'https://ipa.example.com'
                $script:FreeIPAConnection | Should-BeNull
            }
        }

        It 'is silent when nothing is connected' {
            InModuleScope TestEnvironment {
                $script:FreeIPAConnection = $null

                # A throw here fails the test.
                Disconnect-FreeIPAEnvironment -Confirm:$false
                $script:FreeIPAConnection | Should-BeNull
            }
        }
    }
}
