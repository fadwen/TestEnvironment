function Get-TestCredentialRoot {
    <#
    .SYNOPSIS
        Returns the per-user credential folder, creating and restricting it once

    .DESCRIPTION
        Every provider that keeps a durable credential - a service app's key, a service account's
        token or password, a worker application's secret - writes it under ~/.testenvironment,
        outside any working tree, so it is never one .gitignore mistake away from being pushed.
        This is the one place that folder is created, and it is restricted to the current user
        before anything lands in it: an ACL with inheritance broken and a single full-control
        entry on Windows, chmod 700 elsewhere.

        The folder is created whatever -Confirm the calling command was given, because it is part
        of the work that command was confirmed for, not a change of its own. Under -WhatIf, which
        also reaches this function from the calling command, a missing folder is neither created
        nor restricted and the path is returned all the same; nothing is written into it under
        -WhatIf, and the first run without it creates the folder. A folder that cannot be created
        ends the function with an error that names it, because every caller reads or writes
        there next.

        Get-TestProfileFolder says which profile folder it goes in.

    .INPUTS
        None.

    .OUTPUTS
        System.String. The folder's path.

    .EXAMPLE
        Join-Path -Path (Get-TestCredentialRoot) -ChildPath 'auth.example.com.serviceaccount.json'

        DESCRIPTION: Resolves where a provider's record lives
        OUTPUT: The path under the user's profile
        USE CASE: Every Get-<Provider>CredentialPath

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param()

    $root = Join-Path -Path (Get-TestProfileFolder) -ChildPath '.testenvironment'

    # -WhatIf changes nothing on disk. New-Item alone would obey it, and the restriction after it
    # would then warn about a folder that was never created.
    if (-not (Test-Path -LiteralPath $root) -and -not $WhatIfPreference) {
        $failure = $null
        try {
            $null = New-Item -Path $root -ItemType Directory -Force -Confirm:$false -ErrorAction Stop
        } catch {
            $failure = $_.Exception
        }

        # New-Item -Force under a file reports nothing and creates nothing, so the folder is
        # looked for rather than taken from the absence of an error.
        if ($failure -or -not (Test-Path -LiteralPath $root -PathType Container)) {
            $message = "Could not create the credential folder $root."
            if ($failure) {
                $message = "$message $($failure.Message)"
            }
            $exception = [System.IO.IOException]::new($message, $failure)
            $category = [System.Management.Automation.ErrorCategory]::WriteError
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                $exception, 'TestCredentialRootNotCreated', $category, $root)
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }

        # A folder that exists with loose permissions and a loud warning is more useful than one
        # that could not be created at all.
        if (-not (Protect-TestFile -Path $root -Confirm:$false)) {
            Write-Warning "Created $root but could not narrow its permissions."
        }
    }

    $root
}
