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
        'Groups' = 'Groups'
        'Group memberships' = 'Groups'
        'Applications' = 'Apps'
    }
    Always = @()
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
