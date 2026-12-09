function Clear-FreeIPAConnection {
    <#
    .SYNOPSIS
        Disposes the FreeIPA HTTP client and forgets the connection

    .DESCRIPTION
        The local half of a FreeIPA disconnect. The connection holds an HttpClient, which keeps
        its sockets and the session cookie until it is disposed, so forgetting the connection
        is not enough.

        It makes no request, so it is safe to call while the module is being removed. Calling
        it with no connection does nothing.

    .EXAMPLE
        Clear-FreeIPAConnection

        DESCRIPTION: Releases what the connection holds and forgets it
        OUTPUT: None
        USE CASE: Called by Disconnect-FreeIPAEnvironment and by the module's OnRemove handler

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

    $connection = Get-Variable -Name FreeIPAConnection -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    $script:FreeIPAConnection = $null
    if ($connection -and $connection.Client) {
        try {
            $connection.Client.Dispose()
        } catch {
            Write-Verbose "The HTTP client did not dispose cleanly: $($_.Exception.Message)"
        }
    }
}
