#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Teardown is the destructive half of the module, so these tests are about restraint.

    Two of the ordering assertions are regressions from a live run, and neither is inferable
    from the API surface. Entra refuses to delete a group that still holds a licence, and
    refuses to delete a named location that is still marked trusted. Both fail with a 400 that
    reads like a bug in the request.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'BinnedType', 'Calls', 'ConfirmAtRead', 'Verdict'
        )
        $script:EntraDeletedObject.Clear()
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Remove-EntraEnvironment' -Tag 'Unit', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                TenantName = 'Contoso'
                ClientId = '00000000-0000-0000-0000-000000000002'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }

            # Every request the function makes, in order. Nothing reaches a tenant.
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            $script:EntraDeletedObject.Clear()

            Mock Start-Sleep { }

            # Rights are judged in their own suite. Here nothing is judged, so every layer is
            # attempted and the assertions below stay about ordering and restraint.
            Mock Get-EntraTeardownCapability { $null }

            Mock Get-EntraSeededObject {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                switch ($Type) {
                    'Users' { @([PSCustomObject]@{ id = 'u1'; userPrincipalName = 'ENTRALAB-a@contoso.onmicrosoft.com'; displayName = 'ENTRALAB-A' }) }
                    'Groups' {
                        @([PSCustomObject]@{
                                id = 'g1'; displayName = 'ENTRALAB-Licence Power BI'
                                assignedLicenses = @([PSCustomObject]@{ skuId = 'sku-1' })
                            })
                    }
                    'Devices' { @([PSCustomObject]@{ id = 'd1'; displayName = 'ENTRALAB-Device' }) }
                    'Applications' { @([PSCustomObject]@{ id = 'a1'; displayName = 'ENTRALAB-App' }) }
                    'ServicePrincipals' { @([PSCustomObject]@{ id = 'sp1'; displayName = 'ENTRALAB-App' }) }
                    'NamedLocations' { @([PSCustomObject]@{ id = 'l1'; displayName = 'ENTRALAB-Corporate Egress'; isTrusted = $true }) }
                    'ConditionalAccessPolicies' { @([PSCustomObject]@{ id = 'p1'; displayName = 'ENTRALAB-Require MFA' }) }
                    'AdministrativeUnits' { @([PSCustomObject]@{ id = 'au1'; displayName = 'ENTRALAB-Users' }) }
                    default { @() }
                }
            }

            # Confirm records the caller's ConfirmPreference at each request, so a test can pin
            # that one answer clears it for the per-object ShouldProcess calls.
            Mock Invoke-EntraRequest {
                $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body; Confirm = $ConfirmPreference })
                if ($Path -like '/directory/deletedItems/microsoft.graph.*') { return @() }
                return $null
            }

            # The high-volume layers are deleted through $batch now. Recording each batched
            # request into the same ordered list keeps the ordering assertions below meaningful
            # across both paths, which is the property they are actually testing.
            Mock Invoke-EntraBatch {
                @(foreach ($item in $Request) {
                        $script:Calls.Add([PSCustomObject]@{ Method = $item.Method; Path = $item.Url; Body = $item.Body; Confirm = $ConfirmPreference })
                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = $true
                            Status = 204
                            Body = $null
                            Error = $null
                        }
                    })
            }
        }
    }

    Context 'Core Functionality' {

        It 'remembers what it deleted, one by one and in batches, so that a seed does not reuse it' {
            InModuleScope TestEnvironment {
                $null = Remove-EntraEnvironment -Force

                foreach ($id in 'u1', 'g1', 'd1', 'a1', 'l1', 'p1', 'au1') {
                    $script:EntraDeletedObject.ContainsKey($id) | Should-BeTrue -Because "$id was deleted"
                }
                @($script:EntraDeletedObject.Values) | Should-All { $_ -gt [datetime]::UtcNow.AddMinutes(-5) }
            }
        }

        It 'remembers no object that it did not delete, because of <Case>' -ForEach @(
            @{ Case = '-WhatIf'; Refused = $false }
            @{ Case = 'a refusal'; Refused = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Refused = $Refused } {
                param($Refused)
                if ($Refused) {
                    Mock Invoke-EntraRequest -ParameterFilter { $Method -eq 'DELETE' } { throw 'HTTP 403' }
                    Mock Invoke-EntraBatch {
                        foreach ($item in $Request) {
                            [PSCustomObject]@{
                                Reference = $item.Reference; Success = $false; Status = 403; Error = 'HTTP 403'
                            }
                        }
                    }
                }

                $null = Remove-EntraEnvironment -Force -WhatIf:(-not $Refused) -WarningAction SilentlyContinue

                $script:EntraDeletedObject.Count | Should-Be 0
            }
        }

        Context 'Restraint' {

            It 'deletes nothing under -WhatIf' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -WhatIf | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' }).Count | Should-Be 0
                }
            }

            It 'lets -WhatIf beat -Force when both are given' {
                InModuleScope TestEnvironment {
                    # -Force suppresses the prompt; it must not suppress the preview. Somebody
                    # passing both is asking what would happen, not asking to be spared the
                    # question.
                    Remove-EntraEnvironment -WhatIf -Force | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' }).Count | Should-Be 0
                }
            }

            It 'deletes with -Force alone' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' }).Count | Should-BeGreaterThan 0
                }
            }

            It 'deletes only what Get-EntraSeededObject claimed' {
                InModuleScope TestEnvironment {
                    # The function never queries the directory itself. Everything it deletes came
                    # through the ownership check, so a real object cannot reach the delete path.
                    Mock Get-EntraSeededObject { @() }

                    Remove-EntraEnvironment -Force | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' }).Count | Should-Be 0
                }
            }
        }

        Context 'Ordering forced by Entra dependencies' {

            It 'removes a group licence before deleting the group' {
                InModuleScope TestEnvironment {
                    # Regression. Verified live: DELETE on a licensed group fails with
                    # "A group with active licenses assigned cannot be deleted."
                    Remove-EntraEnvironment -Force | Out-Null

                    $licenceCall = $script:Calls.FindIndex({ param($c) $c.Path -like '*/assignLicense' })
                    $groupDelete = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -eq '/groups/g1' })

                    $licenceCall | Should-BeGreaterThanOrEqual 0
                    $groupDelete | Should-BeGreaterThan $licenceCall
                }
            }

            It 'sends the group licence removal as removeLicenses, not as an empty add' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force | Out-Null

                    $call = $script:Calls | Where-Object { $_.Path -like '*/assignLicense' } | Select-Object -First 1
                    @($call.Body.removeLicenses) | Should-BeCollection @('sku-1')
                    @($call.Body.addLicenses).Count | Should-Be 0
                }
            }

            It 'unmarks a trusted named location before deleting it' {
                InModuleScope TestEnvironment {
                    # Regression. Verified live: error 1177, "cannot be deleted because it is
                    # marked as a Trusted location."
                    Remove-EntraEnvironment -Force | Out-Null

                    $patch = $script:Calls.FindIndex({ param($c) $c.Method -eq 'PATCH' -and $c.Path -like '*namedLocations/l1' })
                    $delete = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -like '*namedLocations/l1' })

                    $patch | Should-BeGreaterThanOrEqual 0
                    $delete | Should-BeGreaterThan $patch

                    $script:Calls[$patch].Body.isTrusted | Should-BeFalse
                }
            }

            It 'deletes Conditional Access policies before the named locations they reference' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force | Out-Null

                    $policy = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -like '*conditionalAccess/policies/*' })
                    $location = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -like '*namedLocations/*' })

                    $policy | Should-BeGreaterThanOrEqual 0
                    $location | Should-BeGreaterThan $policy
                }
            }

            It 'deletes service principals before their applications' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force | Out-Null

                    $principal = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -eq '/servicePrincipals/sp1' })
                    $application = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -eq '/applications/a1' })

                    $principal | Should-BeGreaterThanOrEqual 0
                    $application | Should-BeGreaterThan $principal
                }
            }

            It 'deletes groups before users, so membership never dangles' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force | Out-Null

                    $group = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -eq '/groups/g1' })
                    $user = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -eq '/users/u1' })

                    $group | Should-BeGreaterThanOrEqual 0
                    $user | Should-BeGreaterThan $group
                }
            }
        }

        Context 'One question for the whole run' {
            # Every teardown asks once through Confirm-TestTeardown, naming the target. Entra used
            # to ask about each object, and an unattended run without -Force failed on a prompt
            # it could not answer instead of being refused.

            It 'asks once, naming the tenant and the prefix, then deletes without asking again' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $true }
                    $result = Remove-EntraEnvironment -PassThru

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly -ParameterFilter {
                        $Question -like "*'ENTRALAB-'*" -and $Question -like '*Contoso (00000000-0000-0000-0000-000000000001)*' -and
                        $Caption -eq 'Remove Entra test environment'
                    }
                    $deletes = @($script:Calls | Where-Object { $_.Method -eq 'DELETE' })
                    $deletes.Count | Should-BeGreaterThan 0
                    $deletes | Should-All { $_.Confirm -eq 'None' }
                    $result.Cancelled | Should-BeFalse
                }
            }

            It 'deletes nothing when the answer is no, and says it was cancelled' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }
                    Mock Write-TestMessage { }

                    $result = Remove-EntraEnvironment -PassThru

                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' }).Count | Should-Be 0
                    Should-NotInvoke Get-EntraSeededObject
                    $result | Should-HaveType 'EntraTeardownResult'
                    $result.Cancelled | Should-BeTrue
                    $result.RemovedCount | Should-Be 0
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Message -eq 'Teardown cancelled.' }
                }
            }

            It 'writes nothing to the pipeline on a refusal without -PassThru' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }
                    Mock Write-TestMessage { }

                    @(Remove-EntraEnvironment) | Should-BeCollection -Count 0
                }
            }

            It 'does not ask under -Force' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }
                    Remove-EntraEnvironment -Force | Out-Null

                    Should-NotInvoke Confirm-TestTeardown
                    $deletes = @($script:Calls | Where-Object { $_.Method -eq 'DELETE' })
                    $deletes.Count | Should-BeGreaterThan 0
                    $deletes | Should-All { $_.Confirm -eq 'None' }
                }
            }

            It 'asks nothing under -WhatIf, with or without -Force, and deletes nothing' -ForEach @(
                @{ Label = '-WhatIf'; WithForce = $false }
                @{ Label = '-WhatIf -Force'; WithForce = $true }
            ) {
                InModuleScope TestEnvironment -Parameters @{ WithForce = $WithForce } {
                    param($WithForce)
                    Mock Confirm-TestTeardown { $true }
                    $script:ConfirmAtRead = [System.Collections.Generic.List[string]]::new()
                    Mock Get-EntraSeededObject { $script:ConfirmAtRead.Add([string]$ConfirmPreference); @() }

                    Remove-EntraEnvironment -WhatIf -Force:$WithForce | Out-Null

                    Should-NotInvoke Confirm-TestTeardown
                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' }).Count | Should-Be 0
                    # -WhatIf must not be overridden: the preference is left as the session had it.
                    $script:ConfirmAtRead.Count | Should-BeGreaterThan 0
                    $script:ConfirmAtRead | Should-All { $_ -ne 'None' }
                }
            }

            It 'names the recycle bin purge in the question when -PurgeRecycleBin is given' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }
                    Mock Write-TestMessage { }

                    $null = Remove-EntraEnvironment -PurgeRecycleBin

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly -ParameterFilter {
                        $Question -like '*-PurgeRecycleBin*the users, groups, applications and service*' -and
                        $Question -like '*service principals from the recycle bin, which cannot be undone*' -and
                        $Question -like '*administrative units, named locations and policies stay in theirs*'
                    }
                }
            }

            It 'names what cannot be restored, the kept layers and the service app in the question' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }
                    Mock Write-TestMessage { }

                    $null = Remove-EntraEnvironment -Keep Users, Groups -RemoveServiceApp

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly -ParameterFilter {
                        $Question -like '*except the kept layers (Groups, Users)*' -and
                        $Question -like '*service principals and administrative units go to the recycle bin*' -and
                        $Question -like '*locations and Conditional Access policies to one of their own*' -and
                        $Question -like '*; devices, authentication strengths and custom role def*restored*' -and
                        $Question -like '*-RemoveServiceApp*New-TestServiceApp*'
                    }
                }
            }

            It 'does not name kept layers or the service app when neither is asked for' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }
                    Mock Write-TestMessage { }

                    $null = Remove-EntraEnvironment

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly -ParameterFilter {
                        $Question -notlike '*kept layers*' -and $Question -notlike '*-RemoveServiceApp*'
                    }
                }
            }
        }

        Context 'The service app' {

            It 'names the bootstrap that works on <Platform> once the credential is gone' -ForEach @(
                @{ Platform = 'Windows'; Expected = '*run New-TestServiceApp to bootstrap again.' }
                @{ Platform = 'Linux'
                    Expected = '*run New-TestServiceApp to bootstrap again. Add -UseSecretStore*'
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Platform = $Platform; Expected = $Expected } {
                    param($Platform, $Expected)
                    $runtime = [PSCustomObject]@{ Platform = $Platform }
                    Mock Get-TestRuntime { $runtime }
                    Mock Invoke-EntraRequest {
                        [PSCustomObject]@{
                            id = 'sa1'; appId = 'client-1'; displayName = 'ENTRALAB-ServiceApp'
                            tags = @('EntraEnvironmentServiceApp')
                        }
                    } -ParameterFilter { $Method -eq 'GET' -and $Path -eq '/applications' }

                    $runArgs = @{
                        Force = $true; RemoveServiceApp = $true
                        WarningAction = 'SilentlyContinue'; WarningVariable = 'teardownWarning'
                    }
                    $null = Remove-EntraEnvironment @runArgs

                    @($teardownWarning | Where-Object { "$_" -like $Expected }) | Should-BeCollection -Count 1
                }
            }
        }

        Context 'Keep' {

            It 'leaves a kept layer entirely alone' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force -Keep Users | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like '/users/*' }).Count | Should-Be 0
                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like '/groups/*' }).Count | Should-BeGreaterThan 0
                }
            }

            It 'still removes group licences when groups are kept but licences are not' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force -Keep Groups | Out-Null

                    @($script:Calls | Where-Object { $_.Path -like '*/assignLicense' }).Count | Should-BeGreaterThan 0
                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -eq '/groups/g1' }).Count | Should-Be 0
                }
            }
        }

        Context 'Recycle bin' {

            It 'does not touch the recycle bin unless asked' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force | Out-Null

                    @($script:Calls | Where-Object { $_.Path -like '*deletedItems*' }).Count | Should-Be 0
                }
            }

            It 'reads every type that can be purged, and not the administrative units' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force -PurgeRecycleBin | Out-Null

                    $read = @($script:Calls | Where-Object { $_.Method -eq 'GET' -and $_.Path -like '*deletedItems*' })
                    @($read.Path) | Should-BeCollection -IgnoreOrder @(
                        '/directory/deletedItems/microsoft.graph.user',
                        '/directory/deletedItems/microsoft.graph.group',
                        '/directory/deletedItems/microsoft.graph.application',
                        '/directory/deletedItems/microsoft.graph.servicePrincipal')
                }
            }

            It 'purges only its own objects of the type <GraphType> out of the bin' -ForEach @(
                @{ GraphType = 'group' }
                @{ GraphType = 'application' }
                @{ GraphType = 'servicePrincipal' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ GraphType = $GraphType } {
                    param($GraphType)
                    $script:BinnedType = $GraphType
                    # The bin holds whatever the tenant has deleted recently, including things
                    # somebody may still want to restore.
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        if ($Path -eq "/directory/deletedItems/microsoft.graph.$script:BinnedType") {
                            return @(
                                [PSCustomObject]@{ id = 'binned-ours'; displayName = 'ENTRALAB-Department Finance' }
                                [PSCustomObject]@{ id = 'binned-theirs'; displayName = 'Marketing' }
                            )
                        }
                        if ($Path -like '/directory/deletedItems/microsoft.graph.*') { return @() }
                        return $null
                    }

                    Remove-EntraEnvironment -Force -PurgeRecycleBin | Out-Null

                    $purges = @($script:Calls | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like '/directory/deletedItems/*' })
                    @($purges.Path) | Should-BeCollection @('/directory/deletedItems/binned-ours')
                }
            }

            It 'purges a soft-deleted B2B guest, which neither of the other two markers reaches' {
                # A guest carries a real display name like every other seeded person, and its UPN is
                # on the tenant's initial onmicrosoft.com domain rather than on the seed domain - so
                # with a custom -UpnSuffix the name clause and the suffix clause both miss it, and it
                # would sit in the bin for thirty days with its name still reserved.
                InModuleScope TestEnvironment {
                    $script:EntraConnection.UpnSuffix = 'contoso.com'

                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        if ($Path -eq '/directory/deletedItems/microsoft.graph.user') {
                            return @(
                                [PSCustomObject]@{
                                    id = 'binned-guest'; displayName = 'Rafael Ortiz'
                                    userPrincipalName = 'abc123ENTRALAB-gmember_example.com#EXT#@contoso.onmicrosoft.com'
                                }
                                [PSCustomObject]@{
                                    id = 'binned-real-guest'; displayName = 'Someone Real'
                                    userPrincipalName = 'def456someone_partner.com#EXT#@contoso.onmicrosoft.com'
                                }
                            )
                        }
                        if ($Path -like '/directory/deletedItems/microsoft.graph.*') { return @() }
                        return $null
                    }

                    Remove-EntraEnvironment -Force -PurgeRecycleBin | Out-Null

                    $purges = @($script:Calls | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like '/directory/deletedItems/*' })
                    @($purges.Path) | Should-ContainCollection @('/directory/deletedItems/binned-guest')

                    # And a genuine partner guest is still left alone, because the widened clause
                    # still requires the seed prefix inside the UPN.
                    @($purges | Where-Object { $_.Path -like '*binned-real-guest*' }).Count | Should-Be 0
                }
            }
        }

        Context 'Rights are judged before anything is prompted for' {
            # From a live run: a person confirmed the deletion of seven service principals one by
            # one and watched each refused with a 403. The judgement runs first now, and a layer
            # the identity cannot delete never reaches ShouldProcess.

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:Verdict = @{}
                    foreach ($layer in 'ConditionalAccessPolicies', 'AuthenticationStrengths', 'RoleEligibilities', 'DirectoryRoles',
                        'NamedLocations', 'Licenses', 'Applications', 'Devices', 'Groups', 'Users', 'AdministrativeUnits') {
                        $script:Verdict[$layer] = [PSCustomObject]@{ Allowed = $true; Reason = 'permission' }
                    }
                    Mock Get-EntraTeardownCapability {
                        [PSCustomObject]@{ Known = $true; IdentityKind = 'Application'; IdentityObjectId = 'sp-me'; Permissions = @(); DirectoryRoles = @(); Layers = $script:Verdict; ApplicationsOwnedOnly = $false }
                    }
                }
            }

            It 'skips a layer the identity cannot remove, without prompting, and records why' {
                InModuleScope TestEnvironment {
                    $script:Verdict['ConditionalAccessPolicies'] = [PSCustomObject]@{ Allowed = $false; Reason = 'the token carries none of Policy.ReadWrite.ConditionalAccess' }

                    $result = Remove-EntraEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke Invoke-EntraRequest -ParameterFilter { $Method -eq 'DELETE' -and $Path -like '/identity/conditionalAccess/policies/*' }
                    $entry = @($result.Skipped |
                            Where-Object -Property Type -EQ -Value 'ConditionalAccessPolicies')
                    $entry.Count | Should-Be 1
                    $entry[0].Detail | Should-MatchString 'Policy.ReadWrite.ConditionalAccess'
                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like '/users/*' }).Count | Should-Be 1
                }
            }

            It 'attempts the layer anyway under -SkipPermissionCheck' {
                InModuleScope TestEnvironment {
                    $script:Verdict['ConditionalAccessPolicies'] = [PSCustomObject]@{ Allowed = $false; Reason = 'no' }

                    Remove-EntraEnvironment -Force -SkipPermissionCheck -WarningAction SilentlyContinue | Out-Null

                    Should-NotInvoke Get-EntraTeardownCapability
                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Path -eq '/identity/conditionalAccess/policies/p1' }
                }
            }

            It 'attempts everything when the rights could not be judged' {
                InModuleScope TestEnvironment {
                    Mock Get-EntraTeardownCapability { throw 'Graph is unreachable' }

                    Remove-EntraEnvironment -Force -WarningAction SilentlyContinue | Out-Null

                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Path -eq '/identity/conditionalAccess/policies/p1' }
                }
            }

            It 'under an OwnedBy grant, deletes only the applications it owns and sets the rest aside unprompted' {
                InModuleScope TestEnvironment {
                    Mock Get-EntraTeardownCapability {
                        [PSCustomObject]@{ Known = $true; IdentityKind = 'Application'; IdentityObjectId = 'sp-me'; Permissions = @('Application.ReadWrite.OwnedBy'); DirectoryRoles = @(); Layers = $script:Verdict; ApplicationsOwnedOnly = $true }
                    }
                    Mock Get-EntraSeededObject {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        switch ($Type) {
                            'Applications' { @([PSCustomObject]@{ id = 'a-mine'; displayName = 'ENTRALAB-Mine' }, [PSCustomObject]@{ id = 'a-theirs'; displayName = 'ENTRALAB-Theirs' }) }
                            'ServicePrincipals' { @([PSCustomObject]@{ id = 'sp-theirs'; displayName = 'ENTRALAB-Theirs' }) }
                            default { @() }
                        }
                    }
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($Path -eq '/applications/a-mine/owners') { return @([PSCustomObject]@{ id = 'sp-me' }) }
                        if ($Path -like '*/owners') { return @([PSCustomObject]@{ id = 'someone-else' }) }
                        return $null
                    }

                    $result = Remove-EntraEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Path -eq '/applications/a-mine' }
                    Should-NotInvoke Invoke-EntraRequest -ParameterFilter { $Method -eq 'DELETE' -and $Path -eq '/applications/a-theirs' }
                    Should-NotInvoke Invoke-EntraRequest -ParameterFilter { $Method -eq 'DELETE' -and $Path -eq '/servicePrincipals/sp-theirs' }
                    @($result.Skipped | Where-Object { $_.Outcome -eq 'Skipped' -and $_.Detail -like '*does not own it*' }).Count | Should-Be 2
                    $result.RemovedCount | Should-Be 1
                }
            }
        }

        Context 'Reporting' {

            It 'reports what it removed' {
                InModuleScope TestEnvironment {
                    $result = Remove-EntraEnvironment -Force -PassThru

                    $result.RemovedCount | Should-BeGreaterThan 0
                    $result.Prefix | Should-Be 'ENTRALAB-'
                    $result.TenantName | Should-Be 'Contoso'
                }
            }

            It 'deletes the administrative units last, after their contents' {
                InModuleScope TestEnvironment {
                    # A unit is a container rather than a parent - deleting it leaves every member
                    # in place - so removing it first would discard the authoritative record of
                    # what to delete and leave teardown guessing from names alone.
                    Remove-EntraEnvironment -Force | Out-Null

                    $unit = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -like '*administrativeUnits/*' })
                    $user = $script:Calls.FindIndex({ param($c) $c.Method -eq 'DELETE' -and $c.Path -eq '/users/u1' })

                    $unit | Should-BeGreaterThanOrEqual 0
                    $unit | Should-BeGreaterThan $user
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'Role eligibilities' {

            It 'keeps the role definitions when the eligibilities cannot be enumerated' {
                # The stranding case. An eligibility is identifiable only by the role definition it
                # points at, so deleting the definitions while the read is failing loses them for
                # good - there is no name or tag to find them by afterwards.
                InModuleScope TestEnvironment {
                    Mock Get-EntraSeededObject {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        Write-Error 'Could not read the role eligibility schedules' -ErrorAction Stop
                    } -ParameterFilter { $Type -eq 'RoleEligibilities' }

                    Mock Get-EntraSeededObject {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ id = 'role-1'; displayName = 'ENTRALAB-Lab Group Reader' })
                    } -ParameterFilter { $Type -eq 'DirectoryRoles' }

                    Remove-EntraEnvironment -Force -WarningAction SilentlyContinue | Out-Null

                    @($script:Calls | Where-Object {
                            $_.Method -eq 'DELETE' -and $_.Path -like '*roleDefinitions*'
                        }).Count | Should-Be 0
                }
            }
        }

        Context 'A step that cannot read does not stop the rest' {
            # From a live run: a delegated token without Policy.Read.All was refused the
            # authentication strengths with a 403, the exception escaped the whole function after
            # the Conditional Access policies were already gone, and the tenant was left half torn
            # down with nothing saying what had stopped.

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-EntraSeededObject {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        if ($Type -eq 'AuthenticationStrengths') {
                            throw 'Graph GET v1.0/identity/conditionalAccess/authenticationStrength/policies failed with HTTP 403: accessDenied'
                        }
                        switch ($Type) {
                            'Users' { @([PSCustomObject]@{ id = 'u1'; userPrincipalName = 'ENTRALAB-a@contoso.onmicrosoft.com'; displayName = 'ENTRALAB-A' }) }
                            'Groups' { @([PSCustomObject]@{ id = 'g1'; displayName = 'ENTRALAB-G'; assignedLicenses = @() }) }
                            'NamedLocations' { @([PSCustomObject]@{ id = 'l1'; displayName = 'ENTRALAB-Corporate Egress'; isTrusted = $false }) }
                            'AdministrativeUnits' { @([PSCustomObject]@{ id = 'au1'; displayName = 'ENTRALAB-Users' }) }
                            default { @() }
                        }
                    }
                }
            }

            It 'carries on to every later step' {
                InModuleScope TestEnvironment {
                    Remove-EntraEnvironment -Force -WarningAction SilentlyContinue | Out-Null

                    $paths = @($script:Calls | Where-Object -Property Method -EQ -Value 'DELETE' |
                            ForEach-Object { $_.Path })
                    $paths | Should-ContainCollection @('/identity/conditionalAccess/namedLocations/l1')
                    $paths | Should-ContainCollection @('/groups/g1')
                    $paths | Should-ContainCollection @('/users/u1')
                    $paths | Should-ContainCollection @('/directory/administrativeUnits/au1')
                }
            }

            It 'reports the step that could not read as a failure of its own' {
                InModuleScope TestEnvironment {
                    $result = Remove-EntraEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    $entry = @($result.Skipped | Where-Object -Property Type -EQ -Value 'AuthenticationStrengths')
                    $entry.Count | Should-Be 1
                    $entry[0].Outcome | Should-Be 'Failed'
                    $entry[0].Detail | Should-MatchString 'HTTP 403'
                    $result.SkippedCount | Should-Be 1
                    $result.RemovedCount | Should-Be 4
                }
            }

            It 'still refuses to delete role definitions when the eligibilities cannot be read' {
                # The one enumeration that keeps its own rule: "could not tell" about eligibilities
                # must keep the definitions, not merely skip the eligibility step.
                InModuleScope TestEnvironment {
                    Mock Get-EntraSeededObject {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        if ($Type -eq 'RoleEligibilities') { throw 'AadPremiumLicenseRequired' }
                        if ($Type -eq 'DirectoryRoles') { return @([PSCustomObject]@{ id = 'r1'; displayName = 'ENTRALAB-Role' }) }
                        @()
                    }

                    Remove-EntraEnvironment -Force -WarningAction SilentlyContinue | Out-Null

                    Should-NotInvoke Invoke-EntraRequest -ParameterFilter { $Method -eq 'DELETE' -and $Path -like '/roleManagement/directory/roleDefinitions/*' }
                }
            }
        }

        Context 'Reporting' {

            It 'records a failure as skipped rather than dropping it' {
                InModuleScope TestEnvironment {
                    # The failure is reported per batched request rather than thrown, so the
                    # surviving deletes in the same chunk still happen.
                    Mock Invoke-EntraBatch {
                        @(foreach ($item in $Request) {
                                $failed = $item.Url -eq '/users/u1'
                                [PSCustomObject]@{
                                    PSTypeName = 'EntraBatchResult'
                                    Reference = $item.Reference
                                    Success = -not $failed
                                    Status = $(if ($failed) { 400 } else { 204 })
                                    Body = $null
                                    Error = $(if ($failed) { 'Entra said no' } else { $null })
                                }
                            })
                    }

                    $result = Remove-EntraEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    $result.SkippedCount | Should-Be 1
                    $result.Skipped[0].Outcome | Should-Be 'Failed'
                    $result.Skipped[0].Detail | Should-MatchString 'Entra said no'
                }
            }
        }
    }
}
