# Module-scope constants for the Authentik provider. Dot-sourced after Private/ and Public/,
# and read by the functions there; a contract test proves every $script: variable a provider
# reads is assigned somewhere, because the Okta provider once lost its seed domain in a move
# and the -replace that used it matched an empty pattern rather than failing.

# The domain the seed launch URLs, external hosts and redirect URIs are written against in
# AuthentikApplications.csv. Substituted for the connection's EmailDomain at creation time, so
# one CSV serves any instance.
$script:AuthentikDefaultSeedDomain = 'authentiklab.example.com'

# The sections of Get-AuthentikEnvironmentReport, in the order they are rendered and the order
# the CSV files are written. One list, so the console, CSV and HTML formats cannot drift.
$script:AuthentikReportSections = @(
    'Users', 'Groups', 'Roles', 'Applications', 'Outposts', 'Certificates', 'Flows', 'ScopeMappings',
    'Entitlements', 'Policies', 'NotificationRules', 'Tokens', 'Invitations'
)

# Which seed step owns each check Test-AuthentikEnvironment judges, for Repair-TestEnvironment.
# Memberships live on the users step, which sets a user's groups when it creates or updates them. The
# nesting is written by the step that creates the groups.
$script:AuthentikRepairStep = @{
    Step = @{
        'Users' = 'Users'
        'User names' = 'Users'
        'User managers' = 'Users'
        'Groups' = 'Groups'
        'Group nesting' = 'Groups'
        'Group memberships' = 'Users'
        'Applications' = 'Applications'
    }
    Always = @()
    # The parameters for passwords that a repair passes on to the seed, because a step it can run uses
    # them.
    Parameter = @('AccountPassword')
}

# What each -Keep type's step deletes, in the order the teardown runs them, for the one question
# it asks. Join-TestTeardownType leaves out the kept types. The keys are the -Keep set, and a
# test holds them to it, so a type added to the teardown cannot be left out of the question.
$script:AuthentikTeardownType = [ordered]@{
    Invitations = 'invitations'
    Tokens = 'tokens'
    Bindings = 'policy bindings'
    Policies = 'policies'
    Entitlements = 'application entitlements'
    Outposts = 'outposts'
    Applications = 'applications and their providers'
    ScopeMappings = 'scope mappings'
    Certificates = 'certificates'
    Flows = 'flows and their stages'
    Roles = 'roles'
    Users = 'users'
    Groups = 'groups'
    NotificationRules = 'notification rules and their transports'
}

# The connection, $null until Connect-AuthentikEnvironment sets it. Assigned when the module loads so that a
# function asking whether there is one reads $null, rather than failing under strict mode on
# a variable nothing has set. A disconnect sets it back to $null and never removes it.
$script:AuthentikConnection = $null
