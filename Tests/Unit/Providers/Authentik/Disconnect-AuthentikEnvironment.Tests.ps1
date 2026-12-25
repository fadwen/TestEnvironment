#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Until it runs, a bearer token sits in a module variable. Pinned: that it clears the
    variable itself, and that a preview does not.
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


Describe 'Disconnect-AuthentikEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:AuthentikConnection = @{
                BaseUrl = 'https://auth.example.com'
                AuthorizationHeader = 'Bearer ak-token'
                Identity = 'akadmin'
            }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { $script:AuthentikConnection = $null }
    }

    Context 'Core Functionality' {

        It 'clears the connection, and says which without the token' {
            InModuleScope TestEnvironment {
                $result = Disconnect-AuthentikEnvironment -Confirm:$false -PassThru

                $script:AuthentikConnection | Should-BeNull
                $result.BaseUrl | Should-Be 'https://auth.example.com'
                ($result | ConvertTo-Json -Depth 3) | Should-NotMatchString 'ak-token'
            }
        }

        It 'keeps the connection under -WhatIf' {
            InModuleScope TestEnvironment {
                Disconnect-AuthentikEnvironment -WhatIf -PassThru | Should-BeNull

                $script:AuthentikConnection.AuthorizationHeader | Should-Be 'Bearer ak-token'
            }
        }

        It 'does nothing when nothing is connected' {
            InModuleScope TestEnvironment {
                $script:AuthentikConnection = $null

                Disconnect-AuthentikEnvironment -Confirm:$false -PassThru | Should-BeNull
            }
        }
    }
}
