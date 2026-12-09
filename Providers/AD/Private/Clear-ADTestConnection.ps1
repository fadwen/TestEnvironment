function Clear-ADTestConnection {
    <#
    .SYNOPSIS
        Removes the domain controller pin and forgets the AD connection

    .DESCRIPTION
        The local half of an Active Directory disconnect. Connecting pins every AD and DNS
        cmdlet to one domain controller through the module's $PSDefaultParameterValues, a
        variable the module fills but did not create, so forgetting the connection would leave
        the pin behind.

        It makes no request, so it is safe to call while the module is being removed. Calling
        it with no connection does nothing.

    .EXAMPLE
        Clear-ADTestConnection

        DESCRIPTION: Releases what the connection holds and forgets it
        OUTPUT: None
        USE CASE: Called by Disconnect-ADEnvironment and by the module's OnRemove handler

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

    Set-ADTestServerPin -Clear
    $script:ADConnection = $null
}
