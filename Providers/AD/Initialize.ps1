# Active Directory provider initialisation.
#
# Module-scope constants the provider's functions read. Dot-sourced by the root module after the
# provider's Private and Public folders.

# The container every seeded object lives in, prefixed like everything else this module creates.
# Sixty-nine places build a distinguished name from it, so it is a variable rather than a literal
# repeated in each of them - and Connect-ADEnvironment overwrites it when given a -Prefix, which
# is what keeps the tree, the groups and the computers all carrying the same identifier.
$script:ADTestRootName = '{0}TestData' -f $script:TestEnvironmentDefaultPrefix

# The private range the seed's own DNS zones cover. The FreeIPA provider uses 10.213 for the
# same purpose and the two are kept apart, so a hybrid estate can seed both without one
# provider's reverse zone answering for the other's addresses. See Get-ADTestSeedZone.
$script:ADTestSeedSubnet = '10.214'

# The OU under the seed root that holds the edge cases. No group membership rule reaches into it:
# the edge case users are created after the groups step, so a rule such as "every enabled account"
# that took them in would disagree with what the seed did. Resolve-ADTestGroupMember reads it, for
# the seed and the verifier alike, and New-ADTestEdgeCase and Remove-ADEnvironment name the OU by it.
$script:ADTestEdgeCaseOUName = 'EdgeCases'

# The warning of the commands that still take -GlobalVault, so that an existing call binds. SecretStore
# keeps one store for each user, and the vault registry is a file in that user's profile, so a vault
# for every user of a computer does not exist and the switch could never do what it said.
$script:ADTestGlobalVaultWarning = ('-GlobalVault has no effect and will be removed: SecretStore has no ' +
    'vault for all users of a computer. The vault is always that of the current user.')

# Which seed step owns each check Test-ADEnvironment judges, for Repair-TestEnvironment, and the
# step that runs alongside any repair: the OU structure, so a re-created object has a container.
# Memberships live on the groups step, which evaluates every rule. The verifier evaluates the same
# rules against what exists, so the memberships that hang on a missing object pass. Membership names
# the steps after which the groups step has to run as well. Users and ServiceAccounts: the account
# would come back in no group. Devices: no computer is in a group, but a DeviceOwner rule takes the
# members of its group from the owners of the computers, so a computer that is created adds one.
$script:ADRepairStep = @{
    Step = @{
        'Users' = 'Users'
        'User display names' = 'Users'
        'User managers' = 'Users'
        'Service accounts' = 'ServiceAccounts'
        'Service account managers' = 'ServiceAccounts'
        'Service account principal names' = 'ServiceAccounts'
        'Service account delegations' = 'ServiceAccounts'
        'Computers' = 'Devices'
        'Computer owners' = 'Devices'
        'Groups' = 'Groups'
        'Group owners' = 'Groups'
        'Group memberships' = 'Groups'
        'Password policies' = 'PasswordPolicies'
        'Password policy subjects' = 'PasswordPolicies'
        'DNS zones' = 'Dns'
        'DNS records' = 'Dns'
    }
    Always = @('OUStructure')
    Membership = @{
        Step = 'Groups'
        After = @('Users', 'ServiceAccounts', 'Devices')
    }
    # The parameters for passwords that a repair passes on to the seed, because a step it can run uses
    # them.
    Parameter = @('AccountPassword', 'ExportPasswordFile', 'UseSecretStore', 'VaultName', 'VaultPassword')
}

# The connection, $null until Connect-ADEnvironment sets it. Assigned when the module loads so that a
# function asking whether there is one reads $null, rather than failing under strict mode on
# a variable nothing has set. A disconnect sets it back to $null and never removes it.
$script:ADConnection = $null
