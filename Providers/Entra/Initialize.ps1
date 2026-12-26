# Entra provider initialisation.

# What Graph says when a service principal is asked for before the application behind it has
# replicated. It arrives as a 400 or as a 403, about an application created moments earlier, so
# the status cannot tell it from a real refusal and the retry matches the message. The second
# wording is Graph's own, missing word included.
$script:EntraServicePrincipalRaceMatch = ('does not reference a valid application object|' +
    'backing application of the service principal being created must in the local tenant')

# Which seed step owns each check Test-EntraEnvironment judges, for Repair-TestEnvironment, and
# the steps that run alongside any repair: the units first, so a re-created object has a
# container, and containment last, so it lands in one. Memberships live on the groups step,
# which adds every member a group row lists.
$script:EntraRepairStep = @{
    Step = @{
        'Users' = 'Users'
        'User display names' = 'Users'
        'User managers' = 'Users'
        'Guests' = 'GuestUsers'
        'Groups' = 'Groups'
        'Group memberships' = 'Groups'
        'Devices' = 'Devices'
        'Applications' = 'Applications'
        'Directory extensions' = 'DirectoryExtensions'
        'Directory extension values' = 'DirectoryExtensions'
    }
    Always = @('AdministrativeUnits', 'Containment')
    # Seconds before each further look at a check that fails right after a repair. Graph answers a read
    # from any copy of the directory. Measured on a tenant: one missed a value that had just been
    # written, and 30 seconds later it was there.
    LateReadDelay = @(10, 20, 30, 60)
}

# A directory extension whose row says core gets a value on this many users, the first rows of
# EntraUsers.csv. The step that writes the values and the verification both read it.
$script:EntraCoreExtensionUserCount = 9

# The connection, $null until Connect-EntraEnvironment sets it. Assigned when the module loads so that a
# function asking whether there is one reads $null, rather than failing under strict mode on
# a variable nothing has set. A disconnect sets it back to $null and never removes it.
$script:EntraConnection = $null
