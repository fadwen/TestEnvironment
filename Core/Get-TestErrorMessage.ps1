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

    With -Text it does the same for a message that arrived without its record, such as the one
    in the result of a helper. There is no type to name then, so a text of periods and whitespace
    alone gives an empty string.

    .PARAMETER ErrorRecord
    The error to quote, usually $_ in a catch block.

    .PARAMETER Text
    The message to quote, where no error record came with it.

    .EXAMPLE
    try {
        Get-Item -LiteralPath $path -ErrorAction Stop
    } catch {
        Write-Warning "Could not read it: $(Get-TestErrorMessage -ErrorRecord $_). It is skipped."
    }

    Warns with the message of the failure followed by one period, whatever the failure's text ends with.

    .EXAMPLE
    $message = "$(Get-TestErrorMessage -Text $result.Message). The units in it were not tried."

    Adds a sentence to the message that a helper put in its result.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    System.String. The exception's message without trailing periods or whitespace.
    #>
    [CmdletBinding(DefaultParameterSetName = 'ErrorRecord')]
    [OutputType([string])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'ErrorRecord')]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,

        [Parameter(Mandatory, ParameterSetName = 'Text')]
        [AllowEmptyString()]
        [string]$Text
    )

    $isRecord = $PSCmdlet.ParameterSetName -eq 'ErrorRecord'
    # An ErrorRecord cannot be built without an exception, and an exception's Message is never
    # null: .NET falls back to a generic text when none was given.
    $quoted = if ($isRecord) { $ErrorRecord.Exception.Message } else { $Text }
    # One pass over the tail, so periods and whitespace are removed in any order: a message that
    # ends '. .' or in a period, a line break and another period loses all of them.
    $end = $quoted.Length
    while ($end -gt 0 -and ($quoted[$end - 1] -eq '.' -or [char]::IsWhiteSpace($quoted[$end - 1]))) {
        $end--
    }
    $quoted = $quoted.Substring(0, $end)
    if ($isRecord -and $quoted.Length -eq 0) {
        return $ErrorRecord.Exception.GetType().FullName
    }

    $quoted
}
