#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The contract tests that read every script in the repository take their file list from
    Tests/Helpers/RepositoryFile.ps1. A worktree checked out below the repository folder once made
    one of them fail thousands of times, once for each file of eighteen such copies, so what the walk
    leaves out is pinned here on a folder built for the purpose.
#>

BeforeAll {
    . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/RepositoryFile.ps1')

    $script:newFile = {
        param([string]$Root, [string]$Relative)
        $path = Join-Path -Path $Root -ChildPath $Relative
        $null = New-Item -Path (Split-Path -Path $path -Parent) -ItemType Directory -Force
        Set-Content -LiteralPath $path -Value '# placeholder' -Encoding ascii
    }
    $script:relativeNames = {
        param([string]$Root, [object[]]$File)
        $full = (Convert-Path -LiteralPath $Root).TrimEnd('\', '/')
        @($File | ForEach-Object { $_.FullName.Substring($full.Length + 1).Replace('\', '/') } | Sort-Object)
    }
}

Describe 'Get-TestRepositoryFile' -Tag 'Unit', 'Gate' {

    BeforeEach {
        $script:root = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $null = New-Item -Path $script:root -ItemType Directory
    }

    Context 'Core Functionality' {

        It 'finds the scripts at every depth, tracked by git or not' {
            & $script:newFile $script:root 'Build.ps1'
            & $script:newFile $script:root 'Core/Get-Thing.ps1'
            & $script:newFile $script:root 'Providers/AD/Public/New-Thing.ps1'
            & $script:newFile $script:root 'Providers/AD/Data/People.csv'

            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root)

            $names = @(& $script:relativeNames $script:root $found)
            $names | Should-BeCollection -Count 3
            $names[0] | Should-Be 'Build.ps1'
            $names[1] | Should-Be 'Core/Get-Thing.ps1'
            $names[2] | Should-Be 'Providers/AD/Public/New-Thing.ps1'
            $found | Should-All { $_ -is [System.IO.FileInfo] }
        }

        It 'leaves out the git folder and the staged copy directly under the root' {
            & $script:newFile $script:root 'Core/Get-Thing.ps1'
            & $script:newFile $script:root '.git/hooks/pre-commit.ps1'
            & $script:newFile $script:root 'out/TestEnvironment/Core/Get-Thing.ps1'

            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root)

            $names = @(& $script:relativeNames $script:root $found)
            $names | Should-BeCollection -Count 1
            $names[0] | Should-Be 'Core/Get-Thing.ps1'
        }

        It 'finds the scripts in a hidden folder, and a hidden script' {
            & $script:newFile $script:root '.github/scripts/Invoke-Scan.ps1'
            & $script:newFile $script:root 'Core/.hidden.ps1'
            # A name that starts with a dot is hidden on Linux and macOS. On Windows it takes the
            # attribute.
            foreach ($name in '.github', 'Core/.hidden.ps1') {
                $item = Get-Item -LiteralPath (Join-Path -Path $script:root -ChildPath $name) -Force
                $item.Attributes = $item.Attributes -bor [System.IO.FileAttributes]::Hidden
            }

            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root)

            $names = @(& $script:relativeNames $script:root $found)
            $names | Should-BeCollection -Count 2
            $names | Should-ContainCollection @('.github/scripts/Invoke-Scan.ps1', 'Core/.hidden.ps1')
        }

        It 'keeps a folder named out that is not directly under the root' {
            & $script:newFile $script:root 'Tests/out/Get-Thing.ps1'

            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root)

            $names = @(& $script:relativeNames $script:root $found)
            $names | Should-BeCollection -Count 1
            $names[0] | Should-Be 'Tests/out/Get-Thing.ps1'
        }

        It 'leaves out a worktree nested in the repository, which has a .git file' {
            & $script:newFile $script:root 'Core/Get-Thing.ps1'
            & $script:newFile $script:root '.claude/worktrees/agent-1/Core/Get-Thing.ps1'
            $marker = Join-Path -Path $script:root -ChildPath '.claude/worktrees/agent-1/.git'
            Set-Content -LiteralPath $marker -Value 'gitdir: elsewhere' -Encoding ascii

            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root)

            $names = @(& $script:relativeNames $script:root $found)
            $names | Should-BeCollection -Count 1
            $names[0] | Should-Be 'Core/Get-Thing.ps1'
        }

        It 'leaves out a clone nested in the repository, which has a .git folder' {
            & $script:newFile $script:root 'Core/Get-Thing.ps1'
            & $script:newFile $script:root 'vendor/other/Core/Get-Thing.ps1'
            $null = New-Item -Path (Join-Path -Path $script:root -ChildPath 'vendor/other/.git') -ItemType Directory

            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root)

            $names = @(& $script:relativeNames $script:root $found)
            $names | Should-BeCollection -Count 1
            $names[0] | Should-Be 'Core/Get-Thing.ps1'
        }

        It 'reads a root that is itself a checkout' {
            & $script:newFile $script:root 'Core/Get-Thing.ps1'
            $null = New-Item -Path (Join-Path -Path $script:root -ChildPath '.git') -ItemType Directory

            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root)

            $found | Should-BeCollection -Count 1
        }

        It 'looks for the file name it is given' {
            & $script:newFile $script:root 'README.md'
            & $script:newFile $script:root 'Providers/AD/README.md'
            & $script:newFile $script:root 'Providers/AD/Notes.md'
            & $script:newFile $script:root 'Core/Get-Thing.ps1'

            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root -Filter 'README.md')

            $names = @(& $script:relativeNames $script:root $found)
            $names | Should-BeCollection -Count 2
            $names[0] | Should-Be 'Providers/AD/README.md'
            $names[1] | Should-Be 'README.md'
        }
    }

    Context 'Error Handling' {

        It 'emits nothing for a folder with no matching file' {
            $found = @(Get-TestRepositoryFile -RepositoryRoot $script:root)

            $found.Count | Should-Be 0
        }

        It 'throws for a root that does not exist' {
            $missing = Join-Path -Path $TestDrive -ChildPath 'absent'

            # No -ErrorAction on the call: none of the callers passes one, and the walk has to
            # end on its own. Should-Throw is not used, because it runs its block under a
            # preference of Stop, where the error counts as thrown whether the walk ends or not.
            $ErrorActionPreference = 'Continue'
            $caught = $null
            try {
                $null = @(Get-TestRepositoryFile -RepositoryRoot $missing 2>$null)
            } catch {
                $caught = $_
            }

            $caught | Should-NotBeNull
            $caught.Exception | Should-HaveType ([System.Management.Automation.ItemNotFoundException])
        }

        It 'throws for a root that is a file, and does not walk it for ever' {
            & $script:newFile $script:root 'Core/Get-Thing.ps1'
            $file = Join-Path -Path $script:root -ChildPath 'Core/Get-Thing.ps1'
            # Without the check the walk never ends. This ends it on the second listing instead,
            # so the test fails rather than hangs.
            $script:listings = 0
            Mock Get-ChildItem {
                $script:listings++
                if ($script:listings -gt 2) { throw 'The walk went on.' }
                [System.IO.FileInfo]::new($LiteralPath)
            }

            # Called outside Should-Throw for the reason given in the test above.
            $ErrorActionPreference = 'Continue'
            $caught = $null
            try {
                $null = @(Get-TestRepositoryFile -RepositoryRoot $file 2>$null)
            } catch {
                $caught = $_
            }

            $caught | Should-NotBeNull
            $caught.FullyQualifiedErrorId | Should-BeLikeString 'RepositoryRootNotFolder*'
        }

        It 'throws for a folder it cannot list, and does not return a shorter list' {
            Mock Get-ChildItem { Write-Error 'Access to the path is denied.' }

            # Called outside Should-Throw for the reason given in the test above.
            $ErrorActionPreference = 'Continue'
            $caught = $null
            try {
                $null = @(Get-TestRepositoryFile -RepositoryRoot $script:root 2>$null)
            } catch {
                $caught = $_
            }

            $caught | Should-NotBeNull
            $caught.Exception.Message | Should-BeLikeString '*Access to the path is denied*'
        }
    }
}
