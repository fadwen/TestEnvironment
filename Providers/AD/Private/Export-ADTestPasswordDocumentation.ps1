function Export-ADTestPasswordDocumentation {
    <#
    .SYNOPSIS
        Exports password documentation to a timestamped file for service accounts

    .DESCRIPTION
        Creates a secure password documentation file with timestamped filename containing
        service account names and their generated passwords. This is used for secure
        password distribution and documentation purposes.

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
        - Password files should be stored securely and deleted after distribution
        - File permissions should be restricted to authorized personnel only
        - Consider using encrypted storage or secure file transfer methods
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
            $filePath = Join-Path $OutputDirectory $fileName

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

            # Write content to file
            try {
                $exportContent | Out-File -LiteralPath $filePath -Encoding UTF8 -ErrorAction Stop
                Write-Verbose "Password documentation written to: $filePath"

                # Set restrictive file permissions (Windows)
                if ((Get-TestRuntime).Platform -eq 'Windows') {
                    try {
                        # Remove inheritance and set restricted permissions
                        $acl = Get-Acl -LiteralPath $filePath
                        $acl.SetAccessRuleProtection($true, $false)  # Disable inheritance, don't copy existing

                        # Add only current user and administrators
                        $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
                        $adminGroup = "BUILTIN\Administrators"

                        $accessRule1 = [System.Security.AccessControl.FileSystemAccessRule]::new($currentUser, "FullControl", "Allow")
                        $accessRule2 = [System.Security.AccessControl.FileSystemAccessRule]::new($adminGroup, "FullControl", "Allow")

                        $acl.RemoveAccessRuleAll([System.Security.AccessControl.FileSystemAccessRule]::new(
                                "Everyone", "FullControl", "Allow"))
                        $acl.RemoveAccessRuleAll([System.Security.AccessControl.FileSystemAccessRule]::new(
                                "Users", "ReadAndExecute", "Allow"))

                        $acl.SetAccessRule($accessRule1)
                        $acl.SetAccessRule($accessRule2)

                        Set-Acl -LiteralPath $filePath -AclObject $acl
                        Write-Verbose "Restrictive file permissions applied to: $filePath"
                    } catch {
                        Write-Warning "Failed to set restrictive permissions on password file: $($_.Exception.Message)"
                    }
                }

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
