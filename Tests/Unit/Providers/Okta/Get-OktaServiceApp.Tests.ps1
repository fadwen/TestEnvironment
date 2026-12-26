#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What a person reads about the stored credential. Pinned: the private key is never returned
    unless it is asked for by name, and a key stored unencrypted is said to be.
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

Describe 'Get-OktaServiceApp' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Import-OktaAppCredential {
                [PSCustomObject]@{
                    orgUrl = 'https://trial-1.okta.com'; clientId = '0oaX'; appId = '0oaX'
                    label = 'Lab'; scopes = @('okta.users.manage'); protection = 'DPAPI'
                    vaultName = $null; secretName = $null; createdUtc = '2026-08-07T00:00:00Z'
                    privateJwk = [PSCustomObject]@{ kid = 'k'; d = 'SECRET' }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'locates the record from the connected org when -CredentialPath is only white space' {
            # A path of spaces is not a path: it once went to the import as it was given.
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-9.okta.com' } }
                Mock Get-OktaCredentialPath { 'C:\from-helper.json' }

                $null = Get-OktaServiceApp -CredentialPath '   '

                Should-Invoke Get-OktaCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $OrgUrl -eq 'https://trial-9.okta.com'
                }
                Should-Invoke Import-OktaAppCredential -Times 1 -Exactly -ParameterFilter {
                    $Path -eq 'C:\from-helper.json'
                }
            }
        }

        It 'lets the path helper decide a padded -CredentialPath' {
            InModuleScope TestEnvironment {
                Mock Get-OktaCredentialPath { 'C:\from-helper.json' }

                $null = Get-OktaServiceApp -CredentialPath '  C:\elsewhere\x.json  '

                Should-Invoke Get-OktaCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '  C:\elsewhere\x.json  '
                }
            }
        }

        It 'does not return the private key by default' {
            # Nothing in normal use needs the key in a variable, and a function that returns one by
            # default puts one in transcripts.
            InModuleScope TestEnvironment {
                $c = Get-OktaServiceApp -CredentialPath 'x'
                $c | Should-HaveType 'OktaServiceAppStatus'
                $c.PSObject.Properties.Name | Should-NotContainCollection 'PrivateJwk'
            }
        }

        It 'returns the key only when asked, and reports it as encrypted' {
            InModuleScope TestEnvironment {
                $c = Get-OktaServiceApp -CredentialPath 'x' -IncludePrivateKey -Confirm:$false
                $c.PrivateJwk.d | Should-Be 'SECRET'
                $c.Encrypted | Should-BeTrue
            }
        }

        It 'warns when the stored key is unprotected' {
            InModuleScope TestEnvironment {
                Mock Import-OktaAppCredential {
                    [PSCustomObject]@{
                        orgUrl = 'https://trial-1.okta.com'; clientId = '0oaX'; appId = '0oaX'
                        label = 'Lab'; scopes = @(); protection = 'None'
                        vaultName = $null; secretName = $null; createdUtc = $null
                        privateJwk = [PSCustomObject]@{ kid = 'k' }
                    }
                }

                $warnings = @()
                $c = Get-OktaServiceApp -CredentialPath 'x' -WarningVariable warnings -WarningAction SilentlyContinue

                $c.Encrypted | Should-BeFalse
                (@($warnings) -join ' ') | Should-MatchString 'UNENCRYPTED'
            }
        }
    }
}
