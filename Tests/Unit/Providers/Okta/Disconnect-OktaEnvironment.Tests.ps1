#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Disconnect-OktaEnvironment is four lines, and the reason it gets its own suite is that
    all four are about a live credential.

    Until it runs, an SSWS token or a bearer token sits in a module-scoped variable that
    anything else in the session can read. So the properties worth pinning are that it actually
    clears (rather than clearing a copy), that it is honest under -WhatIf rather than reporting
    success while leaving the credential in place, and that calling it when nothing is connected
    is a no-op rather than an error - because the natural place to put it is a finally block,
    where throwing would mask whatever really went wrong.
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


Describe 'Disconnect-OktaEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            $script:OktaConnection = @{
                OrgUrl = 'https://trial-1.okta.com'
                AuthorizationHeader = 'SSWS a-real-looking-token'
                AuthType = 'ApiToken'
                Prefix = 'OKTALAB'
                EmailDomain = 'oktalab.example.com'
            }
        }
    }

    Context 'Core Functionality' {

        It 'clears the stored credential' {
            InModuleScope TestEnvironment {
                Disconnect-OktaEnvironment -Confirm:$false

                Get-OktaConnection -AllowNone | Should-BeNull
            }
        }

        It 'leaves no Authorization header behind anywhere in module state' {
            # Clearing a copy rather than the variable itself would pass the test above while the
            # token stayed readable.
            InModuleScope TestEnvironment {
                Disconnect-OktaEnvironment -Confirm:$false

                $script:OktaConnection | Should-BeNull
            }
        }

        It 'keeps the credential under -WhatIf' {
            # A disconnect that reports success under -WhatIf while leaving a live token in the
            # session is the worst possible direction for this particular function to be wrong in.
            InModuleScope TestEnvironment {
                Disconnect-OktaEnvironment -WhatIf

                (Get-OktaConnection).AuthorizationHeader | Should-Be 'SSWS a-real-looking-token'
            }
        }

        It 'is a no-op when nothing is connected' {
            # It belongs in a finally block, where throwing would mask the real failure.
            InModuleScope TestEnvironment {
                $script:OktaConnection = $null

                Disconnect-OktaEnvironment -Confirm:$false

                Get-OktaConnection -AllowNone | Should-BeNull
                Should-NotInvoke Write-TestMessage
            }
        }

        It 'names the org it is disconnecting from' {
            InModuleScope TestEnvironment {
                Disconnect-OktaEnvironment -Confirm:$false
                Should-Invoke Write-TestMessage -Times 1 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'makes the next call demand a reconnection rather than failing obscurely' {
            InModuleScope TestEnvironment {
                Disconnect-OktaEnvironment -Confirm:$false

                { Get-OktaConnection } | Should-Throw -ExceptionMessage '*Connect-TestEnvironment -Provider Okta*'
            }
        }
    }
}
