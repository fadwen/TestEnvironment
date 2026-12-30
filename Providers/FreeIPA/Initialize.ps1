# Module-scope constants for the FreeIPA provider. Dot-sourced after Private/ and Public/, and
# read by the functions there; a contract test proves every $script: variable a provider reads
# is assigned somewhere, because the Okta provider once lost its seed domain in a move and the
# -replace that used it matched an empty pattern rather than failing.

# The domain the seed's host references are written against: the automount keys that point at
# the NFS host and the certificate mapping rule that matches on an email domain. Substituted
# at creation time - for the seed's forward zone where it names a host, for the connected
# realm's domain where it names an email address - so one CSV serves any realm.
$script:FreeIPADefaultSeedDomain = 'ipalab.example.com'

# The seed's own DNS. The forward zone is '<prefix>lab.<realm domain>' and every seeded host
# lives in it, so nothing is ever written into the realm's zone; the reverse zone covers a /16
# of private space nothing real should be using. Both are proved by their SOA contact, which
# is derived from the forward zone's name. See Get-FreeIPASeedZone.
$script:FreeIPASeedZoneLabel = 'lab'
$script:FreeIPASeedSubnet = '10.213'

# The sections of Get-FreeIPAEnvironmentReport, in the order they are rendered and the order
# the CSV files are written. One list, so the console, CSV and HTML formats cannot drift.
$script:FreeIPAReportSections = @(
    'Users', 'Groups', 'Hostgroups', 'Hosts', 'Netgroups', 'HbacRules', 'SudoRules', 'Roles', 'PasswordPolicies',
    'Services', 'ServiceDelegation', 'IdViews', 'IdOverrides', 'OtpTokens', 'AutomemberRules', 'Automount', 'SelinuxUserMaps',
    'CertMapRules', 'CaAcls', 'Certificates', 'DnsZones', 'DnsRecords', 'IdentityProviders'
)

# Which seed step owns each check Test-FreeIPAEnvironment judges, for Repair-TestEnvironment.
# Group memberships live on the users step and host group memberships on the hosts step, which
# is where each is applied. The nesting of either is written by the step that creates it, and so are
# the member managers, apart from the users who manage a group: the groups step runs before there is
# a user, so the users step writes those. There is
# no Membership entry: a group that is gone fails its memberships as well, because the ones that
# are expected come from the data, so the step that fills it again runs with the one that makes it.
$script:FreeIPARepairStep = @{
    Step = @{
        'Users' = 'Users'
        'Staged users' = 'Users'
        'Preserved users' = 'Users'
        'User display names' = 'Users'
        'User managers' = 'Users'
        'Groups' = 'Groups'
        'Group nesting' = 'Groups'
        'Group manager groups' = 'Groups'
        'Group manager users' = 'Users'
        'Group memberships' = 'Users'
        'Hostgroups' = 'Hostgroups'
        'Hostgroup nesting' = 'Hostgroups'
        'Hostgroup managers' = 'Hostgroups'
        'Hosts' = 'Hosts'
        'Hostgroup memberships' = 'Hosts'
        'Host managers' = 'Hosts'
    }
    Always = @()
    # The parameters for passwords that a repair passes on to the seed, because a step it can run uses
    # them.
    Parameter = @('AccountPassword')
}

# What each -Keep type's step deletes, in the order the teardown runs them, for the one question
# it asks. Join-TestTeardownType leaves out the kept types. The keys are the -Keep set, and a
# test holds them to it, so a type added to the teardown cannot be left out of the question.
$script:FreeIPATeardownType = [ordered]@{
    Certificates = 'certificates (revoked, because a CA cannot delete one)'
    CaAcls = 'CA ACLs'
    CertMapRules = 'certificate mapping rules'
    SelinuxUserMaps = 'SELinux user maps'
    Automount = 'automount locations'
    AutomemberRules = 'automember rules'
    OtpTokens = 'OTP tokens'
    IdViews = 'ID views'
    Services = 'services and their delegation rules and targets'
    PasswordPolicies = 'password policies'
    Roles = 'roles, privileges and permissions'
    SudoRules = 'sudo rules, command groups and commands'
    HbacRules = 'HBAC rules, service groups and services'
    Netgroups = 'netgroups'
    Hosts = 'hosts'
    Dns = 'DNS zones and their records'
    Hostgroups = 'host groups'
    Users = 'users, including preserved and staged ones'
    IdentityProviders = 'RADIUS proxies and external identity providers'
    Groups = 'user groups'
}

# The connection, $null until Connect-FreeIPAEnvironment sets it. Assigned when the module loads so that a
# function asking whether there is one reads $null, rather than failing under strict mode on
# a variable nothing has set. A disconnect sets it back to $null and never removes it.
$script:FreeIPAConnection = $null
