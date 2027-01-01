function New-OktaLinkedObject {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the linked object definition and links seeded users with it
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('OktaLinkedObjectResult')]
    param(
        [Parameter()]
        [switch]$SkipLinks,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OktaConnection

    $dataFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaLinkedObjects.csv'
    $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)

    $result = [PSCustomObject]@{
        PSTypeName = 'OktaLinkedObjectResult'
        Definitions = @()
        LinksCreated = 0
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    try {
        $userIdByLogin = @{}
        if (-not $SkipLinks) {
            $userArgs = @{
                Prefix = $connection.Prefix
                EmailDomain = $connection.EmailDomain
                ErrorAction = 'Stop'
            }
            $seeded = @(Get-OktaSeededUser @userArgs)
            foreach ($user in $seeded) { $userIdByLogin[$user.profile.login] = $user.id }
        }

        $linkPath = '/api/v1/meta/schemas/user/linkedObjects'
        $existing = @(Invoke-OktaRequest -Method GET -Path $linkPath -ErrorAction Stop)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    $definitions = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $primaryName = Get-OktaLinkedObjectName -Prefix $connection.Prefix -Name $row.PrimaryName
        $associatedName = Get-OktaLinkedObjectName -Prefix $connection.Prefix -Name $row.AssociatedName

        try {
            # Either name may be taken, by the primary or the associated half of a definition.
            $alreadyThere = @($existing | Where-Object {
                    @($_.primary.name, $_.associated.name) -contains $primaryName -or
                    @($_.primary.name, $_.associated.name) -contains $associatedName
                })
            $proofArgs = @{ Prefix = $connection.Prefix; SeedMarker = $connection.SeedMarker }
            $foreign = @($alreadyThere | Where-Object {
                    $_.primary.name -cne $primaryName -or $_.associated.name -cne $associatedName -or
                    -not (Test-OktaSeededLinkedObject -Definition $_ @proofArgs)
                })

            if ($foreign.Count -gt 0) {
                # Adopting it would make it teardown's to delete, and deleting a definition takes
                # every link made with it, on every user.
                $message = ("Linked object '$primaryName' or '$associatedName' already exists and " +
                    'was not created by the seed. It was left as it is and no links were made.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }

            # A declined definition under -WhatIf still previews its links, which then say what
            # they would do; declined under -Confirm, there is no definition to link with.
            $definitionReady = $alreadyThere.Count -gt 0
            $declineReason = [System.Management.Automation.ShouldProcessReason]::None
            $createDefinition = (-not $definitionReady) -and $PSCmdlet.ShouldProcess(
                "Creating Okta linked object definition '$primaryName'.",
                "Create Okta linked object definition '$primaryName'?",
                'Confirm', [ref]$declineReason)
            $previewOnly = $declineReason -eq [System.Management.Automation.ShouldProcessReason]::WhatIf
            if (-not $definitionReady -and -not $createDefinition -and -not $previewOnly) { continue }

            if ($createDefinition) {
                $null = Invoke-OktaRequest -Method POST -Path '/api/v1/meta/schemas/user/linkedObjects' -Body @{
                    primary = @{
                        name = $primaryName
                        title = $row.PrimaryTitle
                        description = '{0} {1}' -f $row.PrimaryDescription, $connection.SeedMarker
                        type = 'USER'
                    }
                    associated = @{
                        name = $associatedName
                        title = $row.AssociatedTitle
                        description = '{0} {1}' -f $row.AssociatedDescription, $connection.SeedMarker
                        type = 'USER'
                    }
                }
                Write-Verbose "Created linked object definition $primaryName"
            } elseif ($definitionReady) {
                Write-Verbose "Reusing linked object definition $primaryName"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to create linked object '$primaryName': $($_.Exception.Message)"
                ErrorId = 'OktaLinkedObjectNotCreated'
                TargetObject = $primaryName
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        $linked = [System.Collections.Generic.List[string]]::new()

        if (-not $SkipLinks) {
            foreach ($pair in @($row.Links -split ';' | Where-Object { $_ })) {
                $parts = $pair -split '>'
                if ($parts.Count -ne 2) {
                    $message = "Malformed link '$pair'; expected primary>associated. Skipped."
                    Add-TestStepFailure -ErrorList $result.Errors -Message $message
                    continue
                }

                $primaryLogin = '{0}@{1}' -f $parts[0].Trim(), $connection.EmailDomain
                $associatedLogin = '{0}@{1}' -f $parts[1].Trim(), $connection.EmailDomain

                if (-not $userIdByLogin.ContainsKey($primaryLogin) -or
                    -not $userIdByLogin.ContainsKey($associatedLogin)) {
                    $message = "Link '$pair' names a user that does not exist. Skipped."
                    Add-TestStepFailure -ErrorList $result.Errors -Message $message
                    continue
                }

                # The call is made on the ASSOCIATED user and names the PRIMARY relationship,
                # which reads backwards until you see it: you are setting "this user's
                # mentor is X", not "X mentors this user". Getting it the wrong way round
                # produces a link that exists and points the wrong way.
                $linkTarget = "$primaryLogin -> $associatedLogin"
                if (-not $PSCmdlet.ShouldProcess($linkTarget, "Link Okta users with $primaryName")) {
                    continue
                }

                try {
                    $null = Invoke-OktaRequest -Method PUT -Path (
                        "/api/v1/users/$($userIdByLogin[$associatedLogin])/linkedObjects/" +
                        "$primaryName/$($userIdByLogin[$primaryLogin])")
                    $linked.Add($linkTarget)
                    $result.LinksCreated++
                } catch {
                    $errorArgs = @{
                        Message = ("Linked object '$primaryName' exists, but '$linkTarget' could not be linked: " +
                            $_.Exception.Message)
                        ErrorId = 'OktaLinkNotCreated'
                        TargetObject = $linkTarget
                        InnerException = $_.Exception
                    }
                    Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
                }
            }
        }

        if ($definitionReady -or $createDefinition) {
            $definitions.Add([PSCustomObject]@{
                    PSTypeName = 'OktaLinkedObject'
                    Primary = $primaryName
                    Associated = $associatedName
                    Links = $linked.ToArray()
                })
        }
    }

    $result.Definitions = $definitions.ToArray()

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
