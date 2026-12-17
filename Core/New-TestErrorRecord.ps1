function New-TestErrorRecord {
    <#
    .SYNOPSIS
        Builds the error record for a failure the module detects itself

    .DESCRIPTION
        An error that a function finds by itself, such as an account that already exists, needs a
        record with an ID of its own, so that a caller can tell it from the next one without
        reading the message. This builds it, and the caller raises it with ThrowTerminatingError or
        WriteError.

        New-TestWebRequestError is the counterpart for a web request that was refused.

    .PARAMETER Message
        What went wrong, and what to do about it.

    .PARAMETER ErrorId
        The identifier of the failure. It is the first part of the FullyQualifiedErrorId.

    .PARAMETER Category
        The PowerShell error category.

    .PARAMETER TargetObject
        The name of the object the failure is about. Never a credential.

    .PARAMETER InnerException
        The failure this one adds context to, kept as the inner exception so that the original
        message and type still reach a caller who looks for them.

    .INPUTS
        None.

    .OUTPUTS
        System.Management.Automation.ErrorRecord.

    .EXAMPLE
        $errorArgs = @{ ErrorId = 'OktaServiceAppExists'; Category = 'ResourceExists'; TargetObject = $appLabel }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))

        DESCRIPTION: Ends the calling function with an error of its own
        OUTPUT: An ErrorRecord with the ID OktaServiceAppExists
        USE CASE: A guard in front of a change

    .EXAMPLE
        $errorArgs = @{ ErrorId = 'EntraServiceAppNotCreated'; Category = 'NotSpecified'; InnerException = $_.Exception }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))

        DESCRIPTION: Ends the calling function from a catch, keeping the request's own failure inside
        OUTPUT: An ErrorRecord whose exception has the original as its InnerException
        USE CASE: A step that failed, named for what the command was doing

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Builds an object in memory and changes nothing.')]
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ErrorRecord])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter(Mandatory = $true)]
        [string]$ErrorId,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.ErrorCategory]$Category,

        [Parameter()]
        [AllowNull()]
        [object]$TargetObject,

        [Parameter()]
        [AllowNull()]
        [System.Exception]$InnerException
    )

    $exception = [System.InvalidOperationException]::new($Message, $InnerException)
    [System.Management.Automation.ErrorRecord]::new($exception, $ErrorId, $Category, $TargetObject)
}
