#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The check a bootstrap makes before it writes a credential record over one that is there.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Asked'
        )
    }
}

Describe 'Assert-TestCredentialRecordFree' -Tag 'Unit', 'Private', 'Safety' {

    BeforeAll {
        $script:Check = {
            param([string]$Path, [scriptblock]$FindAccount, [bool]$AllowUnreadable)
            InModuleScope TestEnvironment -Parameters @{ Path = $Path; FindAccount = $FindAccount; AllowUnreadable = $AllowUnreadable } {
                param($Path, $FindAccount, $AllowUnreadable)
                $checkArgs = @{
                    Path = $Path
                    ServiceUrl = 'https://lab.example.com'
                    ServiceField = 'baseUrl'
                    FindAccount = $FindAccount
                    AllowUnreadable = $AllowUnreadable
                }
                Assert-TestCredentialRecordFree @checkArgs
            }
        }
        $script:NewRecord = {
            param([string]$Text)
            $path = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
            [System.IO.File]::WriteAllText($path, $Text, [System.Text.UTF8Encoding]::new($true))
            $path
        }
    }

    Context 'Core Functionality' {

        It 'accepts <Case>, and asks for no account' -ForEach @(
            @{ Case = 'a path with no record'; Name = 'absent.json' }
            @{ Case = 'a path in a folder that does not exist'; Name = 'no-folder/absent.json' }
        ) {
            $path = Join-Path -Path $TestDrive -ChildPath $Name

            & $script:Check $path { throw 'asked' } $false | Should-BeNull

            Test-Path -LiteralPath $path | Should-BeFalse
        }

        It 'accepts a record whose account is the same one or is gone, and gives the block the record' {
            $path = & $script:NewRecord '{"baseUrl":"https://LAB.example.com/","username":"first"}'
            $script:Asked = $null

            & $script:Check $path { param($found) $script:Asked = $found.username } $false | Should-BeNull

            $script:Asked | Should-Be 'first'
        }

        It 'gives the block -FindAccountParameter as named arguments after the record' {
            $path = & $script:NewRecord '{"baseUrl":"https://lab.example.com","username":"first"}'
            InModuleScope TestEnvironment -Parameters @{ Path = $path } {
                param($Path)
                $script:Asked = $null
                $checkArgs = @{
                    Path = $Path
                    ServiceUrl = 'https://lab.example.com'
                    ServiceField = 'baseUrl'
                    FindAccount = { param($found, $Skip) $script:Asked = '{0}/{1}' -f $found.username, ($Skip -join ',') }
                    FindAccountParameter = @{ Skip = @('a', 'b') }
                }

                Assert-TestCredentialRecordFree @checkArgs | Should-BeNull

                $script:Asked | Should-Be 'first/a,b'
            }
        }

        It 'accepts <Case> when the caller allows it' -ForEach @(
            @{ Case = 'text that is not JSON'; Text = 'not json' }
            @{ Case = 'a JSON list'; Text = '[1, 2]' }
            @{ Case = 'a record that names no service'; Text = '{"username":"first"}' }
        ) {
            & $script:Check (& $script:NewRecord $Text) { throw 'asked' } $true | Should-BeNull
        }
    }

    Context 'Error Handling' {

        It 'refuses <Case>' -ForEach @(
            @{ Case = 'a record of another account that still exists'; Text = '{"baseUrl":"https://lab.example.com"}'
                Find = { 'first' }; Id = 'TestCredentialRecordInUse,*'; Message = "*'first', which still exists*-CredentialPath*"
            }
            @{ Case = 'a record of another service, without asking this one'; Text = '{"baseUrl":"https://other.example.com"}'
                Find = { throw 'asked' }; Id = 'TestCredentialRecordInUse,*'; Message = '*https://other.example.com*-CredentialPath*'
            }
            @{ Case = 'a record whose account could not be looked up'; Text = '{"baseUrl":"https://lab.example.com"}'
                Find = { throw 'HTTP 503' }; Id = 'TestCredentialAccountUnknown,*'; Message = '*HTTP 503*-CredentialPath*'
            }
            @{ Case = 'a file that cannot be interpreted'; Text = 'not json'
                Find = { throw 'asked' }; Id = 'TestCredentialRecordUnreadable,*'; Message = '*-CredentialPath*-Force*'
            }
            @{ Case = 'a record that names no service'; Text = '{"username":"first"}'
                Find = { throw 'asked' }; Id = 'TestCredentialRecordUnreadable,*'; Message = '*-CredentialPath*-Force*'
            }
        ) {
            $path = & $script:NewRecord $Text

            { & $script:Check $path $Find $false } |
                Should-Throw -FullyQualifiedErrorId $Id -ExceptionMessage $Message

            [System.IO.File]::ReadAllText($path) | Should-Be $Text
        }

        It 'refuses a file that cannot be opened, also when an unreadable record is allowed' {
            # A folder at the path is refused on every platform, where a lock or an access list is not.
            { & $script:Check $TestDrive { throw 'asked' } $true } |
                Should-Throw -FullyQualifiedErrorId 'TestCredentialRecordUnreadable,*'
        }

        It 'gives the advice it is passed in place of -CredentialPath' {
            # Entra's record is named after its tenant and it has no -CredentialPath to advise.
            $path = & $script:NewRecord '{"baseUrl":"https://lab.example.com","username":"first"}'
            $call = {
                InModuleScope TestEnvironment -Parameters @{ Path = $path } {
                    param($Path)
                    $checkArgs = @{
                        Path = $Path
                        ServiceUrl = 'https://lab.example.com'
                        ServiceField = 'baseUrl'
                        FindAccount = { 'first' }
                        Advice = 'Delete the other one first.'
                    }
                    Assert-TestCredentialRecordFree @checkArgs
                }
            }

            $thrown = $null
            try { & $call } catch { $thrown = $_ }

            $thrown.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialRecordInUse,*'
            $thrown.Exception.Message | Should-BeLikeString '*Nothing was changed. Delete the other one first.'
            $thrown.Exception.Message.Contains('-CredentialPath') | Should-BeFalse
        }
    }
}
