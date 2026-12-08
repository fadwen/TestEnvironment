function Export-ADTestPasswordDocumentation {
    <#
    .SYNOPSIS
        Exports password documentation to a timestamped file for service accounts

    .DESCRIPTION
        Writes a file with a timestamped name that holds each service account's name and its
        generated password as plain text. Anyone who can open the file can read every password
        in it, so it is written only when the caller of the seed asked for it with
        -ExportPasswordFile, and it is restricted to the current user before a password is
        written to it. A file that cannot be restricted is removed and the export fails.

    .PARAMETER PasswordData
        Array of objects containing password information to export.
        Each object should have: ServiceAccountName, Password (a SecureString), CreatedDate

    .PARAMETER OutputDirectory
        Directory where the password file should be created. Defaults to current location.

    .PARAMETER FilePrefix
        Prefix for the password file name. Defaults to "ServiceAccountPW"

    .PARAMETER ExcludeWarnings
        Include security warnings in the exported file

    .EXAMPLE
        $passwordData = @(
            @{ ServiceAccountName = 'svc-app1'; Password = $appPassword; CreatedDate = Get-Date }
            @{ ServiceAccountName = 'svc-db1'; Password = $dbPassword; CreatedDate = Get-Date }
        )
        Export-ADTestPasswordDocumentation -PasswordData $passwordData

        Exports passwords to a timestamped file in the current directory

    .EXAMPLE
        $destination = @{ OutputDirectory = 'C:\SecureLocation'; FilePrefix = 'Prod-ServiceAccounts' }
        Export-ADTestPasswordDocumentation -PasswordData $passwordExports @destination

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
        [string]$FilePrefix = "ServiceAccountPW",

        [Parameter()]
        [switch]$ExcludeWarnings
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting Export-ADTestPasswordDocumentation - CorrelationId: $correlationId"

        # Validate output directory
        if (-not (Test-Path -LiteralPath $OutputDirectory)) {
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
            $filePath = Join-Path -Path $OutputDirectory -ChildPath $fileName

            Write-Verbose "Creating password documentation file: $filePath"

            # Decided before the header is written, so the count in it is the number of
            # accounts the file holds and not the number of entries that were handed in.
            $writable = @(
                foreach ($entry in $PasswordData) {
                    if (-not $entry.ServiceAccountName) {
                        Write-Warning "Skipping entry with missing ServiceAccountName"
                        continue
                    }
                    if ($entry.Password -isnot [System.Security.SecureString] -or $entry.Password.Length -eq 0) {
                        Write-Warning ('Skipping entry whose Password is not a non-empty SecureString ' +
                            "for account: $($entry.ServiceAccountName)")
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

            if (-not $ExcludeWarnings) {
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
                $exportContent.Add("Account: $($entry.ServiceAccountName)")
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
            try {
                $null = New-Item -Path $filePath -ItemType File -Force -ErrorAction Stop
                if (-not (Protect-TestFile -Path $filePath -Confirm:$false -WhatIf:$false)) {
                    Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue
                    throw 'the file could not be restricted to the current user.'
                }

                try {
                    $exportContent | Out-File -LiteralPath $filePath -Encoding UTF8 -ErrorAction Stop
                } catch {
                    # A write that fails after the file was created would leave an empty file
                    # behind while the caller is told that none was written.
                    Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue
                    throw
                }
                Write-Verbose "Password documentation written to: $filePath"

                # Return the file path
                return $filePath

            } catch {
                throw "Failed to write password documentation file '$filePath': $($_.Exception.Message)"
            }

        } catch {
            Write-Error "Failed to export password documentation: $($_.Exception.Message)" -ErrorAction Stop
        }
    }

    end {
        Write-Verbose "Completed Export-ADTestPasswordDocumentation - CorrelationId: $correlationId"
    }
}
