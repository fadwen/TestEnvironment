function Add-FreeIPAMember {
    <#
    .SYNOPSIS
        Adds members to a FreeIPA object through its add-member method, allowing repeats

    .DESCRIPTION
        Every FreeIPA object that holds members - a group, a netgroup, an HBAC rule, a sudo
        rule, a role, a delegation target - takes them through a method of the same shape:
        the object's name as the argument and one list per member kind in the options. The
        call never fails as a whole; it answers with a count of completed changes and a
        'failed' tree, and 'This entry is already a member' in that tree is the normal
        answer on a re-run, as is 'ID View already applied' from idview_apply. This makes
        the call once for every kind that has members, drops the repeats, and keeps what is
        left in the lists of the step, as Add-TestStepError does, so that each step does not
        carry the same twenty lines.

        A member that the realm refused is one failure, and a request that failed as a whole
        is one for all of its members. Neither ends the step: the object that the members were
        for stands, so the step goes on and has it in its result.

    .PARAMETER Method
        The add-member method: group_add_member, hbacrule_add_user, sudorule_add_runasuser
        and so on.

    .PARAMETER Name
        The object the members join.

    .PARAMETER Members
        A hashtable of kind to names: @{ user = @('jnino'); group = @('zz-test-all-staff') }.
        Kinds with no names are dropped, and nothing is sent when none remain.

    .PARAMETER Action
        What the call does, as the message has it after 'Could not' and 'Failed to': for example
        "add members to group 'zz-test-all-staff'".

    .PARAMETER ErrorId
        The id of the error that is written for a failure.

    .PARAMETER ErrorList
        The Errors of the result of the step.

    .PARAMETER RecordList
        The errors that the step writes after its result.

    .PARAMETER Connection
        The connection to send through. Defaults to the active one.

    .INPUTS
        None.

    .OUTPUTS
        FreeIPAMemberResult with Completed and Refused. Refused holds the names that are not known to be
        a member after the call, which is all of them when the request failed.

    .EXAMPLE
        $memberArgs = @{
            Method = 'hbacrule_add_user'
            Name = 'zz-test-staff-bastion'
            Members = @{ group = @('zz-test-all-staff') }
            Action = "add members to HBAC rule 'zz-test-staff-bastion'"
            ErrorId = 'FreeIPAHbacMemberNotAdded'
        }
        Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs

        DESCRIPTION: Adds a group to an HBAC rule's who-clause
        OUTPUT: Completed 1, nobody refused
        USE CASE: Every step that assigns membership

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    # Exception to FUN-30: every caller adds members only inside a ShouldProcess it has already
    # answered, for creating the object or for the membership itself. A second question here would
    # ask -Confirm again for the same change.
    [CmdletBinding()]
    [OutputType('FreeIPAMemberResult')]
    param(
        [Parameter(Mandatory = $true)]
        [ValidatePattern('^[a-z][a-z0-9_]*$')]
        [string]$Method,

        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [hashtable]$Members,

        [Parameter(Mandatory = $true)]
        [string]$Action,

        [Parameter(Mandatory = $true)]
        [string]$ErrorId,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$ErrorList,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]$RecordList,

        [Parameter()]
        [hashtable]$Connection
    )

    $options = @{}
    foreach ($kind in $Members.Keys) {
        $names = @($Members[$kind] | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        if ($names.Count -gt 0) { $options[[string]$kind] = [object[]]$names }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAMemberResult'
        Completed = 0
        Refused = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    }
    if ($options.Count -eq 0) { return $result }

    $activeConnection = $Connection
    if (-not $activeConnection) { $activeConnection = Get-FreeIPAConnection }
    $request = @{ Method = $Method; Arguments = $Name; Options = $options; Connection = $activeConnection }
    try {
        $outcome = Invoke-FreeIPARequest @request
    } catch {
        $errorArgs = @{
            Message = "Failed to ${Action}: $($_.Exception.Message)"
            ErrorId = $ErrorId
            TargetObject = $Name
            InnerException = $_.Exception
        }
        Add-TestStepError -ErrorList $ErrorList -RecordList $RecordList @errorArgs
        foreach ($names in $options.Values) { $result.Refused.UnionWith([string[]]$names) }
        return $result
    }
    if ($outcome -and $outcome.PSObject.Properties['completed']) { $result.Completed = [int]$outcome.completed }
    foreach ($failure in @(Get-FreeIPAMemberFailure -Outcome $outcome)) {
        # A repeat on a re-run: the member, or the host an ID view applies to, is already there.
        if ($failure -like '*already a member*' -or $failure -like '*ID View already applied*') { continue }
        $errorArgs = @{
            Message = "Could not ${Action}: $Method on ${Name}: $failure"
            ErrorId = $ErrorId
            TargetObject = $Name
        }
        Add-TestStepError -ErrorList $ErrorList -RecordList $RecordList @errorArgs
        # A line is the kind, the name and the reason: 'user jnino: no such entry'.
        $null = $result.Refused.Add(($failure -replace '^\S+ ', '' -replace ': .*$', ''))
    }
    $result
}
