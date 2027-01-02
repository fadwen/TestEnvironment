# Okta provider initialisation.
#
# Module-scope constants the provider's functions read. Dot-sourced by the root module after the
# provider's Private and Public folders, which is what makes these available to them.
#
# This file exists because losing it broke something silently. The value below lived in the old
# OktaTestEnvironment root module, and the consolidation copied Private, Public and Data without
# it. Nothing failed at import: New-OktaApp went on running, and the -replace that substitutes
# the seed domain into an app URL simply matched an empty pattern - which inserts the replacement
# between every character rather than erroring - so the app was created with a mangled redirect
# URI. One unit test caught it. The provider convention is here so the next provider has an
# obvious place to put its constants instead of a root module that no longer belongs to it.

# The domain the seed URLs are written against, substituted for the connection's EmailDomain so
# one CSV serves any org.
$script:DefaultSeedDomain = 'oktalab.example.com'

# Which seed step owns each check Test-OktaEnvironment judges, for Repair-TestEnvironment.
# Memberships live on the groups step, which adds every login a group row lists.
$script:OktaRepairStep = @{
    Step = @{
        'Users' = 'Users'
        'User display names' = 'Users'
        'User managers' = 'Users'
        'Groups' = 'Groups'
        'Group memberships' = 'Groups'
        'Applications' = 'Apps'
        'User types' = 'UserTypes'
        'Group rules' = 'GroupRules'
        'Network zones' = 'NetworkZones'
        'Policies' = 'Policies'
        'Trusted origins' = 'TrustedOrigins'
        'Event hooks' = 'EventHooks'
        'Linked objects' = 'LinkedObjects'
        'Linked users' = 'LinkedObjects'
    }
    # A user type put back has an empty schema, and the users on it cannot carry the seed tag until
    # the attributes are there. The step only ever writes the same definitions again.
    Always = @('Schema')
    # The parameters for passwords that a repair passes on to the seed. Those for a vault are not among
    # them, because only the service app step uses them and no check belongs to that step.
    Parameter = @('AccountPassword', 'ExportPasswordFile')
}

# Where an object has the name that the seed gave it, for the types that do not have it in name. The name
# of an app is that of its template.
$script:OktaNamePath = @{
    Groups = 'profile.name'
    Apps = 'label'
}

# What one object of each type is called in the warning that it has a seeded name and not the proof.
# Test-OktaSeededObject proves them, and Test-OktaSeededLinkedObject the linked objects.
$script:OktaProvedTypeLabel = @{
    EventHooks = 'event hook'
    TrustedOrigins = 'trusted origin'
    Policies = 'policy'
    NetworkZones = 'network zone'
    GroupRules = 'group rule'
    UserTypes = 'user type'
    Groups = 'group'
    Apps = 'app'
    LinkedObjects = 'linked object'
}

# What each -Keep type's step deletes, in the order the teardown runs them, for the one question
# it asks. Join-TestTeardownType leaves out the kept types. The keys are the -Keep set, and a
# test holds them to it, so a type added to the teardown cannot be left out of the question.
$script:OktaTeardownType = [ordered]@{
    EventHooks = 'event hooks'
    TrustedOrigins = 'trusted origins'
    Policies = 'sign-on and password policies'
    NetworkZones = 'network zones'
    GroupRules = 'group rules'
    Users = 'users'
    Groups = 'groups'
    Apps = 'lab apps'
    ServiceApp = 'the service app this module signs in with, and its private key'
    LinkedObjects = 'linked object definitions'
    Schema = 'custom profile attributes'
    UserTypes = 'user types'
}

# The connection, $null until Connect-OktaEnvironment sets it. Assigned when the module loads so that a
# function asking whether there is one reads $null, rather than failing under strict mode on
# a variable nothing has set. A disconnect sets it back to $null and never removes it.
$script:OktaConnection = $null
