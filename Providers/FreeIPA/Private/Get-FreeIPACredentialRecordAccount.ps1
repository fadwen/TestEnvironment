function Get-FreeIPACredentialRecordAccount {
    <#
    .SYNOPSIS
        Gets the FreeIPA account named in a credential record, if it still exists

    .DESCRIPTION
        A credential record is kept for each host, so it can belong to another account than the one
        the caller is working with: one made under another prefix. The account in the record decides.
        The bootstrap asks before it writes over the record and the teardown before it deletes it, and
        both ask through this one function, as Get-FreeIPAServiceApp does for its status, so they
        cannot come to read a record differently.

        The user name is returned when the account still exists, and nothing when the realm answers
        NotFound or the account is one of -SkipUsername. A record that names no account, and a lookup
        that fails, end the function with an error, because neither says whether the credential still
        works.

    .PARAMETER Record
        The record, as the object its JSON holds.

    .PARAMETER Connection
        The FreeIPA connection to ask.

    .PARAMETER SkipUsername
        User names that are not another account: the one a bootstrap is about to replace, or the ones
        a teardown deleted, which are not asked for because its session may have ended with them.

    .INPUTS
        None.

    .OUTPUTS
        System.String. The user name of the account.

    .EXAMPLE
        Get-FreeIPACredentialRecordAccount -Record $record -Connection $connection -SkipUsername $username

        DESCRIPTION: Asks the realm for the account the record names, unless it is the one being replaced
        OUTPUT: The account's user name, or nothing when it is gone
        USE CASE: Given to Assert-TestCredentialRecordFree and Remove-TestCredentialRecord as -FindAccount

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [object]$Record,

        [Parameter(Mandatory = $true)]
        [hashtable]$Connection,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SkipUsername = @()
    )

    $username = $null
    if ($Record.PSObject.Properties['username']) { $username = [string]$Record.username }
    if ([string]::IsNullOrWhiteSpace($username)) {
        $errorArgs = @{
            Message = 'The record does not name its account.'
            ErrorId = 'FreeIPACredentialRecordNamesNoAccount'
            Category = [System.Management.Automation.ErrorCategory]::InvalidData
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }
    if ($SkipUsername -contains $username) { return }

    try {
        $requestArgs = @{
            Method = 'user_show'
            Arguments = $username
            IgnoreError = 'NotFound'
            Connection = $Connection
            ErrorAction = 'Stop'
        }
        $account = Invoke-FreeIPARequest @requestArgs
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    if ($null -ne $account) { $username }
}
