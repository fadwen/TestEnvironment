function New-FreeIPASelinuxUserMap {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded SELinux user maps from Data\FreeIPASelinuxUserMaps.csv
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPASelinuxUserMapResult')]
    param(
        [Parameter()]
        [string[]]$MapName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-FreeIPADataPath) -ChildPath 'FreeIPASelinuxUserMaps.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
    if ($MapName) {
        $rows = @($rows | Where-Object { $MapName -contains $_.Name })
        $unknown = @($MapName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPASelinuxUserMapResult'
        TotalMaps = $rows.Count
        CreatedMaps = 0
        UpdatedMaps = 0
        MembershipsApplied = 0
        Maps = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $split = { param($value) @([string]$value -split ';' | Where-Object { $_ }) }
    $resolve = { param($keys, $kind) @(& $split $keys | ForEach-Object { Resolve-FreeIPASeedName -Key $_ -Kind $kind -Marker $marker -Connection $connection }) }

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existing = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type SelinuxUserMaps @listArgs)) {
            $existing[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $maps = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $rows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA SELinux user map')) { continue }
        $action = if ($existing.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{
                ipaselinuxuser = $row.SelinuxUser
                description = ('{0} {1}' -f $row.Description, $marker.Marker).Trim()
            }
            if ($row.HbacRule) { $options['seealso'] = Resolve-FreeIPASeedName -Key $row.HbacRule -Marker $marker -Connection $connection }

            if ($existing.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'selinuxusermap_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                $result.UpdatedMaps++
            } else {
                $null = Invoke-FreeIPARequest -Method 'selinuxusermap_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedMaps++
                Write-Verbose "Created SELinux user map $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action SELinux user map '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPASelinuxUserMapNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        $clauses = @()
        if (-not $row.HbacRule) {
            $clauses = @(
                @{
                    Method = 'selinuxusermap_add_user'
                    Members = @{ user = @(& $split $row.Users); group = @(& $resolve $row.Groups 'Name') }
                }
                @{
                    Method = 'selinuxusermap_add_host'
                    Members = @{
                        host = @(& $resolve $row.Hosts 'Host')
                        hostgroup = @(& $resolve $row.Hostgroups 'Name')
                    }
                }
            )
        }
        foreach ($clause in $clauses) {
            $memberArgs = @{
                Method = $clause.Method
                Name = $name
                Members = $clause.Members
                Action = "add members to SELinux user map '$name'"
                ErrorId = 'FreeIPASelinuxMemberNotAdded'
                Connection = $connection
            }
            $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
            $result.MembershipsApplied += $added.Completed
        }

        $stateArgs = @{
            Noun = 'selinuxusermap'
            Name = $name
            Disable = $row.Enabled -eq 'FALSE'
            IsNew = $action -eq 'create'
            What = "SELinux user map '$name'"
            ErrorId = 'FreeIPASelinuxUserMapStateNotSet'
            Connection = $connection
            # Asked for with the rule.
            Confirm = $false
        }
        $isEnabled = Set-FreeIPARuleState -ErrorList $result.Errors -RecordList $passOn @stateArgs
        $maps.Add([PSCustomObject]@{
                Key = $row.Name
                Name = $name
                SelinuxUser = $row.SelinuxUser
                Enabled = $isEnabled
            })
    }

    $result.Maps = $maps.ToArray()
    Write-Verbose "SELinux maps: $($result.CreatedMaps) created, $($result.UpdatedMaps) updated, $($result.MembershipsApplied) memberships, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
