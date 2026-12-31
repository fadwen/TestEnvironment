# Entra provider initialisation.

# What Graph says to a caller about an application that the same caller has just created, when the copy
# of the directory that answers does not know the owner yet. It is a 403 and follows the sentence of
# every denied request, so only its own sentence is matched. A write that an application's owner may
# make retries on it alone.
$script:EntraOwnerRaceMatch = 'Request principal is not the owner'

# What Graph says when a service principal is asked for before the application behind it has
# replicated. It arrives as a 400 or as a 403, about an application created moments earlier, so
# the status cannot tell it from a real refusal and the retry matches the message. The second
# wording is Graph's own, missing word included. The third is the one above.
$script:EntraServicePrincipalRaceMatch = ('does not reference a valid application object|' +
    'backing application of the service principal being created must in the local tenant|' +
    $script:EntraOwnerRaceMatch)

# Which seed step owns each check Test-EntraEnvironment judges, for Repair-TestEnvironment, and
# the steps that run alongside any repair: the units first, so a re-created object has a
# container, and containment last, so it lands in one. Memberships live on the groups step,
# which adds every member a group row lists. Those of the guests live on the guest step, which adds
# each guest to the groups its own row names, also to a group that the groups step has just put back.
$script:EntraRepairStep = @{
    Step = @{
        'Users' = 'Users'
        'User display names' = 'Users'
        'User managers' = 'Users'
        'Guests' = 'GuestUsers'
        'Groups' = 'Groups'
        'Group memberships' = 'Groups'
        'Guest memberships' = 'GuestUsers'
        'Devices' = 'Devices'
        'Applications' = 'Applications'
        'Directory extensions' = 'DirectoryExtensions'
        'Directory extension values' = 'DirectoryExtensions'
    }
    Always = @('AdministrativeUnits', 'Containment')
    # Seconds before each further look at a check that fails right after a repair or a seed. Graph answers a read
    # from any copy of the directory. Measured on a tenant: one missed a value that had just been
    # written, and 30 seconds later it was there. Verify/Invoke-LiveCycle.ps1 uses the same pauses after a
    # teardown, for objects that are gone and still listed. Measured on a tenant: 75 deleted users were
    # listed right after it, and 10 seconds later none.
    LateReadDelay = @(10, 20, 30, 60)
    # The checks that -SkipMembership leaves out. They are the costly ones, so a further look reads them
    # only when one of them still fails, or the check that MembershipOf names for it.
    MembershipCheck = @('Group memberships', 'Guest memberships')
    # A membership check that judges only the objects another check has found. When that one is behind,
    # the memberships are read with it, or those of a guest who appears late would never be judged.
    MembershipOf = @{ 'Guest memberships' = 'Guests' }
    # The errors of the seed steps after which a check cannot pass, whatever time does: what it looks for
    # was not written. The step that wrote the error can be another than the one that owns the check: a
    # user who was not created also has no manager, no membership and no value. Any other error, such as
    # one about a tag or an administrative unit, says nothing about the check. Nor does one about a lookup
    # that failed, or about a UPN held by a user that is not listed yet: the object, or its membership, can
    # be there from before. The same holds for a member of a group, or a group of a guest, that the step did
    # not find: it read a listing that can be behind, and one that was not created is settled by the error of
    # its own step. An error that is not here only costs the wait.
    SettledBy = & {
        $noUser = @('EntraUserNotCreated')
        $noGroup = @(
            'EntraGroupNotCreated'
            'EntraGroupKindNotSupported'
            'EntraGroupRuleMissing'
            'EntraGroupRuleNotScoped'
        )
        $noValue = @('EntraExtensionNotAvailable', 'EntraExtensionValuesNotWritten')
        @{
            'Users' = $noUser
            'User managers' = $noUser + 'EntraUserManagerNotSet'
            'Guests' = @('EntraGuestNotCreated')
            'Groups' = $noGroup
            'Group memberships' = $noUser + $noGroup + 'EntraGroupMembershipNotAdded'
            # A guest that was not created is in no check but the count of the guests.
            'Guest memberships' = $noGroup + 'EntraGuestMembershipNotAdded'
            'Applications' = @('EntraApplicationNotCreated')
            'Directory extensions' = @('EntraExtensionNotCreated', 'EntraExtensionNotKept')
            'Directory extension values' = $noUser + $noGroup + $noValue
        }
    }
}

# A directory extension whose row says core gets a value on this many users, the first rows of
# EntraUsers.csv. The step that writes the values and the verification both read it.
$script:EntraCoreExtensionUserCount = 9

# The connection, $null until Connect-EntraEnvironment sets it. Assigned when the module loads so that a
# function asking whether there is one reads $null, rather than failing under strict mode on
# a variable nothing has set. A disconnect sets it back to $null and never removes it.
$script:EntraConnection = $null

# The objects that a teardown of this session has deleted, by id, with the time. For some seconds after a
# deletion every read can still answer as if the object were there, and a seed then reuses it.
$script:EntraDeletedObject = [System.Collections.Generic.Dictionary[string, datetime]]::new(
    [System.StringComparer]::OrdinalIgnoreCase)
