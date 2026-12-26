function Export-TestPasswordDocumentation {
    <#
    .SYNOPSIS
        Writes generated account passwords to a file for a person to read

    .DESCRIPTION
        Writes a file with a timestamped name that holds each account's name and its generated
        password as plain text. Anyone who can open the file can read every password in it, so
        it is written only when the caller of the seed asked for it with -ExportPasswordFile,
        and it is restricted to the current user before a password is written to it. A file that
        cannot be restricted is removed and the export fails.

        With -FilePath the passwords are added to a file that an earlier step of the same seed
        wrote, so one file holds every password of the run. That file is restricted again first,
        and it is never removed: it holds the passwords of the earlier step.

    .PARAMETER PasswordData
        Array of objects containing password information to export.
        Each object should have: AccountName, Password (a SecureString), CreatedDate

    .PARAMETER NameProperty
        The property of each object that holds the account's name. Defaults to AccountName.

    .PARAMETER OutputDirectory
        Directory where the password file should be created. Defaults to current location.

    .PARAMETER FilePrefix
        Prefix for the password file name. Defaults to "TestAccountPW"

    .PARAMETER FilePath
        A password file to add to. A file that is not there is created at that path. Without it
        a new file is created in the output directory.

    .PARAMETER ExcludeWarnings
        Include security warnings in the exported file

    .EXAMPLE
        $passwordData = @(
            @{ AccountName = 'svc-app1'; Password = $appPassword; CreatedDate = Get-Date }
            @{ AccountName = 'svc-db1'; Password = $dbPassword; CreatedDate = Get-Date }
        )
        Export-TestPasswordDocumentation -PasswordData $passwordData

        Exports passwords to a timestamped file in the current directory

    .EXAMPLE
        $destination = @{ OutputDirectory = 'C:\SecureLocation'; FilePrefix = 'Prod-ServiceAccounts' }
        Export-TestPasswordDocumentation -PasswordData $passwordExports @destination

        Exports passwords to a custom location with custom filename prefix

    .INPUTS
        None.

    .OUTPUTS
        String containing the full path to the created password file

    .NOTES
        Author: Jeffrey Stuhr

        SECURITY CONSIDERATIONS:
        - The file holds the passwords as plain text; delete it once they are recorded elsewhere
        - Only the current user has access to the file
        - The SecretStore vault is the encrypted alternative
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [array]$PasswordData,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$OutputDirectory = (Get-Location).Path,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$FilePrefix = "TestAccountPW",

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$NameProperty = 'AccountName',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$FilePath,

        [Parameter()]
        [switch]$ExcludeWarnings
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting Export-TestPasswordDocumentation - CorrelationId: $correlationId"

        # Validate output directory
        if (-not $FilePath -and -not (Test-Path -LiteralPath $OutputDirectory)) {
            try {
                New-Item -Path $OutputDirectory -ItemType Directory -Force | Out-Null
                Write-Verbose "Created output directory: $OutputDirectory"
            } catch {
                throw "Failed to create output directory '$OutputDirectory': $($_.Exception.Message)"
            }
        }
    }

    process {
        try {
            # Create timestamped filename
            $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
            $fileName = "$FilePrefix-$timestamp.txt"
            $targetPath = if ($FilePath) {
                $FilePath
            } else {
                Join-Path -Path $OutputDirectory -ChildPath $fileName
            }
            $isAddition = [bool]$FilePath -and (Test-Path -LiteralPath $FilePath -PathType Leaf)

            Write-Verbose "Writing password documentation file: $targetPath"

            # Decided before the header is written, so the count in it is the number of
            # accounts the file holds and not the number of entries that were handed in.
            $writable = @(
                foreach ($entry in $PasswordData) {
                    if (-not $entry.$NameProperty) {
                        Write-Warning "Skipping entry with missing $NameProperty"
                        continue
                    }
                    if ($entry.Password -isnot [System.Security.SecureString] -or $entry.Password.Length -eq 0) {
                        Write-Warning ('Skipping entry whose Password is not a non-empty SecureString ' +
                            "for account: $($entry.$NameProperty)")
                        continue
                    }
                    $entry
                }
            )

            # Build export content
            $exportContent = [System.Collections.Generic.List[string]]::new()

            # Add header with metadata
            $exportContent.Add("# $FilePrefix Password Documentation")
            $exportContent.Add("# Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
            $exportContent.Add("# Total Accounts: $($writable.Count)")
            $exportContent.Add("# Correlation ID: $correlationId")

            if (-not $ExcludeWarnings -and -not $isAddition) {
                $exportContent.Add("")
                $exportContent.Add("# ==========================================")
                $exportContent.Add("# SECURITY WARNING")
                $exportContent.Add("# ==========================================")
                $exportContent.Add("# This file contains sensitive password information")
                $exportContent.Add("# - Store securely with restricted access permissions")
                $exportContent.Add("# - Delete after passwords are distributed/changed")
                $exportContent.Add("# - Do not transmit via unsecured channels")
                $exportContent.Add("# - Log access and distribution for audit purposes")
                $exportContent.Add("# ==========================================")
            }

            $exportContent.Add("")
            $exportContent.Add("# Password Information")
            $exportContent.Add("# Format: Account | Password | Created Date")
            $exportContent.Add("")

            # Process each password entry
            foreach ($entry in $writable) {
                # Set default created date if not provided
                $createdDate = if ($entry.CreatedDate) {
                    $entry.CreatedDate
                } else {
                    Get-Date
                }

                # Add account information
                $exportContent.Add("Account: $($entry.$NameProperty)")
                $exportContent.Add("Password: $(ConvertFrom-TestSecureString -SecureString $entry.Password)")
                $exportContent.Add("Created: $($createdDate.ToString('yyyy-MM-dd HH:mm:ss'))")

                # Add additional properties if available
                if ($entry.Description) {
                    $exportContent.Add("Description: $($entry.Description)")
                }
                if ($entry.Department) {
                    $exportContent.Add("Department: $($entry.Department)")
                }
                if ($entry.ExpirationDate) {
                    $exportContent.Add("Expires: $($entry.ExpirationDate.ToString('yyyy-MM-dd HH:mm:ss'))")
                }

                $exportContent.Add("")  # Blank line between entries
            }

            # The file is created empty and restricted to the current user before a password is
            # written to it, so it never holds one while it still has the folder's inherited
            # permissions. A file that cannot be restricted is removed and nothing is written.
            # A file that is added to holds the passwords of an earlier step, so it stays.
            try {
                if (-not $isAddition) {
                    $null = New-Item -Path $targetPath -ItemType File -Force -ErrorAction Stop
                }
                if (-not (Protect-TestFile -Path $targetPath -Confirm:$false -WhatIf:$false)) {
                    if (-not $isAddition) {
                        Remove-Item -LiteralPath $targetPath -Force -ErrorAction SilentlyContinue
                    }
                    throw 'the file could not be restricted to the current user.'
                }

                try {
                    $writeArgs = @{
                        LiteralPath = $targetPath
                        Encoding = 'UTF8'
                        Append = $isAddition
                        ErrorAction = 'Stop'
                    }
                    $exportContent | Out-File @writeArgs
                } catch {
                    # A write that fails after the file was created would leave an empty file
                    # behind while the caller is told that none was written.
                    if (-not $isAddition) {
                        Remove-Item -LiteralPath $targetPath -Force -ErrorAction SilentlyContinue
                    }
                    throw
                }
                Write-Verbose "Password documentation written to: $targetPath"

                # Return the file path
                return $targetPath

            } catch {
                throw "Failed to write password documentation file '$targetPath': $($_.Exception.Message)"
            }

        } catch {
            Write-Error "Failed to export password documentation: $($_.Exception.Message)" -ErrorAction Stop
        }
    }

    end {
        Write-Verbose "Completed Export-TestPasswordDocumentation - CorrelationId: $correlationId"
    }
}
