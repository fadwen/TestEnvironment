#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The file of generated service account passwords. It is written after the accounts exist, into
    a folder the caller chooses, so a folder the write cannot reach loses the only copy of them.
    What is pinned: the file is written where it was asked for, also when the folder's name holds
    the characters -Path and -FilePath read as wildcards, and it carries each entry.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path $moduleRoot 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) { Import-Module (Join-Path $moduleRoot 'TestEnvironment.psd1') }
}


Describe 'Export-ADTestPasswordDocumentation' -Tag 'Unit', 'Private' {

    It 'writes the file into <FolderName> and returns its path' -ForEach @(
        @{ FolderName = 'plain' }
        @{ FolderName = 'out[1]' }
    ) {
        $folder = Join-Path -Path $TestDrive -ChildPath $FolderName
        $null = [System.IO.Directory]::CreateDirectory($folder)

        $written = InModuleScope TestEnvironment -Parameters @{ Folder = $folder } {
            $entry = @{
                ServiceAccountName = 'ZZ-TEST-svc-example'
                Password = 'example-value'
                CreatedDate = [datetime]'2026-01-02T03:04:05'
            }
            Export-ADTestPasswordDocumentation -PasswordData @($entry) -OutputDirectory $Folder -ErrorAction Stop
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
}
