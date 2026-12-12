function Test-ADTestNotFoundError {
    <#
    .SYNOPSIS
        Tells a lookup that found nothing from one that failed

    .DESCRIPTION
        The ActiveDirectory, GroupPolicy and DnsServer cmdlets raise an error for an object, or a
        search base, that does not exist, and they raise one when the server cannot answer. A
        teardown has to treat the two differently: the first means there is nothing to remove, the
        second means nobody knows.

        The error's category separates them, so the decision does not depend on the language of
        the message. The GroupPolicy cmdlets raise some of these as a COM exception without a
        category, and those are recognised by the directory's own code for a missing object.

    .PARAMETER ErrorRecord
        The error the lookup raised.

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean. True when the error says the object does not exist.

    .EXAMPLE
        try { Get-ADUser -Filter * -SearchBase $path -ErrorAction Stop } catch { Test-ADTestNotFoundError $_ }

        DESCRIPTION: Asks whether the search base was missing
        OUTPUT: True for a missing search base, False for a server that could not be reached
        USE CASE: The searches in Remove-ADEnvironment

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    # A cmdlet that is not installed carries the same category, and says nothing about the object.
    if ($ErrorRecord.Exception -is [System.Management.Automation.CommandNotFoundException]) {
        return $false
    }

    # 0x80072030, ERROR_DS_NO_SUCH_OBJECT.
    $noSuchObject = -2147016656
    $ErrorRecord.CategoryInfo.Category -eq [System.Management.Automation.ErrorCategory]::ObjectNotFound -or
    $ErrorRecord.Exception.HResult -eq $noSuchObject
}
