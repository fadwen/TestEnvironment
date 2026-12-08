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

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Clears module-scope state; the exported disconnect command asks.')]
    [CmdletBinding()]
    [OutputType([void])]
    param()

    Set-ADTestServerPin -Clear
    $script:ADConnection = $null
}
