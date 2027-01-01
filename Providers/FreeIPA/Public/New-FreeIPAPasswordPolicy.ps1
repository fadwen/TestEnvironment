function New-FreeIPAPasswordPolicy {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded password policies, one for each seeded group
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPAPasswordPolicyResult')]
    param(
        [Parameter()]
        [string[]]$GroupName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-FreeIPADataPath) -ChildPath 'FreeIPAPasswordPolicies.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
    if ($GroupName) {
        $rows = @($rows | Where-Object { $GroupName -contains $_.Group })
        $unknown = @($GroupName | Where-Object { $rows.Group -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAPasswordPolicyResult'
        TotalPolicies = $rows.Count
        CreatedPolicies = 0
        UpdatedPolicies = 0
        Policies = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existing = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type PasswordPolicies @listArgs)) {
            $existing[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # The CSV columns, in the API's own attribute names.
    $attributeOf = [ordered]@{
        Priority = 'cospriority'
        MaxLife = 'krbmaxpwdlife'
        MinLife = 'krbminpwdlife'
        History = 'krbpwdhistorylength'
        MinClasses = 'krbpwdmindiffchars'
        MinLength = 'krbpwdminlength'
        MaxFail = 'krbpwdmaxfailure'
        FailInterval = 'krbpwdfailurecountinterval'
        LockoutTime = 'krbpwdlockoutduration'
        GraceLimit = 'passwordgracelimit'
    }

    $policies = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $rows) {
        $groupNameInRealm = Resolve-FreeIPASeedName -Key $row.Group -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($groupNameInRealm, 'Create FreeIPA password policy')) { continue }
        $action = if ($existing.ContainsKey($groupNameInRealm)) { 'update' } else { 'create' }
        try {
            $options = @{}
            foreach ($column in $attributeOf.Keys) {
                if ($row.$column -match '^-?\d+$') { $options[$attributeOf[$column]] = [int]$row.$column }
            }

            if ($existing.ContainsKey($groupNameInRealm)) {
                $null = Invoke-FreeIPARequest -Method 'pwpolicy_mod' -Arguments $groupNameInRealm -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                $result.UpdatedPolicies++
            } else {
                $null = Invoke-FreeIPARequest -Method 'pwpolicy_add' -Arguments $groupNameInRealm -Options $options -Connection $connection
                $result.CreatedPolicies++
                Write-Verbose "Created password policy for $groupNameInRealm"
            }
            $policies.Add([PSCustomObject]@{ Key = $row.Group; Group = $groupNameInRealm; Priority = $row.Priority })
        } catch {
            $errorArgs = @{
                Message = "Failed to $action the password policy for '$groupNameInRealm': $($_.Exception.Message)"
                ErrorId = 'FreeIPAPasswordPolicyNotCreated'
                TargetObject = $groupNameInRealm
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Policies = $policies.ToArray()
    Write-Verbose "Password policies: $($result.CreatedPolicies) created, $($result.UpdatedPolicies) updated, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
