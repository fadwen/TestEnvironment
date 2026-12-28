#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A read that the service refused, in every seed step of the providers that create objects by request.
    Entra has a suite of its own beside its steps, because it refuses a listing by its type.

    Each step runs once against an empty service that answers every read, which gives the reads that the step
    makes. Then it runs once for each of them with that one refused. Two answers are right. A listing of what
    exists ends the step before it writes anything. A read about one object leaves that object out and is
    named in the errors of the result. A step that gives a result without a word took the refused read for
    nothing there.

    The caller passes -ErrorAction SilentlyContinue and has no try, where PowerShell steps over a throw and
    goes on with the next statement. Pester runs every test inside a try, where that cannot show, so the
    steps run in a runspace. A mock does not reach it, so the one function that reaches the service is
    replaced in its own copy of the module. The runspace is shared by the tests of a provider, because the
    import is most of the time, and every run sets the state it reads.
#>

BeforeDiscovery {
    $providersPath = $PSScriptRoot
    foreach ($level in 1..3) { $providersPath = Split-Path -Path $providersPath -Parent }
    $providersPath = Join-Path -Path $providersPath -ChildPath 'Providers'
    $script:ProviderCases = foreach ($provider in 'Authentik', 'FreeIPA', 'Okta', 'OneLogin', 'PingOne') {
        $folder = Join-Path -Path (Join-Path -Path $providersPath -ChildPath $provider) -ChildPath 'Public'
        $steps = @(Get-ChildItem -LiteralPath $folder -File |
                Where-Object { $_.Name -like "New-$provider*.ps1" } |
                ForEach-Object { $_.BaseName } |
                Where-Object { $_ -notin "New-${provider}Environment", "New-${provider}ServiceApp" })
        @{
            Provider = $provider
            Steps = @($steps | ForEach-Object { @{ Step = $_ } })
        }
    }
}

Describe 'A read that <Provider> refused' -Tag 'Unit', 'Safety' -ForEach $script:ProviderCases {
    BeforeAll {
        $moduleRoot = $PSScriptRoot
        foreach ($level in 1..3) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }

        $script:Runner = [powershell]::Create()
        $null = $script:Runner.AddScript({
                param($Manifest, $Provider)
                Import-Module -Name $Manifest
                & (Get-Module -Name TestEnvironment) {
                    param($Provider)
                    $connection = @{
                        Prefix = if ($Provider -eq 'Okta') { 'ZZ-TEST' } else { 'ZZ-TEST-' }
                        Domain = 'example.test'
                        EmailDomain = 'example.test'
                        SeedMarker = 'ZZ-TEST-seed'
                        AuthType = 'Token'
                        BaseUrl = 'https://service.example.test'
                        OrgUrl = 'https://service.example.test'
                        Subdomain = 'example'
                        EnvironmentId = 'environment-1'
                        Realm = 'EXAMPLE.TEST'
                        ApiVersion = '2.254'
                    }
                    Set-Variable -Name "${Provider}Connection" -Scope Script -Value $connection
                    $script:Reads = [System.Collections.Generic.List[string]]::new()

                    function script:Start-Sleep { }
                    # A read is named by what it asks for, with the ids in its path left out, and refused
                    # the first time, as the request functions raise a failure of their own.
                    function script:Get-RequestAnswer {
                        param($Name, $IsRead)
                        if (-not $IsRead) {
                            $script:Written++
                            return
                        }
                        if ($script:Reads.Contains($Name)) { return }
                        $script:Reads.Add($Name)
                        if ($Name -eq $script:Refused) {
                            throw 'The service refused the read: HTTP 503'
                            return
                        }
                    }
                    $request = {
                        param($Method, $Path, $Query)
                        $name = $Path -replace 'new-\d+', '{id}'
                        if ($Query) {
                            $keys = @($Query.Keys | Where-Object { $_ -ne 'filter' } | Sort-Object)
                            $name += @($keys | ForEach-Object { "&$_=$($Query[$_])" }) -join ''
                        }
                        Get-RequestAnswer -Name $name -IsRead ($Method -eq 'GET')
                        if ($Method -ne 'GET') {
                            [PSCustomObject]@{ id = "new-$script:Written"; pk = "new-$script:Written" }
                        }
                    }
                    if ($Provider -eq 'FreeIPA') {
                        $request = {
                            param($Method)
                            $isRead = $Method -match '_(find|show|is_enabled)$'
                            Get-RequestAnswer -Name $Method -IsRead $isRead
                            if ($Method -eq 'dns_is_enabled') { [PSCustomObject]@{ result = $true } }
                        }
                    }
                    Set-Item -Path "function:script:Invoke-${Provider}Request" -Value $request
                    # Its workers would import the module again, without the function above.
                    function script:Invoke-TestParallel {
                        param($InputObject)
                        $script:Written += @($InputObject).Count
                    }
                } $Provider
            }).AddArgument((Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')).AddArgument($Provider)
        $null = $script:Runner.Invoke()
        if ($script:Runner.Streams.Error.Count -gt 0) { throw $script:Runner.Streams.Error[0] }

        # Runs a step with one read refused, or with none, and gives back what it did.
        function Invoke-StepWithRefusedRead {
            param($Step, $Refused)
            $script:Runner.Commands.Clear()
            $script:Runner.Streams.ClearStreams()
            $null = $script:Runner.AddScript({
                    param($Step, $Refused)
                    & (Get-Module -Name TestEnvironment) {
                        param($Step, $Refused)
                        $script:Refused = $Refused
                        $script:Written = 0
                        $script:Reads.Clear()
                        $result = $null
                        $quiet = @{ ErrorAction = 'SilentlyContinue'; WarningAction = 'SilentlyContinue' }
                        $result = & $Step -PassThru -Confirm:$false @quiet
                        [PSCustomObject]@{
                            Reads = $script:Reads.ToArray()
                            Written = $script:Written
                            HasResult = $null -ne $result
                            Named = @($result.Errors) -join ' ' -like '*refused the read: HTTP 503*'
                        }
                    } $Step $Refused
                }).AddArgument($Step).AddArgument($Refused)
            $outcome = @($script:Runner.Invoke())[-1]
            $raised = @($script:Runner.Streams.Error | ForEach-Object { "$_" })
            $outcome | Add-Member -NotePropertyName Raised -NotePropertyValue $raised -PassThru
        }
    }

    AfterAll {
        $script:Runner.Dispose()
    }

    It '<Step> ends before it writes, or names the refused read in its result' -ForEach $Steps {
        $whole = Invoke-StepWithRefusedRead -Step $Step
        $whole.Raised | Should-BeCollection @()
        $whole.HasResult | Should-BeTrue

        $wrong = foreach ($read in $whole.Reads) {
            $outcome = Invoke-StepWithRefusedRead -Step $Step -Refused $read
            $hasEnded = (-not $outcome.HasResult -and $outcome.Written -eq 0 -and
                ($outcome.Raised -join '|') -eq 'The service refused the read: HTTP 503')
            $hasNamed = $outcome.HasResult -and $outcome.Named
            if (-not $hasEnded -and -not $hasNamed) { "$read, with $($outcome.Written) writes" }
        }

        @($wrong) | Should-BeCollection @()
    }
}
