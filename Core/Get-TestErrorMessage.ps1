function Get-TestErrorMessage {
    <#
    .SYNOPSIS
    Gets an error's message without trailing periods, to quote in another message.

    .DESCRIPTION
    Returns the message of the exception an error record carries, with any whitespace and
    periods at its end removed. A message that quotes another error writes
    "...: $(Get-TestErrorMessage -ErrorRecord $_). The next sentence" and ends that error's
    sentence with exactly one period, whether or not the original text had one. Most .NET and
    SecretManagement messages end with a period, and quoting them as they are gave
    "vault.. If the vault is locked".

    The message is read from the exception, as the callers read it before, and never from the
    record's ErrorDetails, which can hold the body of a web response. An exception whose
    message is empty, or only periods and whitespace, is named by its type instead, so the
    sentence still says what failed.

    .PARAMETER ErrorRecord
    The error to quote, usually $_ in a catch block.

    .EXAMPLE
    try {
        Get-Item -LiteralPath $path -ErrorAction Stop
    } catch {
        Write-Warning "Could not read it: $(Get-TestErrorMessage -ErrorRecord $_). It is skipped."
    }

    Warns with the message of the failure followed by one period, whatever the failure's text ends with.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    System.String. The exception's message without trailing periods or whitespace.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    # An ErrorRecord cannot be built without an exception, and an exception's Message is never
    # null: .NET falls back to a generic text when none was given.
    $exception = $ErrorRecord.Exception
    # One pass over the tail, so periods and whitespace are removed in any order: a message that
    # ends '. .' or in a period, a line break and another period loses all of them.
    $text = $exception.Message
    $end = $text.Length
    while ($end -gt 0 -and ($text[$end - 1] -eq '.' -or [char]::IsWhiteSpace($text[$end - 1]))) {
        $end--
    }
    $text = $text.Substring(0, $end)
    if ($text.Length -eq 0) {
        return $exception.GetType().FullName
    }

    $text
}
