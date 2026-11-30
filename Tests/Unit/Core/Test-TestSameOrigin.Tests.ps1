#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.1.0' }

<#
    The request functions follow a next-page link that a response names, and send the
    authorization header with it. This is the test that decides whether the link is on the
    origin the credential was meant for.
#>

BeforeDiscovery {
    $script:Same = @(
        @{ Uri = 'https://example.okta.com/api/v1/users?after=a'; Reference = 'https://example.okta.com/api/v1/users' }
        @{ Uri = 'https://EXAMPLE.okta.com/api/v1/users'; Reference = 'https://example.okta.com/api/v1/groups' }
        @{ Uri = 'HTTPS://example.okta.com/x'; Reference = 'https://example.okta.com/y' }
        @{ Uri = 'https://example.okta.com:443/x'; Reference = 'https://example.okta.com/y' }
        @{ Uri = 'http://localhost:8080/a'; Reference = 'http://localhost:8080/b' }
    )
    $script:Different = @(
        @{ Why = 'another host'; Uri = 'https://elsewhere.example/api/v1/users'; Reference = 'https://example.okta.com/api/v1/users' }
        @{ Why = 'a host that only ends the same'; Uri = 'https://evil-example.okta.com/x'; Reference = 'https://example.okta.com/x' }
        @{ Why = 'a host that only starts the same'; Uri = 'https://example.okta.com.elsewhere.example/x'; Reference = 'https://example.okta.com/x' }
        @{ Why = 'the expected host placed in the user part'; Uri = 'https://example.okta.com@elsewhere.example/x'; Reference = 'https://example.okta.com/x' }
        @{ Why = 'another scheme'; Uri = 'http://example.okta.com/x'; Reference = 'https://example.okta.com/x' }
        @{ Why = 'another port'; Uri = 'https://example.okta.com:8443/x'; Reference = 'https://example.okta.com/x' }
        @{ Why = 'a relative address'; Uri = '/api/v1/users?after=a'; Reference = 'https://example.okta.com/x' }
        @{ Why = 'two rooted paths, which are file addresses on Linux and macOS'; Uri = '/a'; Reference = '/b' }
        @{ Why = 'two file addresses on one host'; Uri = 'file://server/share/a'; Reference = 'file://server/share/b' }
        @{ Why = 'two ftp addresses on one host'; Uri = 'ftp://example.okta.com/a'; Reference = 'ftp://example.okta.com/b' }
        @{ Why = 'an empty address'; Uri = ''; Reference = 'https://example.okta.com/x' }
        @{ Why = 'an empty reference'; Uri = 'https://example.okta.com/x'; Reference = '' }
        @{ Why = 'text that is not an address'; Uri = 'not an address'; Reference = 'https://example.okta.com/x' }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Test-TestSameOrigin' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'is true for <Uri> against <Reference>' -ForEach $script:Same {
            InModuleScope TestEnvironment -Parameters @{ Uri = $Uri; Reference = $Reference } {
                $result = Test-TestSameOrigin -Uri $Uri -Reference $Reference

                $result | Should-HaveType ([bool])
                $result | Should-BeTrue
            }
        }

        It 'is false for <Why>' -ForEach $script:Different {
            InModuleScope TestEnvironment -Parameters @{ Uri = $Uri; Reference = $Reference } {
                $result = Test-TestSameOrigin -Uri $Uri -Reference $Reference

                $result | Should-HaveType ([bool])
                $result | Should-BeFalse
            }
        }
    }
}
