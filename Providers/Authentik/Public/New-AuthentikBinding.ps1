function New-AuthentikBinding {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded group, user and policy bindings
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('AuthentikBindingResult')]
    param(
        [Parameter()]
        [string[]]$Target,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikBindings.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($Target) {
        $rows = @($rows | Where-Object { $Target -contains $_.Target })
        $unknown = @($Target | Where-Object { $rows.Target -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikBindingResult'
        TotalBindings = $rows.Count
        CreatedBindings = 0
        ExistingBindings = 0
        Bindings = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # Every target and subject the CSV can name, resolved once. Each map is keyed the way the
    # CSV writes it, so a row never sees a UUID.
    $targets = @{}
    $subjects = @{}

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        foreach ($application in (Get-AuthentikSeededObject -Type Applications @listArgs)) {
            $key = $application.slug.Substring($marker.SlugPrefix.Length + 1)
            $targets["app:$key"] = [string]$application.pbm_uuid
        }
        foreach ($entitlement in (Get-AuthentikSeededObject -Type Entitlements @listArgs)) {
            if ($entitlement.attributes.PSObject.Properties['labKey']) {
                $targets["entitlement:$($entitlement.attributes.labKey)"] = [string]$entitlement.pbm_uuid
            }
        }
        foreach ($rule in (Get-AuthentikSeededObject -Type NotificationRules @listArgs)) {
            # A notification rule is itself a policy-binding model, so its pk is the target.
            $targets["rule:$($rule.name.Substring($marker.Prefix.Length))"] = [string]$rule.pk
        }
        foreach ($group in (Get-AuthentikSeededObject -Type Groups @listArgs)) {
            if ($group.attributes.PSObject.Properties['labKey']) {
                $subjects["group:$($group.attributes.labKey)"] = @{ group = [string]$group.pk }
            }
        }
        foreach ($user in (Get-AuthentikSeededObject -Type Users @listArgs)) {
            $subjects["user:$($user.username)"] = @{ user = [int]$user.pk }
        }
        foreach ($policy in (Get-AuthentikSeededObject -Type Policies @listArgs)) {
            $subjects["policy:$($policy.name.Substring($marker.Prefix.Length))"] = @{ policy = [string]$policy.pk }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $existingByTarget = @{}
    $bindings = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $label = '{0} -> {1}' -f $row.Subject, $row.Target

        if (-not $PSCmdlet.ShouldProcess($label, 'Create Authentik policy binding')) { continue }

        try {
            if (-not $targets.ContainsKey($row.Target)) {
                $message = ("Binding '$label' names target '$($row.Target)', which does not exist, or is not " +
                    'one the seed may use. Skipped.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }
            if (-not $subjects.ContainsKey($row.Subject)) {
                $message = ("Binding '$label' names subject '$($row.Subject)', which does not exist, or is not " +
                    'one the seed may use. Skipped.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }

            $targetUuid = $targets[$row.Target]
            $subject = $subjects[$row.Subject]

            if (-not $existingByTarget.ContainsKey($targetUuid)) {
                $requestArgs = @{
                    Method = 'GET'
                    Path = '/policies/bindings/'
                    Query = @{ target = $targetUuid }
                    Connection = $connection
                    Paginate = $true
                }
                $existingByTarget[$targetUuid] = @(Invoke-AuthentikRequest @requestArgs)
            }
            $duplicate = @($existingByTarget[$targetUuid] | Where-Object {
                    ($subject.ContainsKey('group') -and [string]$_.group -eq $subject.group) -or
                    ($subject.ContainsKey('user') -and [string]$_.user -eq [string]$subject.user) -or
                    ($subject.ContainsKey('policy') -and [string]$_.policy -eq $subject.policy)
                })

            $binding = $null
            if ($duplicate.Count -gt 0) {
                $binding = $duplicate[0]
                $result.ExistingBindings++
                Write-Verbose "Binding $label already exists"
            } else {
                $body = @{
                    target = $targetUuid
                    order = [int]$row.Order
                    enabled = ($row.Enabled -eq 'TRUE')
                    negate = ($row.Negate -eq 'TRUE')
                }
                foreach ($k in $subject.Keys) { $body[$k] = $subject[$k] }
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/policies/bindings/'
                    Body = $body
                    Connection = $connection
                }
                $binding = Invoke-AuthentikRequest @requestArgs
                $result.CreatedBindings++
                Write-Verbose "Created binding $label"
            }

            $bindings.Add([PSCustomObject]@{
                    PSTypeName = 'AuthentikBinding'
                    Id = [string]$binding.pk
                    Target = $row.Target
                    Subject = $row.Subject
                    Order = [int]$row.Order
                    Enabled = ($row.Enabled -eq 'TRUE')
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to create binding '$label': $($_.Exception.Message)"
                ErrorId = 'AuthentikBindingNotCreated'
                TargetObject = $label
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Bindings = $bindings.ToArray()

    Write-Verbose ("Bindings: $($result.CreatedBindings) created, $($result.ExistingBindings) existing, " +
        "$($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
