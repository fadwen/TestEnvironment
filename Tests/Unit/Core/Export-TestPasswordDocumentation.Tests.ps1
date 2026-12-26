#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The file of generated account passwords. It is written after the accounts exist, into
    a folder the caller chooses, so a folder the write cannot reach loses the only copy of them.
    What is pinned: the file is written where it was asked for, also when the folder's name holds
    the characters -Path and -FilePath read as wildcards, and it carries each entry.
#>

BeforeDiscovery {
    # Read here, because -Skip is decided before any BeforeAll runs.
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/StandInEncryption.ps1')
    $script:OnWindows = Test-TestWindowsHost
}

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ExportWarnings'
        )
    }
}


Describe 'Export-TestPasswordDocumentation' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'writes the file into <FolderName> and returns its path' -ForEach @(
            @{ FolderName = 'plain' }
            @{ FolderName = 'out[1]' }
        ) {
            $folder = Join-Path -Path $TestDrive -ChildPath $FolderName
            $null = [System.IO.Directory]::CreateDirectory($folder)

            $written = InModuleScope TestEnvironment -Parameters @{ Folder = $folder } {
                $entry = @{
                    AccountName = 'ZZ-TEST-svc-example'
                    Password = ConvertTo-TestSecureString -PlainText 'example-value'
                    CreatedDate = [datetime]'2026-01-02T03:04:05'
                }
                Export-TestPasswordDocumentation -PasswordData @($entry) -OutputDirectory $Folder -ErrorAction Stop
            }

            $written = @($written)
            $written | Should-BeCollection -Count 1
            [System.IO.Path]::GetDirectoryName($written[0]) | Should-Be $folder
            [System.IO.File]::Exists($written[0]) | Should-BeTrue
            $lines = [System.IO.File]::ReadAllLines($written[0])
            $lines | Should-ContainCollection @(
                'Account: ZZ-TEST-svc-example'
                'Password: example-value'
                'Created: 2026-01-02 03:04:05'
            )
        }

        It 'leaves out an entry whose password is text, since an entry holds a SecureString' {
            $written = InModuleScope TestEnvironment -Parameters @{ Folder = $TestDrive } {
                $entries = @(
                    @{ AccountName = 'ZZ-TEST-svc-text'; Password = 'plain-text-value' }
                    @{
                        AccountName = 'ZZ-TEST-svc-secure'
                        Password = ConvertTo-TestSecureString -PlainText 'example-value'
                    }
                )
                $exportArgs = @{
                    PasswordData = $entries
                    OutputDirectory = $Folder
                    ErrorAction = 'Stop'
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }
                Export-TestPasswordDocumentation @exportArgs
                $script:ExportWarnings = @($warnings | ForEach-Object { "$_" })
            }
            $warned = InModuleScope TestEnvironment { $script:ExportWarnings }

            $written = @($written)
            $written | Should-BeCollection -Count 1
            @($warned) | Should-BeCollection -Count 1
            @($warned)[0] |
                Should-Be 'Skipping entry whose Password is not a non-empty SecureString for account: ZZ-TEST-svc-text'
            $text = [System.IO.File]::ReadAllText($written[0])
            # The header counts the accounts the file holds, not the entries handed in.
            $text.Contains('# Total Accounts: 1') | Should-BeTrue
            $text.Contains('# Total Accounts: 2') | Should-BeFalse
            $text.Contains('Account: ZZ-TEST-svc-secure') | Should-BeTrue
            $text.Contains('Password: example-value') | Should-BeTrue
            $text.Contains('ZZ-TEST-svc-text') | Should-BeFalse
            $text.Contains('plain-text-value') | Should-BeFalse
        }

        It 'adds to the file of an earlier step, which keeps the passwords it had' {
            $folder = Join-Path -Path $TestDrive -ChildPath 'one[file]'
            $null = [System.IO.Directory]::CreateDirectory($folder)

            $written = @(InModuleScope TestEnvironment -Parameters @{ Folder = $folder } {
                    $first = @{ AccountName = 'first'; Password = ConvertTo-TestSecureString -PlainText 'first-value' }
                    $second = @{ ServiceName = 'second'; Password = ConvertTo-TestSecureString -PlainText 'second-value' }
                    $path = Export-TestPasswordDocumentation -PasswordData @($first) -OutputDirectory $Folder -ErrorAction Stop
                    $path
                    Export-TestPasswordDocumentation -PasswordData @($second) -FilePath $path -NameProperty 'ServiceName' -ErrorAction Stop
                })

            $written | Should-BeCollection -Count 2
            $written[1] | Should-Be $written[0]
            @(Get-ChildItem -LiteralPath $folder) | Should-BeCollection -Count 1
            $lines = [System.IO.File]::ReadAllLines($written[0])
            foreach ($line in 'Account: first', 'Password: first-value', 'Account: second', 'Password: second-value') {
                $lines | Should-ContainCollection @($line)
            }
        }

        It 'creates the file it was told to add to when that is gone' {
            $path = Join-Path -Path $TestDrive -ChildPath 'gone.txt'

            $written = InModuleScope TestEnvironment -Parameters @{ Path = $path } {
                $entry = @{ AccountName = 'only'; Password = ConvertTo-TestSecureString -PlainText 'only-value' }
                Export-TestPasswordDocumentation -PasswordData @($entry) -FilePath $Path -ErrorAction Stop
            }

            $written | Should-Be $path
            [System.IO.File]::ReadAllText($path).Contains('Password: only-value') | Should-BeTrue
        }

        It 'restricts the file to the current user' -Skip:(-not $script:OnWindows) {
            $written = InModuleScope TestEnvironment -Parameters @{ Folder = $TestDrive } {
                $entry = @{
                    AccountName = 'ZZ-TEST-svc-example'
                    Password = ConvertTo-TestSecureString -PlainText 'example-value'
                }
                Export-TestPasswordDocumentation -PasswordData @($entry) -OutputDirectory $Folder -ErrorAction Stop
            }

            $acl = Get-Acl -LiteralPath @($written)[0]
            $acl.AreAccessRulesProtected | Should-BeTrue
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
            @($rules | ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique) | Should-BeCollection @($me.Value)
        }
    }

    Context 'Error Handling' {

        It 'keeps the file of the earlier step when <Case>' -ForEach @(
            @{ Case = 'it cannot be restricted'; Restricted = $false; Expected = '*could not be restricted*' }
            @{ Case = 'the write fails'; Restricted = $true; Expected = '*not enough space*' }
        ) {
            $path = Join-Path -Path $TestDrive -ChildPath "kept-$Restricted.txt"
            [System.IO.File]::WriteAllText($path, 'Password: earlier-value')

            InModuleScope TestEnvironment -Parameters @{ Path = $path; Restricted = $Restricted; Expected = $Expected } {
                Mock Protect-TestFile { $Restricted }
                Mock Out-File { throw 'There is not enough space on the disk.' }
                $entry = @{ AccountName = 'later'; Password = ConvertTo-TestSecureString -PlainText 'later-value' }

                { Export-TestPasswordDocumentation -PasswordData @($entry) -FilePath $Path -ErrorAction Stop } |
                    Should-Throw -ExceptionMessage $Expected
            }

            [System.IO.File]::ReadAllText($path) | Should-Be 'Password: earlier-value'
        }

        It 'writes no password to a file it could not restrict, and leaves no file behind' {
            $folder = Join-Path -Path $TestDrive -ChildPath 'unrestricted'
            $null = [System.IO.Directory]::CreateDirectory($folder)

            InModuleScope TestEnvironment -Parameters @{ Folder = $folder } {
                Mock Protect-TestFile { $false }
                $entry = @{
                    AccountName = 'ZZ-TEST-svc-example'
                    Password = ConvertTo-TestSecureString -PlainText 'example-value'
                }

                { Export-TestPasswordDocumentation -PasswordData @($entry) -OutputDirectory $Folder -ErrorAction Stop } |
                    Should-Throw -ExceptionMessage '*could not be restricted to the current user*'
            }

            @(Get-ChildItem -LiteralPath $folder) | Should-BeCollection -Count 0
        }

        It 'leaves no empty file behind when the write fails after the file was created' {
            $folder = Join-Path -Path $TestDrive -ChildPath 'write-fails'
            $null = [System.IO.Directory]::CreateDirectory($folder)

            InModuleScope TestEnvironment -Parameters @{ Folder = $folder } {
                Mock Protect-TestFile { $true }
                Mock Out-File { throw 'There is not enough space on the disk.' }
                $entry = @{
                    AccountName = 'ZZ-TEST-svc-example'
                    Password = ConvertTo-TestSecureString -PlainText 'example-value'
                }

                { Export-TestPasswordDocumentation -PasswordData @($entry) -OutputDirectory $Folder -ErrorAction Stop } |
                    Should-Throw -ExceptionMessage '*not enough space on the disk*'
                Should-Invoke Out-File -Times 1 -Exactly
            }

            @(Get-ChildItem -LiteralPath $folder) | Should-BeCollection -Count 0
        }
    }
}
