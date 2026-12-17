#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    What a provider's request function does when a caller asked for -ErrorAction SilentlyContinue and
    no try is on the stack. PowerShell then steps over a throw and goes on with the next statement,
    or, from inside a catch, after the whole try.
    In a loop that repeats a request that would be the next attempt, sending a refused credential
    again and again, and after a refused next-page link it would be the request to the other host.

    Pester runs every test inside a try, where a throw is never stepped over. These run in a
    runspace of their own, with the transport and the token functions replaced in its own copy of
    the module, because a mock does not reach it.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $script:Shell = [powershell]::Create()
    $setup = {
        param($ManifestPath)
        Import-Module -Name $ManifestPath
        & (Get-Module -Name TestEnvironment) {
            # The twentieth request succeeds, which ends a loop that would have no other end.
            function script:Invoke-TestWebRequest {
                [CmdletBinding()]
                param($Uri, $Method, $Headers, $Body, $ContentType)
                $null = $Headers, $Body, $ContentType
                $script:Sent.Add([string]$Uri)
                if ($script:Sent.Count -ge 20) {
                    return [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Content = '{}' }
                }
                if ($script:Sent.Count -le $script:Pages.Count) {
                    return [PSCustomObject]@{ StatusCode = 200; Headers = @{ Link = $script:Link }
                        Content = $script:Pages[$script:Sent.Count - 1]
                    }
                }
                # Ended the way the real function ends, which no error preference steps over.
                $PSCmdlet.ThrowTerminatingError((New-TestWebRequestError -Method $Method -Uri $Uri -StatusCode $script:Status -Body $script:Body))
            }
            function script:Send-FreeIPAHttpRequest {
                param($Path)
                $script:Sent.Add([string]$Path)
                if ($script:Sent.Count -ge 20) { return [PSCustomObject]@{ StatusCode = 200; Body = '{}' } }
                [PSCustomObject]@{ StatusCode = $script:Status; Body = 'refused' }
            }
            function script:Connect-FreeIPASession { [PSCustomObject]@{ Success = $script:Renews; Reason = 'denied' } }
            function script:Get-EntraAccessToken { 'token' }
            function script:Get-OneLoginAccessToken { 'token' }
            function script:Get-PingOneAccessToken { 'token' }
            function script:Start-Sleep { }
        }
    }
    $null = $script:Shell.AddScript($setup.ToString()).AddArgument(
        (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')).Invoke()

    $script:Connections = @{
        Authentik = @{ BaseUrl = 'https://lab.example.com'; AuthorizationHeader = 'Bearer t' }
        Entra = @{ GraphBaseUri = 'https://lab.example.com' }
        FreeIPA = @{ BaseUrl = 'https://lab.example.com'; ApiVersion = '2.254' }
        Okta = @{ OrgUrl = 'https://lab.example.com'; AuthorizationHeader = 'SSWS t' }
        OneLogin = @{ ApiHost = 'lab.example.com' }
        PingOne = @{ ApiHost = 'lab.example.com'; EnvironmentId = 'env' }
    }

    # Runs one command as a caller with SilentlyContinue and no try, and gives back what was sent,
    # what was returned.
    $script:Invoke = {
        param($Command, $Arguments, $Status, $Pages, $Link, $Body, $Renews)
        $script:Shell.Commands.Clear()
        $script:Shell.Streams.ClearStreams()
        $run = {
            param($Command, $Arguments, $Status, $Pages, $Link, $Body, $Renews)
            & (Get-Module -Name TestEnvironment) {
                param($Command, $Arguments, $Status, $Pages, $Link, $Body, $Renews)
                $script:Sent = [System.Collections.Generic.List[string]]::new()
                $script:Status = $Status
                $script:Pages = @($Pages)
                $script:Link = $Link
                $script:Body = $Body
                $script:Renews = $Renews
                $returned = @(& $Command @Arguments -ErrorAction SilentlyContinue -WarningAction SilentlyContinue)
                [PSCustomObject]@{ Sent = $script:Sent.ToArray(); Returned = $returned }
            } $Command $Arguments $Status $Pages $Link $Body $Renews
        }
        $null = $script:Shell.AddScript($run.ToString())
        foreach ($value in $Command, $Arguments, $Status, @($Pages), $Link, $Body, $Renews) {
            $null = $script:Shell.AddArgument($value)
        }
        $answer = @($script:Shell.Invoke())
        [PSCustomObject]@{ Answer = $answer }
    }
}

AfterAll {
    $script:Shell.Dispose()
}

Describe 'A failed request under SilentlyContinue' -Tag 'Unit', 'Private' {

    Context 'Error Handling' {

        It '<Provider> sends a request refused with HTTP <Status> <Times> time(s) and returns nothing' -ForEach @(
            @{ Provider = 'Authentik'; Arguments = @{ Method = 'GET'; Path = '/core/users/' }; Status = 403; Times = 1 }
            @{ Provider = 'Authentik'; Arguments = @{ Method = 'GET'; Path = '/core/users/'; MaxRetry = 3 }; Status = 503; Times = 3 }
            @{ Provider = 'Entra'; Arguments = @{ Method = 'GET'; Path = '/users' }; Status = 403; Times = 1 }
            @{ Provider = 'Entra'; Arguments = @{ Method = 'GET'; Path = '/users' }; Status = 401; Times = 2 }
            @{ Provider = 'Okta'; Arguments = @{ Method = 'GET'; Path = '/api/v1/users' }; Status = 403; Times = 1 }
            @{ Provider = 'OneLogin'; Arguments = @{ Method = 'GET'; Path = 'users' }; Status = 403; Times = 1 }
            @{ Provider = 'OneLogin'; Arguments = @{ Method = 'GET'; Path = 'users'; Paginate = $true }; Status = 403; Times = 1 }
            @{ Provider = 'PingOne'; Arguments = @{ Method = 'GET'; Path = 'users' }; Status = 403; Times = 1 }
            @{ Provider = 'FreeIPA'; Arguments = @{ Method = 'user_find' }; Status = 500; Times = 1 }
            @{ Provider = 'FreeIPA'; Arguments = @{ Method = 'user_find' }; Status = 200; Times = 1 }
            @{ Provider = 'FreeIPA'; Arguments = @{ Method = 'user_find' }; Status = 401; Times = 1 }
            @{ Provider = 'FreeIPA'; Arguments = @{ Method = 'user_find' }; Status = 401; Times = 2; Renews = $true }
        ) {
            $callArguments = $Arguments.Clone()
            $callArguments['Connection'] = $script:Connections[$Provider]
            $run = & $script:Invoke "Invoke-${Provider}Request" $callArguments $Status @() $null '{}' ([bool]$Renews)

            $run.Answer | Should-BeCollection -Count 1
            @($run.Answer[0].Sent) | Should-BeCollection -Count $Times
            @($run.Answer[0].Returned | Where-Object { $null -ne $_ }) | Should-BeCollection -Count 0
        }

        It 'OneLogin gives up at once when the rate limit resets too far ahead' {
            $callArguments = @{ Method = 'GET'; Path = 'users'; Connection = $script:Connections['OneLogin'] }
            $null = $script:Shell.Commands.Clear()
            $null = $script:Shell.AddScript({
                    & (Get-Module -Name TestEnvironment) {
                        $script:KeptDetail = ${function:Get-OneLoginErrorDetail}
                        function script:Get-OneLoginErrorDetail {
                            [PSCustomObject]@{ Status = 429; RetryAfterSeconds = 900; Summary = 'throttled' }
                        }
                    }
                }.ToString()).Invoke()
            try {
                $run = & $script:Invoke 'Invoke-OneLoginRequest' $callArguments 429 @() $null '{}' $false
            } finally {
                $script:Shell.Commands.Clear()
                $null = $script:Shell.AddScript({
                        & (Get-Module -Name TestEnvironment) { ${function:script:Get-OneLoginErrorDetail} = $script:KeptDetail }
                    }.ToString()).Invoke()
            }

            $run.Answer | Should-BeCollection -Count 1
            @($run.Answer[0].Sent) | Should-BeCollection -Count 1
        }

        # A listing that stopped at a refused page and handed back what it had read would look
        # complete, and the seed and the teardown decide what exists from it.
        It '<Provider> returns nothing when the second page is refused' -ForEach @(
            @{ Provider = 'PingOne'; Path = 'users'
                Page = '{"_embedded":{"users":[{"id":"1"}]},"_links":{"next":{"href":"https://lab.example.com/v1/environments/env/users?cursor=2"}}}'
            }
            @{ Provider = 'OneLogin'; Path = 'users'
                Page = '[' + ((0..99 | ForEach-Object { '{"id":' + $_ + '}' }) -join ',') + ']'
            }
            @{ Provider = 'Authentik'; Path = '/core/users/'
                Page = '{"pagination":{"next":2},"results":[{"pk":1}]}'
            }
            @{ Provider = 'Entra'; Path = '/users'
                Page = '{"value":[{"id":"1"}],"@odata.nextLink":"https://lab.example.com/users?skiptoken=2"}'
            }
            @{ Provider = 'Okta'; Path = '/api/v1/users'; Page = '[{"id":"1"}]'
                Link = '<https://lab.example.com/api/v1/users?after=1>; rel="next"'
            }
        ) {
            $callArguments = @{ Method = 'GET'; Path = $Path; Paginate = $true; Connection = $script:Connections[$Provider] }
            $run = & $script:Invoke "Invoke-${Provider}Request" $callArguments 403 @($Page) $Link '{}' $false

            $run.Answer | Should-BeCollection -Count 1
            @($run.Answer[0].Sent) | Should-BeCollection -Count 2
            @($run.Answer[0].Returned | Where-Object { $null -ne $_ }) | Should-BeCollection -Count 0
        }

        It '<Provider> does not follow a next-page link to another host' -Tag 'Safety' -ForEach @(
            @{ Provider = 'PingOne'; Path = 'users'
                Page = '{"_embedded":{"users":[{"id":"1"}]},"_links":{"next":{"href":"https://other.example.net/2"}}}'
            }
            @{ Provider = 'Entra'; Path = '/users'
                Page = '{"value":[{"id":"1"}],"@odata.nextLink":"https://other.example.net/2"}'
            }
            @{ Provider = 'Okta'; Path = '/api/v1/users'; Page = '[{"id":"1"}]'
                Link = '<https://other.example.net/2>; rel="next"'
            }
        ) {
            $callArguments = @{ Method = 'GET'; Path = $Path; Paginate = $true; Connection = $script:Connections[$Provider] }
            $run = & $script:Invoke "Invoke-${Provider}Request" $callArguments 403 @($Page) $Link '{}' $false

            $run.Answer | Should-BeCollection -Count 1
            @($run.Answer[0].Sent) | Should-BeCollection -Count 1
            $run.Answer[0].Sent[0] | Should-BeLikeString 'https://lab.example.com/*'
        }

        It 'the wait for an Okta deletion ends when its time is up' {
            $null = $script:Shell.Commands.Clear()
            $null = $script:Shell.AddScript({
                    & (Get-Module -Name TestEnvironment) {
                        function script:Get-OktaConnection { @{ OrgUrl = 'https://lab.example.com'; AuthorizationHeader = 'SSWS t' } }
                    }
                }.ToString()).Invoke()
            $callArguments = @{ Method = 'POST'; Path = '/api/v1/groups'; Body = @{ a = 1 }; MaxWaitSeconds = 5 }
            $body = '{"errorSummary":"The object is in the deletion process"}'
            $run = & $script:Invoke 'Invoke-OktaPendingCleanupRequest' $callArguments 400 @() $null $body $false

            $run.Answer | Should-BeCollection -Count 1
            @($run.Answer[0].Sent) | Should-BeCollection -Count 2
        }

        It 'the Entra device code sign-in stops asking when it is refused' {
            $page = '{"verification_uri":"https://example.com","user_code":"c","device_code":"d","expires_in":900,"interval":5}'
            $run = & $script:Invoke 'New-EntraDeviceCodeToken' @{ TenantId = 'contoso.example.com' } 400 @($page) $null '{"error":"invalid_grant"}' $false

            $run.Answer | Should-BeCollection -Count 1
            @($run.Answer[0].Sent) | Should-BeCollection -Count 2
        }
    }
}
