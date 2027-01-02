#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A read that the service refused, in every seed step and in the teardown of the providers that create
    objects by request.
    Entra has a suite of its own beside its steps, because it refuses a listing by its type.

    Each step runs once against an empty service that answers every read, which gives the reads that the step
    makes. Then it runs once for each of them with that one refused, chosen by its position, because a step
    can ask two questions with one name. Two answers are right. A listing of what exists ends the step before
    it writes anything. A read about one object leaves that object out and is named in the errors of the
    result, and a caller without -PassThru, who gets no result, is told by a warning or an error. A step
    that gives a result without a word took the refused read for nothing there. A teardown has one right
    answer: it goes on with what it could read, and names the refusal in its result and to the caller.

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
                    # The teardown of OneLogin reads these from the folder of the person who runs the suite.
                    # One saved secret, or it would not list the apps that the secrets are compared with.
                    function script:Get-OneLoginAppSecretRecord {
                        [PSCustomObject]@{ AppId = '70'; Path = 'the record of app 70' }
                    }
                    function script:Remove-OneLoginAppSecret { $true }
                    # A read is named by what it asks for, with the ids in its path left out, and refused
                    # by its position, as the request functions raise a failure of their own.
                    function script:Get-RequestAnswer {
                        param($Name, $IsRead)
                        if (-not $IsRead) {
                            $script:Written++
                            return
                        }
                        $script:Reads.Add($Name)
                        if ($script:Reads.Count -eq $script:Refused) {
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
                        # It makes an RSA key for each certificate, which would take half of this suite's time.
                        function script:New-FreeIPACertificateRequest { 'a certificate request' }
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

        # Runs a step with one read refused, by its position, or with none for 0, and gives back what it did.
        # Direct is a person at a prompt: no -PassThru and no preference. What such a run says is read from
        # the streams, because -ErrorVariable also holds an error that the step has dealt with.
        function Invoke-StepWithRefusedRead {
            param($Step, [int]$Refused = 0, [switch]$Direct, [hashtable]$Parameter = @{ Confirm = $false })
            $script:Runner.Commands.Clear()
            $script:Runner.Streams.ClearStreams()
            $null = $script:Runner.AddScript({
                    param($Step, $Refused, $IsDirect, $Parameter)
                    & (Get-Module -Name TestEnvironment) {
                        param($Step, $Refused, $IsDirect, $Parameter)
                        $script:Refused = $Refused
                        $script:Written = 0
                        $script:Reads.Clear()
                        $result = $null
                        $how = @{ PassThru = $true }
                        $how['ErrorAction'] = $how['WarningAction'] = 'SilentlyContinue'
                        if ($IsDirect) { $how = @{} }
                        $result = & $Step @Parameter @how
                        # A teardown of most providers keeps the errors of each type with the type.
                        $kept = @(
                            if ($null -ne $result) {
                                $result.Errors
                                $result.PSObject.Properties.Value | Where-Object { $null -ne $_ } |
                                    ForEach-Object { $_.Errors }
                            }
                        )
                        [PSCustomObject]@{
                            Reads = $script:Reads.ToArray()
                            Written = $script:Written
                            HasResult = $null -ne $result
                            Named = $kept -join ' ' -like '*refused the read: HTTP 503*'
                        }
                    } $Step $Refused $IsDirect $Parameter
                }).AddArgument($Step).AddArgument($Refused).AddArgument([bool]$Direct).AddArgument($Parameter)
            $outcome = @($script:Runner.Invoke())[-1]
            $raised = @($script:Runner.Streams.Error | ForEach-Object { "$_" })
            $warned = @($script:Runner.Streams.Warning | ForEach-Object { "$_" })
            $said = ($raised + $warned) -join ' ' -like '*refused the read: HTTP 503*'
            $outcome | Add-Member -NotePropertyMembers @{ Raised = $raised; Said = $said } -PassThru
        }
    }

    AfterAll {
        $script:Runner.Dispose()
    }

    It '<Step> ends before it writes, or names the refused read in its result' -ForEach $Steps {
        $whole = Invoke-StepWithRefusedRead -Step $Step
        $whole.Raised | Should-BeCollection @()
        $whole.HasResult | Should-BeTrue

        $wrong = for ($position = 1; $position -le $whole.Reads.Count; $position++) {
            $outcome = Invoke-StepWithRefusedRead -Step $Step -Refused $position
            $hasEnded = (-not $outcome.HasResult -and $outcome.Written -eq 0 -and
                ($outcome.Raised -join '|') -eq 'The service refused the read: HTTP 503')
            $hasNamed = $outcome.HasResult -and $outcome.Named
            if ($hasNamed) {
                $hasNamed = (Invoke-StepWithRefusedRead -Step $Step -Refused $position -Direct).Said
            }
            if (-not $hasEnded -and -not $hasNamed) {
                "$position $($whole.Reads[$position - 1]), with $($outcome.Written) writes"
            }
        }

        @($wrong) | Should-BeCollection @()
    }

    It 'the teardown of <Provider> goes on past the refused read and names it' {
        $teardown = @{ Step = "Remove-${Provider}Environment"; Parameter = @{ Force = $true } }
        $whole = Invoke-StepWithRefusedRead @teardown
        $whole.Raised | Should-BeCollection @()
        $whole.HasResult | Should-BeTrue
        $whole.Reads.Count | Should-BeGreaterThan 5

        $wrong = for ($position = 1; $position -le $whole.Reads.Count; $position++) {
            $outcome = Invoke-StepWithRefusedRead @teardown -Refused $position
            $said = (Invoke-StepWithRefusedRead @teardown -Refused $position -Direct).Said
            if (-not $outcome.HasResult -or -not $outcome.Named -or -not $said) {
                "$position $($whole.Reads[$position - 1])"
            }
        }

        @($wrong) | Should-BeCollection @()
    }
}
