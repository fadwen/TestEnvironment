function Assert-TestCredentialRecordFree {
    <#
    .SYNOPSIS
        Fails when a credential record belongs to another account that still exists

    .DESCRIPTION
        A credential record is named after its host alone, so the bootstrap of a second account on
        the same service would write over the record of the first. The first account stays on the
        service with a working credential, and the only copy of that credential is gone, or the only
        pointer to the vault secret that holds it.

        A bootstrap calls this before it changes anything. It ends with an error when the record at
        the path belongs to another service, or to another account that still exists, or when that
        could not be found out. No record, a record of the account being replaced and a record of an
        account that is gone are all fine, and nothing is written.

        Remove-TestCredentialRecord applies the same rule to a deletion.

    .PARAMETER Path
        The credential record that is about to be written.

    .PARAMETER ServiceUrl
        The address of the service the new account is for.

    .PARAMETER ServiceField
        The field of the record that holds the address of its service.

    .PARAMETER FindAccount
        A script block that gets the record and returns the name of its account when that is another
        one and still exists, and nothing otherwise. It throws when it cannot tell. The provider's
        Get-<Provider>CredentialRecordAccount, given as ${function:...}, is what each bootstrap passes.

    .PARAMETER FindAccountParameter
        Named arguments for -FindAccount, after the record: the connection, and the accounts that are
        not another one. Passed this way, the block reads nothing from the scope that calls it.

    .PARAMETER Advice
        What the errors tell the person to do, after saying that nothing was changed. The default
        advises -CredentialPath, which a provider whose record is named after its tenant does not
        have, so that provider passes its own.

    .PARAMETER AllowUnreadable
        Accepts a record that cannot be interpreted or names no service. The bootstrap passes its
        -Force here, which is what the errors about such a record advise.

    .INPUTS
        None.

    .OUTPUTS
        None.

    .EXAMPLE
        $recordArgs = @{ Path = $recordPath; ServiceUrl = $connection.BaseUrl; ServiceField = 'baseUrl' }
        $findArgs = @{ Connection = $connection; SkipUsername = $username }
        $findAccount = ${function:Get-FreeIPACredentialRecordAccount}
        Assert-TestCredentialRecordFree @recordArgs -FindAccount $findAccount -FindAccountParameter $findArgs

        DESCRIPTION: Checks the record before a service account is created
        OUTPUT: Nothing, or a terminating error that names the other account and -CredentialPath
        USE CASE: A bootstrap under a second prefix or label on the same host

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$ServiceUrl,

        [Parameter(Mandatory = $true)]
        [string]$ServiceField,

        [Parameter(Mandatory = $true)]
        [scriptblock]$FindAccount,

        [Parameter()]
        [hashtable]$FindAccountParameter = @{},

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$Advice = 'Pass -CredentialPath to keep the new credential in a file of its own.',

        [Parameter()]
        [switch]$AllowUnreadable
    )

    $nextStep = "Nothing was changed. $Advice"

    try {
        $bytes = [System.IO.File]::ReadAllBytes($PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path))
    } catch {
        $cause = $_.Exception.GetBaseException()
        if ($cause -is [System.IO.FileNotFoundException] -or $cause -is [System.IO.DirectoryNotFoundException]) {
            return
        }
        $message = "The credential record '$Path' could not be read: $($cause.Message) $nextStep"
        $errorArgs = @{ ErrorId = 'TestCredentialRecordUnreadable'; Category = 'ReadError'; TargetObject = $Path }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
    }

    $record = $null
    try {
        # A UTF-8 byte order mark is legal in a file and not in JSON, as Import-TestCredentialRecord says.
        $text = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        $record = ConvertFrom-Json -InputObject $text -ErrorAction Stop
    } catch {
        Write-Verbose "The credential record '$Path' is not JSON: $($_.Exception.Message)"
    }
    $recordUrl = ''
    if ($record -is [System.Management.Automation.PSCustomObject] -and $record.PSObject.Properties[$ServiceField]) {
        $recordUrl = [string]$record.$ServiceField
    }
    if (-not $recordUrl) {
        if ($AllowUnreadable) { return }
        $message = ("The file '$Path' does not say which account it belongs to, and it may hold the only copy of " +
            "a credential. $nextStep Pass -Force to write over it.")
        $errorArgs = @{ ErrorId = 'TestCredentialRecordUnreadable'; Category = 'InvalidData'; TargetObject = $Path }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
    }

    $other = $null
    $lookupFailure = $null
    if ($recordUrl.TrimEnd('/') -ne $ServiceUrl.TrimEnd('/')) {
        $other = "an account on $recordUrl"
    } else {
        try {
            $name = [string](& $FindAccount $record @FindAccountParameter)
            if ($name) { $other = "'$name', which still exists" }
        } catch {
            $lookupFailure = $_.Exception.Message
        }
    }
    if ($null -ne $lookupFailure) {
        $message = ("It is not known whether the account of the credential record '$Path' still exists: " +
            "$lookupFailure $nextStep")
        $errorArgs = @{ ErrorId = 'TestCredentialAccountUnknown'; Category = 'InvalidResult'; TargetObject = $Path }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
    }
    if ($null -ne $other) {
        $message = ("The credential record '$Path' belongs to $other, and it is the only copy of that account's " +
            "credential. $nextStep")
        $errorArgs = @{ ErrorId = 'TestCredentialRecordInUse'; Category = 'ResourceExists'; TargetObject = $Path }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
    }
}
