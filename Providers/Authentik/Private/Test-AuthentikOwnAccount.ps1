function Test-AuthentikOwnAccount {
    <#
    .SYNOPSIS
    Tests whether the session is signed in as the given Authentik account.

    .DESCRIPTION
    Compares the user name that Authentik gave for the session's token when it connected. How the
    session connected does not say it: the token of the service account works as an API token as
    well. Deleting the account that the session runs on ends the session, so a connection that does
    not know its user is a terminating error and not an answer.

    .PARAMETER Connection
    The Authentik connection to judge.

    .PARAMETER Username
    The user name of the account.

    .EXAMPLE
    Test-AuthentikOwnAccount -Connection $connection -Username 'zz-test-automation'

    Returns True in a session that uses the service account's token.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Connection,

        [Parameter(Mandatory)]
        [string]$Username
    )

    if ([string]::IsNullOrWhiteSpace($Connection['Identity'])) {
        $message = 'It is not known which Authentik user this session is signed in as. Connect again.'
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new($message), 'AuthentikIdentityUnknown',
                [System.Management.Automation.ErrorCategory]::InvalidResult, $Username))
    }

    [string]::Equals($Connection['Identity'], $Username, [System.StringComparison]::OrdinalIgnoreCase)
}
