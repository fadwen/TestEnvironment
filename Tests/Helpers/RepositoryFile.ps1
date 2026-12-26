function Get-TestRepositoryFile {
    <#
    .SYNOPSIS
    Gets the repository's files, leaving out copies of it nested in its folder.

    .DESCRIPTION
    A test that reads every script in the repository has to read this repository's files and no
    other's. A git worktree or a clone that sits below the repository folder is a whole second
    copy of the module, and git itself can ignore it, so nothing shows that it is there. A walk
    that takes it in judges every file of the copy as if it were this repository's: a function
    file two folders deeper no longer matches the pattern that says the module loads it, and is
    held to the rules for a script that is run directly.

    This walks the folder and does not enter .git or out directly under the root, nor any folder
    that has a .git entry of its own, which is what marks a worktree (a file) and a clone (a
    folder). It reads the folder and not git's index, so a script that is not yet committed is
    still found. Hidden files and folders are read too: on Linux and macOS a name that starts with a
    dot is hidden, and the scripts under .github would be left out there without a message.

    .PARAMETER RepositoryRoot
    The repository folder to walk. A path that names a file is refused.

    .PARAMETER Filter
    The file name pattern to look for. Defaults to every PowerShell script.

    .EXAMPLE
    Get-TestRepositoryFile -RepositoryRoot $repositoryRoot

    Emits every .ps1 file of the repository.

    .EXAMPLE
    Get-TestRepositoryFile -RepositoryRoot $repositoryRoot -Filter 'README.md'

    Emits every README.md of the repository.

    .INPUTS
    None.

    .OUTPUTS
    System.IO.FileInfo. One object for each file found.
    #>
    [CmdletBinding()]
    [OutputType([System.IO.FileInfo])]
    param(
        [Parameter(Mandatory)]
        [string]$RepositoryRoot,

        [string]$Filter = '*.ps1'
    )

    # A root that is not there, and a folder that cannot be read, end the walk whatever the
    # caller's error preference is. A contract test that went on with a shorter list would pass
    # for scripts it never judged.
    try {
        $root = (Convert-Path -LiteralPath $RepositoryRoot -ErrorAction Stop).TrimEnd('\', '/')
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        # Get-ChildItem -Directory on a file answers with the file itself, so the walk below
        # would push the same path again for ever.
        $exception = [System.ArgumentException]::new("'$root' is not a folder, so it cannot be walked.")
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                $exception, 'RepositoryRootNotFolder',
                [System.Management.Automation.ErrorCategory]::InvalidArgument, $root))
    }

    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($root)
    while ($pending.Count -gt 0) {
        $folder = $pending.Pop()
        try {
            $files = @(Get-ChildItem -LiteralPath $folder -Filter $Filter -File -Force -ErrorAction Stop)
            $children = @(Get-ChildItem -LiteralPath $folder -Directory -Force -ErrorAction Stop)
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }

        $files

        foreach ($child in $children) {
            if ($folder -eq $root -and $child.Name -in '.git', 'out') {
                continue
            }
            if (Test-Path -LiteralPath (Join-Path -Path $child.FullName -ChildPath '.git')) {
                continue
            }
            $pending.Push($child.FullName)
        }
    }
}
