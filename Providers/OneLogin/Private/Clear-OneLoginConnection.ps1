function Clear-OneLoginConnection {
    <#
    .SYNOPSIS
        Disposes the OneLogin client secret and forgets the connection

    .DESCRIPTION
        The local half of a OneLogin disconnect. The connection holds the client secret as a
        SecureString and the access token as text. Disposing the SecureString is what zeroes
        it, so a reference held elsewhere cannot read it afterwards; forgetting the connection
        would leave it readable.

        Revoking the access token is a request to the account and is not done here:
        Disconnect-OneLoginEnvironment revokes it before it calls this.

        It makes no request, so it is safe to call while the module is being removed. Calling
        it with no connection does nothing.

    .EXAMPLE
        Clear-OneLoginConnection

        DESCRIPTION: Releases what the connection holds and forgets it
        OUTPUT: None
        USE CASE: Called by Disconnect-OneLoginEnvironment and by the module's OnRemove handler

    .INPUTS
        None.

    .OUTPUTS
        None.

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    # Exception to FUN-30: it releases only the connection this module holds in memory, nothing
    # outside this session. The module's OnRemove handler calls it as well as the disconnect, and
    # a removal under -WhatIf or refused at -Confirm must still release what it holds, so
    # the release cannot be one a question can skip.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Releases only module-scope state; see the FUN-30 exception above.')]
    [CmdletBinding()]
    [OutputType([void])]
    param()

    $connection = Get-Variable -Name OneLoginConnection -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($connection) {
        $connection.AccessToken = $null
        if ($connection.ClientSecret -is [System.Security.SecureString]) {
            $connection.ClientSecret.Dispose()
        }
    }

    # Set to $null rather than removed: the module assigns it when it loads, and a function that
    # asks whether there is a connection reads it under strict mode.
    $script:OneLoginConnection = $null
}
