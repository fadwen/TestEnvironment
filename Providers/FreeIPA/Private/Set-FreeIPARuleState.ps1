function Set-FreeIPARuleState {
    <#
    .SYNOPSIS
        Enables or disables a rule as its row asks, and answers which it is

    .DESCRIPTION
        HBAC rules, sudo rules, CA ACLs, SELinux user maps and certificate mapping rules are made
        enabled, and each kind has an enable and a disable method of the same shape. A new rule is sent
        one only when its row wants it disabled. One that exists is sent one either way, because somebody
        may have changed it, and the answer that it is so already is no failure.

        A refusal is kept in the lists of the step, as Add-TestStepError does, and does not end the step:
        the rule stands. Its state is then not known, and a caller has to say so, because a rule that was
        to be disabled and is not is in force.

    .PARAMETER Noun
        The part of the method before the verb: hbacrule, sudorule, caacl, selinuxusermap or certmaprule.

    .PARAMETER Name
        The rule.

    .PARAMETER Disable
        The row wants the rule disabled.

    .PARAMETER IsNew
        This run made the rule, so it is enabled.

    .PARAMETER What
        The rule as the message names it, for example "HBAC rule 'zz-test-staff-bastion'".

    .PARAMETER ErrorId
        The id of the error that is written for a refusal.

    .PARAMETER ErrorList
        The Errors of the result of the step.

    .PARAMETER RecordList
        The errors that the step writes after its result.

    .PARAMETER Connection
        The connection to send through.

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean. Whether the rule is enabled, or nothing when the realm refused the request.

    .EXAMPLE
        $stateArgs = @{
            Noun = 'hbacrule'; Name = $name; Disable = $true; IsNew = $true; What = "HBAC rule '$name'"
            ErrorId = 'FreeIPAHbacRuleStateNotSet'; Connection = $connection; Confirm = $false
        }
        Set-FreeIPARuleState -ErrorList $result.Errors -RecordList $passOn @stateArgs

        DESCRIPTION: Disables a rule that the step has just made
        OUTPUT: False
        USE CASE: The steps whose rows have an Enabled column

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[a-z]+$')]
        [string]$Noun,

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [switch]$Disable,

        [Parameter()]
        [switch]$IsNew,

        [Parameter(Mandatory)]
        [string]$What,

        [Parameter(Mandatory)]
        [string]$ErrorId,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$ErrorList,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]$RecordList,

        [Parameter(Mandatory)]
        [hashtable]$Connection
    )

    if ($IsNew -and -not $Disable) { return $true }
    $verb = 'enable'
    $already = 'AlreadyActive'
    if ($Disable) {
        $verb = 'disable'
        $already = 'AlreadyInactive'
    }
    # $null is written out, because ConvertTo-Json on Windows PowerShell 5.1 turns the empty answer of a
    # bare return into {} where the caller keeps it in a property.
    if (-not $PSCmdlet.ShouldProcess($Name, "$verb FreeIPA rule")) { return $null }

    try {
        $requestArgs = @{
            Method = "${Noun}_$verb"
            Arguments = $Name
            IgnoreError = $already
            Connection = $Connection
        }
        $null = Invoke-FreeIPARequest @requestArgs
    } catch {
        $errorArgs = @{
            Message = "$What exists, but could not be ${verb}d: $($_.Exception.Message)"
            ErrorId = $ErrorId
            TargetObject = $Name
            InnerException = $_.Exception
        }
        Add-TestStepError -ErrorList $ErrorList -RecordList $RecordList @errorArgs
        return $null
    }
    -not $Disable
}
