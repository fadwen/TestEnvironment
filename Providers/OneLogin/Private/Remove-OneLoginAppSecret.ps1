function Remove-OneLoginAppSecret {
    <#
    .SYNOPSIS
        Deletes a saved app secret record, and the vault secret it points to

    .DESCRIPTION
        Called by Remove-OneLoginEnvironment for each app it deletes, and for each record whose app
        is no longer in the account, so a saved secret never outlives the app it opens. A record
        kept in the SecretStore points to a vault secret; that secret is removed first, then the
        record, so a failure part way leaves the record that still names what is left.

        Goes through ShouldProcess, so a teardown run with -WhatIf lists the record and removes
        nothing.

    .PARAMETER Record
        One or more records as Get-OneLoginAppSecretRecord returns them, piped or passed as an
        array. Each is handled on its own: a record that cannot be removed is reported as a
        non-terminating error once every other one has been tried.

    .PARAMETER VaultPassword
        The password of the SecretStore, for a secret kept in one that has a password of its own.

    .INPUTS
        System.Management.Automation.PSCustomObject. A record as Get-OneLoginAppSecretRecord returns it.

    .OUTPUTS
        System.Boolean: $true for each record removed, $false for each one ShouldProcess declined.
        A record that could not be removed gives an error and no result.

    .EXAMPLE
        Get-OneLoginAppSecretRecord -Subdomain contoso | Remove-OneLoginAppSecret -Confirm:$false

        DESCRIPTION: Removes every saved app secret for the account
        OUTPUT: $true per record removed
        USE CASE: Teardown

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)]
        [ValidateNotNull()]
        [PSCustomObject[]]$Record,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    begin {
        $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    }

    process {
        foreach ($item in $Record) {
            $label = if ($item.AppName) { "$($item.AppName) ($($item.AppId))" } else { "app $($item.AppId)" }
            if (-not $PSCmdlet.ShouldProcess($item.Path, "Delete the saved client secret of OneLogin $label")) {
                $false
                continue
            }

            try {
                # The secret first: one that could not be removed keeps its record.
                $recordArgs = @{
                    Path = $item.Path
                    VaultPassword = $VaultPassword
                    Confirm = $false
                    ErrorAction = 'Stop'
                }
                $null = Remove-TestCredentialRecord @recordArgs
            } catch {
                # One record that cannot be removed does not stop the others. Under Stop an error
                # written here would, so it is written after the last one.
                $passOn.Add($_)
                continue
            }
            $true
        }
    }

    end {
        foreach ($failure in $passOn) { $PSCmdlet.WriteError($failure) }
    }
}
