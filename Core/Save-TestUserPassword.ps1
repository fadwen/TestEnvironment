function Save-TestUserPassword {
    <#
    .SYNOPSIS
        Keeps the password generated for the seeded users where the caller asked

    .DESCRIPTION
        A user step that was given no password generates one for all the users of its run. This
        is the one place that decides what happens to it: it is written as plain text to a file
        under -ExportPasswordFile, the same kind of file the service account passwords go to, and
        nothing is written to disk without it.

        A password that went to no file is still in the result of the step. A caller that does
        not return that result loses it, and a warning says so and what to do. A step calls this
        as soon as its users exist, so that a failure further on does not cost the password.

    .PARAMETER Password
        The password that was generated, as a SecureString.

    .PARAMETER ExportPasswordFile
        Write the password as plain text to a file in the current location, restricted to the
        current user.

    .PARAMETER FilePath
        The file to write to, or to add to when it is there, in place of a new one with a name of
        its own. A seed passes the one that its service account step writes to as well.

    .PARAMETER ResultReturned
        The calling command returns its result, which holds the password in GeneratedPassword.

    .INPUTS
        None.

    .OUTPUTS
        System.String. The path of the file, or nothing when none was written.

    .EXAMPLE
        $passwordFile = Save-TestUserPassword -Password $generated -ExportPasswordFile

        Writes the password to a file in the current location and gives back its path.

    .EXAMPLE
        $null = Save-TestUserPassword -Password $generated -ResultReturned:$PassThru

        Writes no file, and warns when the caller of the step is not given the result either.

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ $_.Length -gt 0 })]
        [System.Security.SecureString]$Password,

        [Parameter()]
        [switch]$ExportPasswordFile,

        [Parameter()]
        [string]$FilePath,

        [Parameter()]
        [switch]$ResultReturned
    )

    $passwordFile = $null
    $target = 'the password of the seeded users'
    if ($ExportPasswordFile -and $PSCmdlet.ShouldProcess($target, 'Write to a plain-text file')) {
        try {
            $entry = [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.PasswordExportEntry'
                AccountName = 'every seeded user that this run created'
                Password = $Password
                CreatedDate = Get-Date
                Description = 'A user that an earlier run created keeps the password of that run.'
                Department = $null
                ExpirationDate = $null
            }
            $exportArgs = @{ PasswordData = @($entry); ErrorAction = 'Stop' }
            if ($FilePath) { $exportArgs['FilePath'] = $FilePath }
            $passwordFile = Export-TestPasswordDocumentation @exportArgs
            Write-Warning "The password of the seeded users was written as plain text to: $passwordFile"
        } catch {
            Write-Warning "The password file was not written: $($_.Exception.Message)"
        }
    }

    if (-not $passwordFile -and -not $ResultReturned -and -not $WhatIfPreference) {
        Write-TestUserPasswordWarning
    }

    if ($passwordFile) {
        $passwordFile
    }
}
