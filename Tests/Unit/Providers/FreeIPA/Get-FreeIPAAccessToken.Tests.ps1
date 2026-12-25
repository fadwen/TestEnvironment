#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The session cookie is the credential a script would need to call the API as the seed's
    identity. Pinned: the cookie comes back as a SecureString unless plain text is asked for by
    name, and nothing is returned when the connection holds no session.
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


Describe 'Get-FreeIPAAccessToken' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $jar = [System.Net.CookieContainer]::new()
            $jar.Add([uri]'https://ipa.example.com', [System.Net.Cookie]::new('ipa_session', 'SESSION-COOKIE'))
            $script:FreeIPAConnection = @{ BaseUrl = 'https://ipa.example.com'; Identity = 'zz-test-automation'; AuthType = 'ServiceAccount'; Cookies = $jar; Password = 'SECRET' }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { $script:FreeIPAConnection = $null }
    }

    Context 'Core Functionality' {

        It 'returns the session cookie as a SecureString, and as text only when asked by name' {
            InModuleScope TestEnvironment {
                $t = Get-FreeIPAAccessToken
                ($t.Token -is [System.Security.SecureString]) | Should-BeTrue
                $t.CookieName | Should-Be 'ipa_session'
                $t.Referer | Should-Be 'https://ipa.example.com/ipa'
                ($t | ConvertTo-Json -Depth 3) | Should-NotMatchString 'SESSION-COOKIE'
                ($t | ConvertTo-Json -Depth 3) | Should-NotMatchString 'SECRET'

                Get-FreeIPAAccessToken -AsPlainText | Should-Be 'SESSION-COOKIE'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses when the connection holds no session' {
            InModuleScope TestEnvironment {
                $script:FreeIPAConnection.Cookies = [System.Net.CookieContainer]::new()
                { Get-FreeIPAAccessToken } | Should-Throw -ExceptionMessage '*no session cookie*'
            }
        }

        It 'refuses when nothing is connected' {
            InModuleScope TestEnvironment {
                $script:FreeIPAConnection = $null
                { Get-FreeIPAAccessToken } | Should-Throw -ExceptionMessage '*Not connected*'
            }
        }
    }
}
