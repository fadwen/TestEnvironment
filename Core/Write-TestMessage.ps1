function Write-TestMessage {
    <#
    .SYNOPSIS
        Writes a formatted console message during a seeding or teardown run

    .DESCRIPTION
        The running commentary a long operation prints: which step it is on, what it skipped,
        what went wrong. Distinct from Write-TestProgress, which drives the progress bar - this
        writes lines a person reads afterwards in a transcript.

        The AD and Okta providers arrived with a copy of this each, identical down to the
        colours and the row of equals signs around a header, under two names that did not look
        related. That is the whole argument for Core in one function: neither copy was wrong,
        and keeping both would have meant changing a colour twice.

        The lines go to the information stream through Write-TestInformation, never to the
        pipeline, where a caller assigning the result would silently collect them. The
        -InformationAction value the called command was given decides whether they are shown,
        and without one they are, so a person watching a five-minute operation sees the
        commentary and an automated caller can silence it with SilentlyContinue or Ignore.

    .PARAMETER Message
        The text to write.

    .PARAMETER Type
        How to present it. Header wraps the message in rules; the rest are colour only.

    .EXAMPLE
        Write-TestMessage -Message 'Step 2: Creating User Accounts' -Type Info

        DESCRIPTION: Writes a step heading in green
        OUTPUT: Step 2: Creating User Accounts
        USE CASE: Called throughout the seeding orchestrators

    .EXAMPLE
        Write-TestMessage -Message 'Active Directory Test Environment Creation' -Type Header

        DESCRIPTION: Writes a banner bounded by rules
        OUTPUT: The message between two rows of equals signs, in cyan
        USE CASE: The start of a multi-step operation

    .INPUTS
        None.

    .OUTPUTS
        None.

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([void])]
    # Console commentary is the entire purpose of this function. Write-Output would put it in the
    # pipeline, where a caller assigning a result would silently collect it.
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter()]
        [ValidateSet('Info', 'Warning', 'Error', 'Success', 'Header')]
        [string]$Type = 'Info'
    )

    switch ($Type) {
        'Header' {
            Write-TestInformation "`n=========================================" -ForegroundColor Cyan
            Write-TestInformation "   $Message" -ForegroundColor Cyan
            Write-TestInformation "=========================================" -ForegroundColor Cyan
        }
        'Info' { Write-TestInformation $Message -ForegroundColor Green }
        'Warning' { Write-TestInformation $Message -ForegroundColor Yellow }
        'Error' { Write-TestInformation $Message -ForegroundColor Red }
        'Success' { Write-TestInformation $Message -ForegroundColor Green }
    }
}
