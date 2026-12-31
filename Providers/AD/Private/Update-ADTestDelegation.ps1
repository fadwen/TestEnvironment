function Update-ADTestDelegation {
    <#
    .SYNOPSIS
        Gives a seeded service account the constrained delegation the data names

    .DESCRIPTION
        Adds the targets that msDS-AllowedToDelegateTo of the account does not hold yet. The service
        account step calls it for an account that it has just created, and for one that exists, because
        an account is kept when the domain refuses its delegation and every later run finds it.

        An account that exists is looked up under the seed OU and left alone when it does not carry the
        seed tag. In a domain without the seed OU there is none, and nothing failed. Nothing is taken
        away: a target that somebody added by hand stays.

        Nothing is written as an error. What failed is in the result, for the step to report with its
        own failures.

    .PARAMETER SamAccountName
        The sAMAccountName of the account.

    .PARAMETER Target
        The service principal names that the account may delegate to.

    .PARAMETER NewAccount
        The distinguished name of an account that was created a moment ago. It has no target yet, so it
        is not looked up.

    .INPUTS
        None.

    .OUTPUTS
        ADTestDelegationUpdate. Updated, whether the account was written, and Failure, the message of what
        failed or nothing.

    .EXAMPLE
        Update-ADTestDelegation -SamAccountName svc-webapp -Target 'MSSQLSvc/sql.lab.example.com:1433'

        DESCRIPTION: Adds the target to the account when it does not have it
        OUTPUT: Whether the account was written, and the message of a failure
        USE CASE: A seed that runs again after the domain refused the delegation

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('ADTestDelegationUpdate')]
    param(
        [Parameter(Mandatory)]
        [string]$SamAccountName,

        [Parameter(Mandatory)]
        [string[]]$Target,

        [Parameter()]
        [string]$NewAccount
    )

    $updated = $false
    $failure = $null
    try {
        $identity = $NewAccount
        $missing = $Target
        if (-not $NewAccount) {
            $userArgs = @{
                Filter = "SamAccountName -eq '$SamAccountName'"
                SearchBase = 'OU={0},{1}' -f $script:ADTestRootName, (Get-ADTestDomain).DomainDN
                Properties = 'adminDescription', 'msDS-AllowedToDelegateTo'
                ErrorAction = 'Stop'
            }
            $tag = (Get-ADTestSeedMarker).Tag
            $account = Get-ADUser @userArgs | Where-Object { $_.adminDescription -eq $tag }
            if ($account) {
                $identity = $account.DistinguishedName
                $held = [System.Collections.Generic.HashSet[string]]::new(
                    [string[]]@($account.'msDS-AllowedToDelegateTo' | Where-Object { $_ }),
                    [System.StringComparer]::OrdinalIgnoreCase)
                $missing = [string[]]@($Target | Where-Object { -not $held.Contains($_) })
            }
        }

        if ($identity -and $missing.Count -gt 0 -and
            $PSCmdlet.ShouldProcess($SamAccountName, "Allow constrained delegation to $($missing -join ', ')")) {
            Set-ADUser -Identity $identity -Add @{ 'msDS-AllowedToDelegateTo' = $missing } -ErrorAction Stop
            $updated = $true
            Write-Verbose "Constrained delegation on $SamAccountName to $($missing -join ', ')"
        }
    } catch {
        # A seed OU that does not exist holds no account to update, as before the first seed of a domain
        # that has an account of this name. Once there is an account, the same answer is a failure.
        if ($identity -or -not (Test-ADTestNotFoundError -ErrorRecord $_)) {
            $failure = "Could not set constrained delegation on ${SamAccountName}: $($_.Exception.Message)"
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'ADTestDelegationUpdate'
        Updated = $updated
        Failure = $failure
    }
}
