function Get-OktaSeededApp {
    <#
    .SYNOPSIS
        Finds the app integrations this module created, apart from the service app

    .DESCRIPTION
        Two markers are required, the same belt-and-braces rule the groups use: the label starts
        with the prefix, AND a second marker confirms the app was created here. Requiring both
        matters more for apps than anywhere else, because the tenant this was developed against
        already held apps named after real things (Google Workspace, a Postman client, an AD
        agent). A label-prefix match alone is the kind of rule that eventually deletes one.

        Test-OktaSeededObject holds the proof, so that a seed step that finds the label of an app taken
        asks the same question. What follows is why it accepts what it does.

        The second marker is not uniform, and finding that out cost a bug. Okta ACCEPTS a
        profile object on any app and then silently discards it for every sign-on mode except
        OPENID_CONNECT - the POST succeeds, the response omits it, and a follow-up PUT does not
        help either. Verified against a live tenant. A teardown keyed on the profile alone
        therefore found one app out of eight and quietly left the rest behind.

        So two second markers are accepted, either of which is enough:

        - profile.labSeedTag equal to the prefix. Reliable for OIDC apps only.
        - A URL pointing at the seed email domain. Every seeded app targets that domain, it
          survives on every app type, and it is the same fallback the users use.

        The URL lives in a different place per type: settings.app.url for bookmark and SWA
        apps, settings.oauthClient.redirect_uris for OIDC ones.

        The service app is excluded by default and returned separately, so teardown can remove
        the lab apps while keeping the credential it authenticates with. The two are told apart
        by the delimiter: lab apps are "PREFIX-Label", the service app is "PREFIX Something".

    .PARAMETER Prefix
        The label prefix and seed tag to match

    .PARAMETER EmailDomain
        The seed domain the app URLs point at

    .PARAMETER IncludeServiceApp
        Return the service app as well as the lab apps

    .PARAMETER WarnUnproven
        Writes a warning for each lab app that has the prefix in its label and not the proof, saying that
        it is left alone. The teardown, the report and the verifier ask for it. No seed step calls this
        function: New-OktaApp refuses an unproved app of a label it is about to create by itself.

    .INPUTS
        None.

    .OUTPUTS
        Array of Okta app objects

    .EXAMPLE
        Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com'

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prefix,

        [Parameter(Mandatory = $true)]
        [string]$EmailDomain,

        [Parameter()]
        [switch]$IncludeServiceApp,

        [Parameter()]
        [switch]$WarnUnproven
    )

    $apps = @(Invoke-OktaRequest -Method GET -Path '/api/v1/apps' -Query @{ q = $Prefix; limit = 200 } -Paginate)

    $proofArgs = @{ Type = 'Apps'; Connection = @{ Prefix = $Prefix; EmailDomain = $EmailDomain } }
    return @(foreach ($app in $apps) {
            if ($null -eq $app) { continue }
            # The service app carries neither marker: it predates them, and its OIDC profile is
            # not set. It is identified by its label alone, which is safe because the prefix is
            # followed by a space rather than being an open-ended pattern.
            $label = [string](Get-OktaObjectProperty -InputObject $app -Path 'label')
            if ($label.StartsWith("$Prefix ", [StringComparison]::OrdinalIgnoreCase)) {
                if ($IncludeServiceApp) { $app }
                continue
            }
            if (Test-OktaSeededObject -InputObject $app @proofArgs) {
                $app
            } elseif ($WarnUnproven -and (Test-OktaSeedName -Name $label @proofArgs)) {
                Write-OktaUnprovedWarning -Type Apps -Name $label
            }
        })
}
