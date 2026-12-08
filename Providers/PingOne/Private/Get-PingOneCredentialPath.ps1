function Get-PingOneCredentialPath {
    <#
    .SYNOPSIS
        Returns the file a worker application's credential record is kept in

    .DESCRIPTION
        The record lives under the module's per-user credential folder, ~/.testenvironment, which
        Get-TestCredentialRoot creates and restricts to the current user. A path inside the module
        folder would sit in a working tree, one .gitignore mistake away from being pushed.

        The record is the one Export-PingOneCredential writes through the shared record writer:
        the environment id, the client id, and the secret protected or a pointer to the vault
        that holds it.

        -Legacy names the file an earlier version wrote instead, which held the protected secret
        and nothing else. It is read when there is no record, never written, and removed by the
        connect command once a record replaces it.

    .PARAMETER EnvironmentId
        Environment the secret belongs to. Included in the file name so several environments can
        be used from one machine without overwriting each other.

    .PARAMETER Legacy
        Return the path of the older .pingone.secret file, not the record's.

    .INPUTS
        None.

    .OUTPUTS
        System.String, the full path to the record.

    .EXAMPLE
        Get-PingOneCredentialPath -EnvironmentId $environmentId

        DESCRIPTION: Resolves the record path, creating the folder if needed
        OUTPUT: C:\Users\you\.testenvironment\0e2469df-....pingone.json
        USE CASE: Called by Connect-PingOneEnvironment -UseStoredSecret

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$EnvironmentId,

        [Parameter()]
        [switch]$Legacy
    )

    $extension = 'pingone.json'
    if ($Legacy) { $extension = 'pingone.secret' }
    return (Join-Path -Path (Get-TestCredentialRoot) -ChildPath ('{0}.{1}' -f $EnvironmentId, $extension))
}
