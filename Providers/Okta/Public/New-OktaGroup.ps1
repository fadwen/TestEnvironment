function New-OktaGroup {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded Okta groups and assigns their members
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('OktaGroupResult')]
    param(
        [Parameter()]
        [string[]]$GroupName,

        [Parameter()]
        [switch]$SkipMemberAssignment,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OktaConnection

    $csvPath = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaGroups.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($GroupName) {
        $rows = @($rows | Where-Object { $GroupName -contains $_.Name })
        $unknown = @($GroupName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'OktaGroupResult'
        TotalGroups = $rows.Count
        CreatedGroups = 0
        UpdatedGroups = 0
        MembersAdded = 0
        Groups = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # One listing up front rather than a lookup per member. Membership is expressed as logins
    # in the CSV and ids in the API, and at eight users the whole mapping costs one call.
    try {
        $userIdByLogin = @{}
        if (-not $SkipMemberAssignment) {
            $userArgs = @{
                Prefix = $connection.Prefix
                EmailDomain = $connection.EmailDomain
                ErrorAction = 'Stop'
            }
            $seeded = @(Get-OktaSeededUser @userArgs)
            foreach ($user in $seeded) {
                $userIdByLogin[$user.profile.login] = $user.id
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $groups = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        # The display name is what goes to Okta, so the accented names actually reach the
        # directory. The CSV Name column stays ASCII and is the key that rules and member
        # lists refer to.
        $oktaName = '{0}-{1}' -f $connection.Prefix, $row.DisplayName
        $description = '{0} {1}' -f $row.Description, $connection.SeedMarker

        if (-not $PSCmdlet.ShouldProcess($oktaName, 'Create Okta group')) { continue }
        $action = 'create'

        try {
            $requestArgs = @{
                Method = 'GET'
                Path = '/api/v1/groups'
                Query = @{ q = $oktaName; limit = 50 }
                Paginate = $true
            }
            # The update writes the marker, which is what proves a group to teardown, so a group of
            # somebody else is refused here.
            $listed = @(Invoke-OktaRequest @requestArgs)
            $proofArgs = @{ Type = 'Groups'; Connection = $connection }
            $existing = Select-OktaSeededObject -Name $oktaName -Existing $listed @proofArgs

            if ($null -ne $existing) {
                $action = 'update'
                $requestArgs = @{
                    Method = 'PUT'
                    Path = "/api/v1/groups/$($existing.id)"
                    Body = @{ profile = @{ name = $oktaName; description = $description } }
                }
                $group = Invoke-OktaRequest @requestArgs
                $result.UpdatedGroups++
                Write-Verbose "Updated group $oktaName"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/api/v1/groups'
                    Body = @{ profile = @{ name = $oktaName; description = $description } }
                }
                $group = Invoke-OktaRequest @requestArgs
                $result.CreatedGroups++
                Write-Verbose "Created group $oktaName"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action group '$oktaName': $($_.Exception.Message)"
                ErrorId = 'OktaGroupNotCreated'
                TargetObject = $oktaName
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        $assigned = [System.Collections.Generic.List[string]]::new()

        if (-not $SkipMemberAssignment) {
            foreach ($memberPrefix in @($row.Members -split ';' | Where-Object { $_ })) {
                $login = '{0}@{1}' -f $memberPrefix, $connection.EmailDomain

                if (-not $userIdByLogin.ContainsKey($login)) {
                    $message = "Group '$oktaName' lists '$login', which does not exist. Skipped."
                    Add-TestStepFailure -ErrorList $result.Errors -Message $message
                    continue
                }

                # PUT is idempotent here: adding a user who is already a member returns
                # 204 rather than an error, so a re-run does not need a membership check.
                $requestArgs = @{
                    Method = 'PUT'
                    Path = "/api/v1/groups/$($group.id)/users/$($userIdByLogin[$login])"
                }
                try {
                    $null = Invoke-OktaRequest @requestArgs
                    $assigned.Add($login)
                    $result.MembersAdded++
                } catch {
                    $errorArgs = @{
                        Message = ("Group '$oktaName' exists, but '$login' could not be added: " +
                            $_.Exception.Message)
                        ErrorId = 'OktaGroupMemberNotAdded'
                        TargetObject = $oktaName
                        InnerException = $_.Exception
                    }
                    Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
                }
            }
        }

        $groups.Add([PSCustomObject]@{
                PSTypeName = 'OktaGroup'
                Id = $group.id
                Key = $row.Name
                Name = $oktaName
                Category = $row.Category
                Assignment = $row.Assignment
                Members = $assigned.ToArray()
            })
    }

    $result.Groups = $groups.ToArray()

    Write-Verbose ("Groups: $($result.CreatedGroups) created, $($result.UpdatedGroups) updated, " +
        "$($result.MembersAdded) memberships, $($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
