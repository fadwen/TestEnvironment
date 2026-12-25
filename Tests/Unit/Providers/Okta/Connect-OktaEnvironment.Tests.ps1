#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Connect-OktaEnvironment is worth pinning because it is the only place a live credential
    is turned into module state, and because it has two failure modes that are silent rather
    than loud: storing a credential that was never validated, and returning the Authorization
    header in the -PassThru object where it lands in transcripts.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
    Justification = 'Fake tokens in a suite that never reaches a tenant. There is no real secret to protect.')]
param()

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


Describe 'Connect-OktaEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Invoke-OktaRequest { @() }
            $script:OktaConnection = $null
        }
    }

    Context 'Core Functionality' {

        It 'never returns the Authorization header' {
            # The PassThru object ends up in transcripts and in PassThru result bundles.
            InModuleScope TestEnvironment {
                $token = ConvertTo-SecureString 'good' -AsPlainText -Force
                $c = Connect-OktaEnvironment -OrgUrl 'https://trial-1.okta.com' -ApiToken $token -PassThru
                $c | Should-HaveType 'OktaConnection'

                $c.PSObject.Properties.Name | Should-NotContainCollection 'AuthorizationHeader'
            }
        }

        It 'rewrites the admin host to the API host' {
            # Pasting the admin console address is the most common way to get this wrong, and every
            # call then 404s without naming the cause.
            InModuleScope TestEnvironment {
                $token = ConvertTo-SecureString 'good' -AsPlainText -Force
                $environmentArgs = @{
                    OrgUrl = 'https://trial-1-admin.okta.com'
                    ApiToken = $token
                    PassThru = $true
                    WarningAction = 'SilentlyContinue'
                }
                $c = Connect-OktaEnvironment @environmentArgs

                $c.OrgUrl | Should-Be 'https://trial-1.okta.com'
            }
        }

        It 'records the prefix upper-cased and the seed marker derived from it' {
            InModuleScope TestEnvironment {
                $token = ConvertTo-SecureString 'good' -AsPlainText -Force
                $null = Connect-OktaEnvironment -OrgUrl 'https://trial-1.okta.com' -ApiToken $token -Prefix 'contoso'

                $conn = Get-OktaConnection
                $conn.Prefix | Should-Be 'CONTOSO'
                $conn.SeedMarker | Should-Be '[contoso-seed]'
            }
        }
    }

    Context 'Error Handling' {

        It 'validates the credential before storing it' {
            # A bad token accepted here and rejected on the first real call produces an error about
            # users when the problem is the credential.
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { throw 'Okta GET /api/v1/users failed with HTTP 401' }

                $token = ConvertTo-SecureString 'bad' -AsPlainText -Force
                { Connect-OktaEnvironment -OrgUrl 'https://trial-1.okta.com' -ApiToken $token } |
                    Should-Throw -ExceptionMessage '*Could not authenticate*'

                Get-OktaConnection -AllowNone | Should-BeNull
            }
        }
    }
}
