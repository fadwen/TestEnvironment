function Get-AuthentikCredentialRecordAccount {
    <#
    .SYNOPSIS
        Gets the name of the Authentik account a credential record names, when it still exists

    .DESCRIPTION
        A credential record is kept for each host, so it can belong to another account than the one
        the caller is working with: one made under another prefix. The account in the record decides.
        The bootstrap asks before it writes over the record and the teardown before it deletes it, and
        both ask through this one function, so the two cannot come to read a record differently.

        The user name is returned when the account still exists, and nothing when Authentik answers
        404 or the account is skipped. A record that names no account, and a lookup that fails, end
        the function with an error, because neither says whether the credential still works.

    .PARAMETER Record
        The record, as the object its JSON holds.

    .PARAMETER Connection
        The Authentik connection to ask.

    .PARAMETER SkipUsername
        User names that are not another account: the one a bootstrap is about to replace.

    .PARAMETER SkipPk
        Primary keys of accounts that are not asked for: the ones a teardown deleted, because its
        session may have ended with them.

    .PARAMETER CountSessionAccount
        Answers for the account the session is signed in as without asking Authentik: it exists. The
        teardown passes it; Test-AuthentikOwnAccount decides.

    .INPUTS
        None.

    .OUTPUTS
        System.String. The user name of the account.

    .EXAMPLE
        Get-AuthentikCredentialRecordAccount -Record $record -Connection $connection -SkipUsername $username

        DESCRIPTION: Asks Authentik for the account the record names, unless it is the one being replaced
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
        [string[]]$SkipUsername = @(),

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SkipPk = @(),

        [Parameter()]
        [switch]$CountSessionAccount
    )

    $username = $null
    $userPk = $null
    if ($Record.PSObject.Properties['username']) { $username = [string]$Record.username }
    if ($Record.PSObject.Properties['userPk']) { $userPk = [string]$Record.userPk }
    if ([string]::IsNullOrWhiteSpace($username) -or [string]::IsNullOrWhiteSpace($userPk)) {
        $errorArgs = @{
            Message = 'The record does not name its account.'
            ErrorId = 'AuthentikCredentialRecordNamesNoAccount'
            Category = [System.Management.Automation.ErrorCategory]::InvalidData
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }
    if ($SkipUsername -contains $username -or $SkipPk -contains $userPk) { return }

    try {
        if ($CountSessionAccount -and (Test-AuthentikOwnAccount -Connection $Connection -Username $username)) {
            $found = $true
        } else {
            $requestArgs = @{
                Method = 'GET'
                Path = "/core/users/$([int]$userPk)/"
                Connection = $Connection
                IgnoreStatus = 404
                ErrorAction = 'Stop'
            }
            $found = $null -ne (Invoke-AuthentikRequest @requestArgs)
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    if ($found) { $username }
}
