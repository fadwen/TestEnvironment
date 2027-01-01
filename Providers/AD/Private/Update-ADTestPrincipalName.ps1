function Update-ADTestPrincipalName {
    <#
    .SYNOPSIS
        Gives a seeded service account the principal names it lacks

    .DESCRIPTION
        Adds the names that an attribute of the account does not hold yet: servicePrincipalName, the
        account's own, or msDS-AllowedToDelegateTo, the targets of its constrained delegation. The
        service account step calls it for the delegation of an account that it has just created, and for
        both of one that exists. Such an account can lack either: it is kept when the domain refuses its
        delegation, an earlier version gave it no names of its own, and a name can be taken away by hand.

        An account that exists is looked up under the seed OU and left alone when it does not carry the
        seed tag. In a domain without the seed OU there is none, and nothing failed. Nothing is taken
        away: a name that somebody added by hand stays.

        Nothing is written as an error. What failed is in the result, for the step to report with its
        own failures.

    .PARAMETER SamAccountName
        The sAMAccountName of the account.

    .PARAMETER Attribute
        The attribute that holds the names, by its name in the directory.

    .PARAMETER PrincipalName
        The service principal names that the attribute should hold.

    .PARAMETER NewAccount
        The distinguished name of an account that was created a moment ago. The attribute is empty then,
        so the account is not looked up.

    .INPUTS
        None.

    .OUTPUTS
        ADTestPrincipalNameUpdate. Updated, whether the account was written, and Failure, the message of what
        failed or nothing.

    .EXAMPLE
        $name = 'MSSQLSvc/sql.lab.example.com:1433'
        Update-ADTestPrincipalName -SamAccountName svc-sql -Attribute servicePrincipalName -PrincipalName $name

        DESCRIPTION: Adds the name to the account when it does not have it
        OUTPUT: Whether the account was written, and the message of a failure
        USE CASE: A seed that runs again after a name was taken away, or a delegation was refused

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('ADTestPrincipalNameUpdate')]
    param(
        [Parameter(Mandatory)]
        [string]$SamAccountName,

        [Parameter(Mandatory)]
        [ValidateSet('servicePrincipalName', 'msDS-AllowedToDelegateTo')]
        [string]$Attribute,

        [Parameter(Mandatory)]
        [string[]]$PrincipalName,

        [Parameter()]
        [string]$NewAccount
    )

    if ($Attribute -eq 'servicePrincipalName') {
        $action = 'Add the service principal names'
        $failed = 'Could not add the service principal names of'
    } else {
        $action = 'Allow constrained delegation to'
        $failed = 'Could not set constrained delegation on'
    }

    $updated = $false
    $failure = $null
    try {
        $identity = $NewAccount
        $missing = $PrincipalName
        if (-not $NewAccount) {
            $userArgs = @{
                Filter = "SamAccountName -eq '$SamAccountName'"
                SearchBase = 'OU={0},{1}' -f $script:ADTestRootName, (Get-ADTestDomain).DomainDN
                Properties = 'adminDescription', $Attribute
                ErrorAction = 'Stop'
            }
            $tag = (Get-ADTestSeedMarker).Tag
            $account = Get-ADUser @userArgs | Where-Object { $_.adminDescription -eq $tag }
            if ($account) {
                $identity = $account.DistinguishedName
                $held = [System.Collections.Generic.HashSet[string]]::new(
                    [string[]]@($account.$Attribute | Where-Object { $_ }),
                    [System.StringComparer]::OrdinalIgnoreCase)
                $missing = [string[]]@($PrincipalName | Where-Object { -not $held.Contains($_) })
            }
        }

        if ($identity -and $missing.Count -gt 0 -and
            $PSCmdlet.ShouldProcess($SamAccountName, "$action $($missing -join ', ')")) {
            Set-ADUser -Identity $identity -Add @{ $Attribute = $missing } -ErrorAction Stop
            $updated = $true
            Write-Verbose "${SamAccountName}: $action $($missing -join ', ')"
        }
    } catch {
        # A seed OU that does not exist holds no account to update, as before the first seed of a domain
        # that has an account of this name. Once there is an account, the same answer is a failure.
        if ($identity -or -not (Test-ADTestNotFoundError -ErrorRecord $_)) {
            $failure = "$failed ${SamAccountName}: $($_.Exception.Message)"
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'ADTestPrincipalNameUpdate'
        Updated = $updated
        Failure = $failure
    }
}
