function New-ADTestEdgeCase {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the awkward directory states that CSV-driven test data cannot express
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('ADTestEdgeCaseResult')]
    param(
        [Parameter()]
        [ValidateSet('All', 'AclDelegation', 'OrphanedSid', 'LegacyEncryption',
            'PasswordExpiry', 'AmbiguousName', 'MoveTarget', 'CommaName',
            'MissingUpn', 'MixedMembership', 'FineGrainedPolicy',
            'GovernanceAttribute')]
        [string[]]$EdgeCase = 'All',

        [switch]$PassThru
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADTestEdgeCase - CorrelationId: $correlationId"

        $domain = Get-ADTestDomain
        $testDataOU = "OU=$($script:ADTestRootName),$($domain.DomainDN)"
        $edgeOU = "OU=$($script:ADTestEdgeCaseOUName),$testDataOU"

        $wanted = { param($name) $EdgeCase -contains 'All' -or $EdgeCase -contains $name }
        $validSet = $MyInvocation.MyCommand.Parameters['EdgeCase'].Attributes |
            Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
        $caseNames = @($validSet.ValidValues | Where-Object { $_ -ne 'All' -and (& $wanted $_) })
        $results = $null

        $created = [System.Collections.Generic.List[object]]::new()
        $edgeErrors = [System.Collections.Generic.List[string]]::new()

        # A failed edge case costs the others nothing: its error is kept, named after the edge case and
        # with the error ID it had, and written once the result has gone.
        $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
        $fail = {
            param([string]$Name, [System.Management.Automation.ErrorRecord]$Cause)
            $message = "${Name}: $($Cause.Exception.Message)"
            $edgeErrors.Add($message)
            $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message, $Cause.Exception),
                    ($Cause.FullyQualifiedErrorId -split ',')[0], $Cause.CategoryInfo.Category, $Name))
        }
    }

    process {
        try {
            Write-TestMessage -Message "Creating Active Directory Test Edge Cases" -Type Header

            # A preview of a domain that has no seed yet has no unit either.
            if (-not $WhatIfPreference -and
                -not (Get-ADOrganizationalUnit -Filter ("DistinguishedName -eq " +
                        "'$testDataOU'") -ErrorAction Stop)) {
                throw "Test OU structure not found at $testDataOU. Run New-ADTestOUStructure first."
            }

            $edgeUnit = Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$edgeOU'" -ErrorAction Stop
            $question = 'Create edge case OU structure'
            if ($null -ne $edgeUnit) { $question = 'Create or refresh the edge cases in it' }
            if (-not $PSCmdlet.ShouldProcess($edgeOU, $question)) {
                if ($WhatIfPreference) {
                    foreach ($name in $caseNames) {
                        # The question is what names the edge case. In a preview the answer is always No.
                        # A run applies each state again to what is there, so the text holds for both.
                        if ($PSCmdlet.ShouldProcess($name, 'Create or refresh edge case')) {
                            Write-Verbose "Creating $name"
                        }
                    }
                }
                $results = [PSCustomObject]@{
                    PSTypeName = 'ADTestEdgeCaseResult'
                    CorrelationId = $correlationId
                    EdgeCaseRoot = $edgeOU
                    Requested = $EdgeCase
                    Created = $created
                    Errors = @()
                }
                Write-TestMessage -Message "Would create or refresh edge cases under $edgeOU" -Type Info
                return
            }

            $ouArgs = @{
                Name = $script:ADTestEdgeCaseOUName
                Path = $testDataOU
                Description = 'Deliberately awkward directory states for script testing'
            }
            $null = New-ADTestEdgeOU @ouArgs

            #region AclDelegation
            if (& $wanted 'AclDelegation') {
                Write-TestMessage -Message "Creating delegated permissions..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'Delegated'
                        Path = $edgeOU
                        Description = 'Objects an edge case group holds explicit rights over'
                    }
                    $delegatedOU = New-ADTestEdgeOU @ouArgs

                    $delegateName = 'EdgeCase Delegated Admins'
                    $delegateSam = 'EdgeCaseDelegatedAdmins'
                    $groupArgs = @{
                        Name = $delegateName
                        SamAccountName = $delegateSam
                        Path = $edgeOU
                        Description = 'Holds delegated rights over OU=Delegated'
                    }
                    New-ADTestEdgeGroup @groupArgs
                    $delegate = Get-ADGroup -Identity $delegateSam -ErrorAction Stop

                    # Something for the delegation to apply to, so a permissions report has
                    # rows to return rather than an empty result that reads as "no rights".
                    foreach ($n in 1..3) {
                        $sam = "EdgeCaseTarget$n"
                        $groupArgs = @{
                            Name = "EdgeCase Target $n"
                            SamAccountName = $sam
                            Path = $delegatedOU
                            Description = "Inherits the delegation applied to OU=Delegated"
                        }
                        New-ADTestEdgeGroup @groupArgs
                    }

                    # GenericAll with All inheritance: the group gets one explicit entry on
                    # the OU and an inherited entry on every object inside it, which is what
                    # real delegation looks like and lets a report distinguish the two.
                    $sid = [System.Security.Principal.SecurityIdentifier]::new($delegate.SID)
                    $acl = Get-Acl -Path "AD:\$delegatedOU" -ErrorAction Stop
                    $rule = [System.DirectoryServices.ActiveDirectoryAccessRule]::new(
                        $sid,
                        [System.DirectoryServices.ActiveDirectoryRights]::GenericAll,
                        [System.Security.AccessControl.AccessControlType]::Allow,
                        [System.DirectoryServices.ActiveDirectorySecurityInheritance]::All)
                    $acl.AddAccessRule($rule)
                    Set-Acl -Path "AD:\$delegatedOU" -AclObject $acl -ErrorAction Stop

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'AclDelegation'
                            Detail = "$delegateName granted GenericAll over $delegatedOU (inherited by 3 objects)"
                        })
                } catch {
                    & $fail 'AclDelegation' $_
                }
            }
            #endregion

            #region OrphanedSid
            if (& $wanted 'OrphanedSid') {
                Write-TestMessage -Message "Planting orphaned SIDs..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'Orphaned'
                        Path = $edgeOU
                        Description = 'Objects carrying access control entries for deleted principals'
                    }
                    $orphanOU = New-ADTestEdgeOU @ouArgs

                    foreach ($n in 1..2) {
                        $sam = "EdgeCaseOrphanHost$n"
                        $groupArgs = @{
                            Name = "EdgeCase Orphan Host $n"
                            SamAccountName = $sam
                            Path = $orphanOU
                            Description = 'Carries an access control entry for a SID that no longer resolves'
                        }
                        New-ADTestEdgeGroup @groupArgs
                    }

                    # A RID far above anything the domain has issued. The SID is well-formed
                    # and belongs to this domain, so it is stored, but it resolves to nothing
                    # - exactly the residue a deleted account leaves in an ACL. Get-Acl hands
                    # such an entry back as a SecurityIdentifier rather than an NTAccount,
                    # which is how cleanup scripts recognise it.
                    $domainSid = (Get-ADDomain -ErrorAction Stop).DomainSID.Value
                    $orphanRid = 90000

                    foreach ($target in @(Get-ADGroup -Filter * -SearchBase $orphanOU -ErrorAction Stop)) {
                        $orphanRid++
                        $orphanSid = [System.Security.Principal.SecurityIdentifier]::new(
                            "$domainSid-$orphanRid")

                        $acl = Get-Acl -Path "AD:\$($target.DistinguishedName)" -ErrorAction Stop
                        $rule = [System.DirectoryServices.ActiveDirectoryAccessRule]::new(
                            $orphanSid,
                            [System.DirectoryServices.ActiveDirectoryRights]::GenericRead,
                            [System.Security.AccessControl.AccessControlType]::Allow)
                        $acl.AddAccessRule($rule)
                        Set-Acl -Path "AD:\$($target.DistinguishedName)" -AclObject $acl -ErrorAction Stop

                        $created.Add([PSCustomObject]@{
                                EdgeCase = 'OrphanedSid'
                                Detail = "$domainSid-$orphanRid planted on $($target.Name)"
                            })
                    }
                } catch {
                    & $fail 'OrphanedSid' $_
                }
            }
            #endregion

            #region LegacyEncryption
            if (& $wanted 'LegacyEncryption') {
                Write-TestMessage -Message "Creating accounts with legacy Kerberos encryption..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'Kerberos'
                        Path = $edgeOU
                        Description = 'Accounts carrying legacy Kerberos encryption settings'
                    }
                    $kerbOU = New-ADTestEdgeOU @ouArgs

                    # The values matter individually.
                    #
                    #   0  no explicit value beyond the default, which is the RC4-only state
                    #      an RC4-to-AES migration looks for
                    #   1  DES-CBC-CRC alone
                    #   2  DES-CBC-MD5 alone
                    #   3  both DES types
                    #   24 AES128+AES256, already remediated - the negative control
                    #
                    # 1 and 2 exist specifically because an AD filter written as
                    # "-band 3" requires BOTH bits and silently passes over an account
                    # offering only one, which is the more common misconfiguration and was a
                    # real defect in the DES remediation script.
                    $kerbAccount = @(
                        @{ Sam = 'EdgeCaseKerbRc4'; Name = 'EdgeCase Kerb RC4 Only'; Enc = 0
                            Desc = 'RC4-only: no explicit encryption types set'
                        }
                        @{ Sam = 'EdgeCaseKerbDesCrc'; Name = 'EdgeCase Kerb DES CRC'; Enc = 1
                            Desc = 'DES-CBC-CRC only: missed by a -band 3 filter'
                        }
                        @{ Sam = 'EdgeCaseKerbDesMd5'; Name = 'EdgeCase Kerb DES MD5'; Enc = 2
                            Desc = 'DES-CBC-MD5 only: missed by a -band 3 filter'
                        }
                        @{ Sam = 'EdgeCaseKerbDesBoth'; Name = 'EdgeCase Kerb DES Both'; Enc = 3
                            Desc = 'Both DES types set'
                        }
                        @{ Sam = 'EdgeCaseKerbAes'; Name = 'EdgeCase Kerb AES'; Enc = 24
                            Desc = 'AES only: negative control, must not be selected for remediation'
                        }
                    )

                    foreach ($account in $kerbAccount) {
                        $userArgs = @{
                            Name = $account.Name
                            SamAccountName = $account.Sam
                            Path = $kerbOU
                            Description = $account.Desc
                        }
                        $null = New-ADTestEdgeUser @userArgs

                        # Written as a literal 0, not cleared. An absent attribute and an
                        # attribute set to 0 are different things to an LDAP filter: the
                        # RC4-to-AES script selects on "-eq 0", which an absent attribute
                        # does not satisfy, so clearing it produced a fixture that script
                        # could never see.
                        $userArgs = @{
                            Identity = $account.Sam
                            Replace = @{ 'msDS-SupportedEncryptionTypes' = $account.Enc }
                            ErrorAction = 'Stop'
                        }
                        Set-ADUser @userArgs

                        $created.Add([PSCustomObject]@{
                                EdgeCase = 'LegacyEncryption'
                                Detail = "$($account.Sam): msDS-SupportedEncryptionTypes = $($account.Enc)"
                            })
                    }

                    # USE_DES_KEY_ONLY, the other half of the DES filter. Set by OR-ing the
                    # bit into the existing userAccountControl rather than assigning it, so
                    # the account's other flags survive.
                    #
                    # 'EdgeCaseKerbDesOnly', not 'EdgeCaseKerbDesKeyOnly': sAMAccountName is
                    # capped at 20 characters for user objects and the longer name failed
                    # with "The name provided is not a properly formed account name", which
                    # does not obviously mean "too long".
                    $desOnlySam = 'EdgeCaseKerbDesOnly'
                    $userArgs = @{
                        Name = 'EdgeCase Kerb DES Key Only'
                        SamAccountName = $desOnlySam
                        Path = $kerbOU
                        Description = 'USE_DES_KEY_ONLY set in userAccountControl'
                    }
                    $null = New-ADTestEdgeUser @userArgs

                    $userArgs = @{
                        Identity = $desOnlySam
                        Properties = 'userAccountControl'
                        ErrorAction = 'Stop'
                    }
                    $current = (Get-ADUser @userArgs).userAccountControl
                    $userArgs = @{
                        Identity = $desOnlySam
                        Replace = @{ userAccountControl = ($current -bor 0x200000) }
                        ErrorAction = 'Stop'
                    }
                    Set-ADUser @userArgs

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'LegacyEncryption'
                            Detail = "${desOnlySam}: USE_DES_KEY_ONLY (0x200000) set in userAccountControl"
                        })
                } catch {
                    & $fail 'LegacyEncryption' $_
                }
            }
            #endregion

            #region PasswordExpiry
            if (& $wanted 'PasswordExpiry') {
                Write-TestMessage -Message "Creating accounts with varied password expiry..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'PasswordPolicy'
                        Path = $edgeOU
                        Description = 'Accounts exercising each password expiry outcome'
                    }
                    $pwOU = New-ADTestEdgeOU @ouArgs

                    # Every account the rest of the module creates has PasswordNeverExpires
                    # set, so a password expiry report only ever reaches one of its branches.
                    #
                    # msDS-UserPasswordExpiryTimeComputed has three distinct outcomes, and
                    # these accounts produce all three (values confirmed against the live
                    # directory, not assumed):
                    #
                    #   expires      a real filetime            -> a date and a day count
                    #   never        Int64.MaxValue             -> reported as never expiring
                    #   mustchange   0, from pwdLastSet = 0     -> also reported as no expiry,
                    #                                             but for a different reason
                    #
                    # Int64.MaxValue comes from PasswordNeverExpires. It is worth being
                    # explicit that it does NOT come from requiring a smart card, which is
                    # the intuitive guess: a smart-card account's password still expires on
                    # the domain schedule. The smartcard account below is therefore not extra
                    # branch coverage - it is kept because it is a real configuration a
                    # report will meet, and because it documents that non-equivalence.
                    $pwExpires = @{
                        Name = 'EdgeCase Password Expires'
                        SamAccountName = 'EdgeCasePwExpires'
                        Path = $pwOU
                        Description = 'Password expires on the domain schedule'
                        Extra = @{ PasswordNeverExpires = $false }
                    }
                    $null = New-ADTestEdgeUser @pwExpires

                    $pwNever = @{
                        Name = 'EdgeCase Password Never Expires'
                        SamAccountName = 'EdgeCasePwNever'
                        Path = $pwOU
                        Description = 'PasswordNeverExpires: reports no expiry'
                        Extra = @{ PasswordNeverExpires = $true }
                    }
                    $null = New-ADTestEdgeUser @pwNever

                    $pwMustChange = @{
                        Name = 'EdgeCase Password Must Change'
                        SamAccountName = 'EdgeCasePwMustChange'
                        Path = $pwOU
                        Description = 'Must change at next logon: expiry computes to 0'
                        Extra = @{ PasswordNeverExpires = $false; ChangePasswordAtLogon = $true }
                    }
                    $null = New-ADTestEdgeUser @pwMustChange

                    $pwSmartcard = @{
                        Name = 'EdgeCase Password Smartcard'
                        SamAccountName = 'EdgeCasePwSmartcard'
                        Path = $pwOU
                        Description = 'Smart card required: password still expires normally'
                        Extra = @{ PasswordNeverExpires = $false; SmartcardLogonRequired = $true }
                    }
                    $null = New-ADTestEdgeUser @pwSmartcard

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'PasswordExpiry'
                            Detail = 'Four accounts covering expires / never / must-change / smart-card'
                        })
                } catch {
                    & $fail 'PasswordExpiry' $_
                }
            }
            #endregion

            #region AmbiguousName
            if (& $wanted 'AmbiguousName') {
                Write-TestMessage -Message "Creating an ambiguous group name..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'Ambiguous'
                        Path = $edgeOU
                        Description = 'Holds the second group sharing an ambiguous display name'
                    }
                    $ambiguousOU = New-ADTestEdgeOU @ouArgs

                    # A common name is unique only within its container, so the same display
                    # name can exist twice in one domain as long as the two live in different
                    # OUs. sAMAccountName is domain-wide unique and so still differs.
                    #
                    # Several scripts resolve a group by Name and implement a branch for
                    # "matched more than one" - a branch nothing in a generated environment
                    # can otherwise reach, because generated names never collide.
                    $ambiguousName = 'EdgeCase Ambiguous Group'

                    foreach ($pair in @(@{ Path = $edgeOU; Sam = 'EdgeCaseAmbiguousA' },
                            @{ Path = $ambiguousOU; Sam = 'EdgeCaseAmbiguousB' })) {
                        $groupArgs = @{
                            Name = $ambiguousName
                            SamAccountName = $pair.Sam
                            Path = $pair.Path
                            Description = "Shares a display name with another group in a different OU"
                        }
                        New-ADTestEdgeGroup @groupArgs
                    }

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'AmbiguousName'
                            Detail = "'$ambiguousName' exists twice (EdgeCaseAmbiguousA, EdgeCaseAmbiguousB)"
                        })
                } catch {
                    & $fail 'AmbiguousName' $_
                }
            }
            #endregion

            #region MoveTarget
            if (& $wanted 'MoveTarget') {
                Write-TestMessage -Message "Creating a move target OU..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'MoveTarget'
                        Path = $edgeOU
                        Description = 'Empty destination for group move and migration scripts'
                    }
                    $moveOU = New-ADTestEdgeOU @ouArgs

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'MoveTarget'
                            Detail = "Empty OU available at $moveOU"
                        })
                } catch {
                    & $fail 'MoveTarget' $_
                }
            }
            #endregion

            #region CommaName
            if (& $wanted 'CommaName') {
                Write-TestMessage -Message "Creating objects whose name contains a comma..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'CommaNames'
                        Path = $edgeOU
                        Description = 'Objects whose common name contains a comma'
                    }
                    $commaOU = New-ADTestEdgeOU @ouArgs

                    # "Surname, Given" is one of the most common naming conventions there is,
                    # and AD stores the resulting CN escaped: CN=Nakamura\, Yuki. Code that
                    # recovers a name with Split(',')[0] returns "Nakamura\", and code that
                    # strips the leading RDN with a regex like ^CN=[^,]+, stops at the escaped
                    # comma and reports a parent container that does not exist. Neither
                    # throws, so both produce confident nonsense.
                    #
                    # A group and a user, because the two parse sites this exercises operate
                    # on different object types.
                    $commaGroupSam = 'EdgeCaseCommaGroup'
                    $groupArgs = @{
                        Name = 'Acme, Inc Contractors'
                        SamAccountName = $commaGroupSam
                        Path = $commaOU
                        Description = 'Common name contains a comma; AD stores it escaped'
                    }
                    New-ADTestEdgeGroup @groupArgs

                    $userArgs = @{
                        Name = 'Nakamura, Yuki'
                        SamAccountName = 'EdgeCaseCommaUser'
                        Path = $commaOU
                        Description = 'Common name in Surname, Given form'
                    }
                    $null = New-ADTestEdgeUser @userArgs

                    $memberArgs = @{
                        Identity = $commaGroupSam
                        Members = 'EdgeCaseCommaUser'
                        ErrorAction = 'Stop'
                    }
                    Add-ADGroupMember @memberArgs

                    # A child group nested INTO the comma-named one. This is the part that
                    # matters: a nesting report names the PARENT, so the escaped comma only
                    # reaches the parsing code when the awkward name is somebody's parent.
                    # A comma-named leaf on its own proves nothing.
                    $commaChildSam = 'EdgeCaseCommaChild'
                    $groupArgs = @{
                        Name = 'EdgeCase Comma Child'
                        SamAccountName = $commaChildSam
                        Path = $commaOU
                        Description = 'Nested into a group whose name contains a comma'
                    }
                    New-ADTestEdgeGroup @groupArgs

                    $memberArgs = @{
                        Identity = $commaGroupSam
                        Members = $commaChildSam
                        ErrorAction = 'Stop'
                    }
                    Add-ADGroupMember @memberArgs

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'CommaName'
                            Detail = "'Acme, Inc Contractors' and 'Nakamura, Yuki' created with escaped commas"
                        })
                } catch {
                    & $fail 'CommaName' $_
                }
            }
            #endregion

            #region MissingUpn
            if (& $wanted 'MissingUpn') {
                Write-TestMessage -Message "Creating an account with no userPrincipalName..." -Type Info

                try {
                    $userArgs = @{
                        Name = 'EdgeCase No UPN'
                        SamAccountName = 'EdgeCaseNoUpn'
                        Path = $edgeOU
                        Description = 'No userPrincipalName: exercises the SamAccountName fallback'
                        NoUserPrincipalName = $true
                    }
                    $null = New-ADTestEdgeUser @userArgs

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'MissingUpn'
                            Detail = 'EdgeCaseNoUpn has no userPrincipalName'
                        })
                } catch {
                    & $fail 'MissingUpn' $_
                }
            }
            #endregion

            #region MixedMembership
            if (& $wanted 'MixedMembership') {
                Write-TestMessage -Message "Creating a group with non-user, non-group members..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'MixedMembership'
                        Path = $edgeOU
                        Description = 'A group whose members are not all users or groups'
                    }
                    $mixedOU = New-ADTestEdgeOU @ouArgs

                    $mixedSam = 'EdgeCaseMixedMembers'
                    $groupArgs = @{
                        Name = 'EdgeCase Mixed Members'
                        SamAccountName = $mixedSam
                        Path = $mixedOU
                        Description = 'Contains a computer and a contact as well as a user'
                    }
                    New-ADTestEdgeGroup @groupArgs

                    if (-not (Get-ADTestEdgeObject -SamAccountName 'EDGECASE-PC01$')) {
                        $computerArgs = @{
                            Name = 'EDGECASE-PC01'
                            SamAccountName = 'EDGECASE-PC01$'
                            Path = $mixedOU
                            Description = 'Group member that is a computer'
                            ErrorAction = 'Stop'
                        }
                        New-ADComputer @computerArgs
                    }

                    # A contact has no sAMAccountName and no SID at all, which is a stronger
                    # test than the computer: code that reaches for either gets nothing back
                    # rather than getting something unexpected.
                    $contactDn = "CN=EdgeCase Contact,$mixedOU"
                    if (-not (Get-ADObject -Filter ("DistinguishedName -eq " +
                                "'$contactDn'") -ErrorAction Stop)) {
                        $objectArgs = @{
                            Name = 'EdgeCase Contact'
                            Type = 'contact'
                            Path = $mixedOU
                            OtherAttributes = @{ mail = "edgecase.contact@$($domain.DNSName)" }
                            ErrorAction = 'Stop'
                        }
                        New-ADObject @objectArgs
                    }

                    $userArgs = @{
                        Name = 'EdgeCase Mixed User'
                        SamAccountName = 'EdgeCaseMixedUser'
                        Path = $mixedOU
                        Description = 'The one member that is an ordinary user'
                    }
                    $null = New-ADTestEdgeUser @userArgs

                    # The computer and the user go in with Add-ADGroupMember. The contact
                    # cannot: Add-ADGroupMember resolves -Members as a security principal and
                    # a contact has no SID, so it fails with "Cannot find an object with
                    # identity" even though the object plainly exists. Writing the member
                    # attribute directly is the way to put a non-principal in a group - and
                    # that asymmetry is itself worth having in the fixture.
                    foreach ($memberDn in @(
                            (Get-ADComputer -Identity 'EDGECASE-PC01' -ErrorAction Stop).DistinguishedName,
                            (Get-ADUser -Identity 'EdgeCaseMixedUser' -ErrorAction Stop).DistinguishedName)) {
                        Add-ADGroupMember -Identity $mixedSam -Members $memberDn -ErrorAction Stop
                    }

                    $mixedGroup = Get-ADGroup -Identity $mixedSam -Properties member -ErrorAction Stop
                    if (@($mixedGroup.member) -notcontains $contactDn) {
                        $memberArgs = @{
                            Identity = $mixedGroup.DistinguishedName
                            Add = @{ member = $contactDn }
                            ErrorAction = 'Stop'
                        }
                        Set-ADObject @memberArgs
                    }

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'MixedMembership'
                            Detail = "'EdgeCase Mixed Members' holds a computer, a contact and a user"
                        })
                } catch {
                    & $fail 'MixedMembership' $_
                }
            }
            #endregion

            #region FineGrainedPolicy
            if (& $wanted 'FineGrainedPolicy') {
                Write-TestMessage -Message "Creating a fine-grained password policy..." -Type Info

                try {
                    # The policy is asked for first. One of this name without the tag is somebody
                    # else's: it governs people's passwords, so it is not applied to anybody, and
                    # it is never tagged, because teardown deletes what carries the tag.
                    $policyName = 'EdgeCase Short Expiry'
                    $seedTag = (Get-ADTestSeedMarker).Tag
                    $lookupArgs = @{
                        Filter = "Name -eq '$policyName'"
                        Properties = 'adminDescription'
                        ErrorAction = 'Stop'
                    }
                    $policy = Get-ADFineGrainedPasswordPolicy @lookupArgs
                    if ($policy -and $policy.adminDescription -ne $seedTag) {
                        $message = ("A password policy named '$policyName' already exists and does not carry " +
                            "$seedTag in adminDescription, so this module cannot prove it created it. Leaving " +
                            'it alone.')
                        throw [System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new($message), 'ADTestPasswordPolicyNotOwned',
                            [System.Management.Automation.ErrorCategory]::ResourceExists, $policyName)
                    }

                    $fgppSubjectSam = 'EdgeCaseFgppSubjects'
                    $groupArgs = @{
                        Name = 'EdgeCase FGPP Subjects'
                        SamAccountName = $fgppSubjectSam
                        Path = $edgeOU
                        Description = 'Members are governed by the edge case password settings object'
                    }
                    New-ADTestEdgeGroup @groupArgs

                    $userArgs = @{
                        Name = 'EdgeCase FGPP User'
                        SamAccountName = 'EdgeCaseFgppUser'
                        Path = $edgeOU
                        Description = 'Password expiry comes from an FGPP, not the domain default'
                        Extra = @{ PasswordNeverExpires = $false }
                    }
                    $null = New-ADTestEdgeUser @userArgs

                    $memberArgs = @{
                        Identity = $fgppSubjectSam
                        Members = 'EdgeCaseFgppUser'
                        ErrorAction = 'Stop'
                    }
                    Add-ADGroupMember @memberArgs

                    # A one-day maximum age against a domain default of several weeks. That
                    # difference is the whole point: an expiry report that reads the computed
                    # attribute reports about a day for this account and the domain default
                    # for everyone else, which is what proves the FGPP is being honoured.
                    #
                    # It also gives the environment its only account expiring imminently, so
                    # a "expiring within the next N days" query returns something. A genuinely
                    # past-due expiry cannot be manufactured: pwdLastSet is set by the
                    # directory and cannot be backdated.
                    if (-not $policy) {
                        $policyArgs = @{
                            Name = $policyName
                            Precedence = 500
                            MaxPasswordAge = '1.00:00:00'
                            MinPasswordAge = '00:00:00'
                            MinPasswordLength = 8
                            PasswordHistoryCount = 1
                            ComplexityEnabled = $true
                            Description = 'Short maximum password age for edge case testing'
                            OtherAttributes = @{ adminDescription = $seedTag }
                            ErrorAction = 'Stop'
                        }
                        New-ADFineGrainedPasswordPolicy @policyArgs
                    }

                    $subjectArgs = @{
                        Identity = $policyName
                        Subjects = $fgppSubjectSam
                        ErrorAction = 'Stop'
                    }
                    Add-ADFineGrainedPasswordPolicySubject @subjectArgs

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'FineGrainedPolicy'
                            Detail = "'$policyName' (1 day max age) applied to $fgppSubjectSam"
                        })
                } catch {
                    & $fail 'FineGrainedPolicy' $_
                }
            }
            #endregion

            #region GovernanceAttribute
            if (& $wanted 'GovernanceAttribute') {
                Write-TestMessage -Message "Populating governance attributes..." -Type Info

                try {
                    $ouArgs = @{
                        Name = 'Governance'
                        Path = $edgeOU
                        Description = 'Groups carrying base-schema attributes a governance export can read'
                    }
                    $govOU = New-ADTestEdgeOU @ouArgs

                    # See the note in .NOTES: extensionAttribute1-15 need the Exchange schema,
                    # so these are the base-schema attributes that come closest in meaning and
                    # were confirmed writable on the group class in this forest.
                    $govGroup = @(
                        @{ Sam = 'EdgeCaseGovPayroll'; Name = 'EdgeCase Gov Payroll'
                            Note = 'SOX in scope; recertified quarterly'
                            Doc = 'https://runbooks.example/groups/payroll'
                            MultiValued = 'Payroll'
                        }
                        @{ Sam = 'EdgeCaseGovSourceCtl'; Name = 'EdgeCase Gov Source Control'
                            Note = 'Export-controlled content'
                            Doc = 'https://runbooks.example/groups/source-control'
                            MultiValued = 'SourceControl'
                        }
                        @{ Sam = 'EdgeCaseGovUnmanaged'; Name = 'EdgeCase Gov Unmanaged'
                            Note = ''; Doc = ''; MultiValued = ''
                        }
                    )

                    foreach ($item in $govGroup) {
                        $groupArgs = @{
                            Name = $item.Name
                            SamAccountName = $item.Sam
                            Path = $govOU
                            Description = 'Carries governance attributes for export testing'
                        }
                        New-ADTestEdgeGroup @groupArgs

                        # The third group is left deliberately blank so an export has both a
                        # populated and an unpopulated row to render.
                        $attribute = @{}
                        if ($item.Note) { $attribute['info'] = $item.Note }
                        if ($item.Doc) { $attribute['wWWHomePage'] = $item.Doc }

                        # extensionName as well, and it is NOT in the recommended map above.
                        # It is multi-valued, and an export that writes an attribute straight
                        # into a CSV cell renders a multi-valued one as the literal string
                        # "Microsoft.ActiveDirectory.Management.ADPropertyValueCollection"
                        # rather than its contents. Kept populated on purpose so that
                        # behaviour stays reproducible by pointing a map at extensionName.
                        if ($item.MultiValued) { $attribute['extensionName'] = $item.MultiValued }

                        if ($attribute.Count -gt 0) {
                            Set-ADGroup -Identity $item.Sam -Replace $attribute -ErrorAction Stop
                        }
                    }

                    $created.Add([PSCustomObject]@{
                            EdgeCase = 'GovernanceAttribute'
                            Detail = ('extensionName / info / wWWHomePage populated on 2 of 3 ' +
                                'groups under OU=Governance')
                        })
                } catch {
                    & $fail 'GovernanceAttribute' $_
                }
            }
            #endregion

            # Every object above gets the seed tag here, which is what teardown requires
            # before it will delete anything. Swept once here rather than threaded through a
            # dozen creation calls across four nested containers - the thirteenth call added
            # later would be the one that got forgotten, and an untagged object is one teardown
            # leaves behind for somebody to find by hand. So what the sweep missed is an error too,
            # and it comes before the result that lists the errors.
            #
            # The password settings object lives in a container of the domain's own and is tagged
            # as it is created. Only what is under the edge case OU is the seed's by its place.
            $sweep = Set-ADTestSeedTag -SearchBase $edgeOU -Confirm:$false
            Write-Verbose "Stamped the seed tag on $($sweep.Stamped) edge case object(s)"
            foreach ($failure in $sweep.Failures) {
                & $fail 'SeedTag' $failure
            }

            $results = [PSCustomObject]@{
                PSTypeName = 'ADTestEdgeCaseResult'
                CorrelationId = $correlationId
                EdgeCaseRoot = $edgeOU
                Requested = $EdgeCase
                Created = $created
                Errors = @($edgeErrors)
            }

            Write-TestMessage -Message "Edge Case Creation Summary" -Type Success
            Write-TestInformation "  Root: $edgeOU" -ForegroundColor Cyan

            foreach ($item in $created) {
                Write-TestInformation "  [$($item.EdgeCase)] $($item.Detail)" -ForegroundColor Green
            }

            if ($edgeErrors.Count -gt 0) {
                Write-TestInformation "  Errors: $($edgeErrors.Count)" -ForegroundColor Red
                $edgeErrors | ForEach-Object { Write-TestInformation "    - $_" -ForegroundColor Red }
            }

            Write-TestInformation ''
            $edgeNote = '  Remove-TestEnvironment removes OU=EdgeCases and everything in it,'
            Write-TestInformation $edgeNote -ForegroundColor Yellow
            Write-TestInformation '  including the access control entries written above.' -ForegroundColor Yellow
        } catch {
            Write-Error "Failed to create edge cases: $($_.Exception.Message)" -ErrorAction Stop
        }
    }

    end {
        # Written here, after the try, so that an error from a command further down the caller's pipeline
        # is not caught there and reported as this step's. A run that creates nothing leaves process early.
        if ($PassThru) {
            $results
        }

        foreach ($record in $passOn) {
            $PSCmdlet.WriteError($record)
        }
        Write-Verbose "Completed New-ADTestEdgeCase - CorrelationId: $correlationId"
    }
}
