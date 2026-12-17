#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    What each REST provider does with a request that was lost on the way. One suite for all of
    them, because the rule is one: a provider that answers differently is the fault to find.
#>

BeforeDiscovery {
    $script:Providers = @(
        @{ Provider = 'Authentik'; Path = '/core/groups/1/'; Gone = @{ IgnoreStatus = 404 } }
        @{ Provider = 'Entra'; Path = '/groups/1'; Gone = @{} }
        @{ Provider = 'Okta'; Path = '/api/v1/groups/1'; Gone = @{ IgnoreStatus = 404 } }
        @{ Provider = 'OneLogin'; Path = 'roles/1'; Gone = @{ IgnoreStatus = 404 } }
        @{ Provider = 'PingOne'; Path = 'groups/1'; Gone = @{ IgnoreError = 'NOT_FOUND' } }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }

    $script:Connections = @{
        Authentik = @{ BaseUrl = 'https://lab.example.com'; AuthorizationHeader = 'Bearer t' }
        Entra = @{ GraphBaseUri = 'https://lab.example.com' }
        Okta = @{ OrgUrl = 'https://lab.example.com'; AuthorizationHeader = 'SSWS t' }
        OneLogin = @{ ApiHost = 'lab.example.com' }
        PingOne = @{ ApiHost = 'lab.example.com'; EnvironmentId = 'env' }
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Answers'
        )
    }
}

Describe 'A request that was lost on the way to <Provider>' -Tag 'Unit', 'Private' -ForEach $script:Providers {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraAccessToken { 'token' }
            Mock Get-OneLoginAccessToken { 'token' }
            Mock Get-PingOneAccessToken { 'token' }
            Mock Start-Sleep { }
            # One answer for each request: a status, 0 for a connection that drops, or 1503 for a
            # 503 that asks for a wait of seven seconds.
            Mock Invoke-TestWebRequest {
                $status = $script:Answers.Dequeue()
                if ($status -eq 200) { return [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Content = '{"id":"1"}' } }
                if ($status -eq 0) { throw 'The connection was closed.' }
                if ($status -eq 1503) {
                    throw (New-TestWebRequestError -Method GET -Uri $Uri -StatusCode 503 -Headers @{ 'Retry-After' = '7' })
                }
                $body = if ($status -eq 404) { '{"code":"NOT_FOUND","message":"gone"}' } else { '' }
                throw (New-TestWebRequestError -Method GET -Uri $Uri -StatusCode $status -Body $body)
            }
        }
        $script:Send = {
            param($Answers, $Arguments)
            $Arguments['Connection'] = $script:Connections[$Provider]
            $Arguments['Path'] = $Path
            $Arguments['WarningAction'] = 'SilentlyContinue'
            InModuleScope TestEnvironment -Parameters @{ Name = "Invoke-${Provider}Request"; Answers = $Answers; Arguments = $Arguments } {
                param($Name, $Answers, $Arguments)
                $script:Answers = [System.Collections.Generic.Queue[int]]::new([int[]]$Answers)
                & $Name @Arguments
            }
        }
    }

    Context 'Error Handling' {

        It 'sends a DELETE again after <Case>, and takes the 404 that answers it as done' -ForEach @(
            @{ Case = 'a dropped connection'; First = 0 }
            @{ Case = 'a server error'; First = 502 }
        ) {
            $arguments = $Gone.Clone()
            $arguments['Method'] = 'DELETE'

            & $script:Send @($First, 404) $arguments | Should-BeNull

            Should-Invoke Invoke-TestWebRequest -ModuleName TestEnvironment -Times 2 -Exactly
        }

        It 'sends a GET again after a dropped connection and returns the answer' {
            (& $script:Send @(0, 200) @{ Method = 'GET' }).id | Should-Be '1'

            Should-Invoke Invoke-TestWebRequest -ModuleName TestEnvironment -Times 2 -Exactly
        }

        It 'sends a POST once after a dropped connection' -Tag 'Safety' {
            { & $script:Send @(0, 200) @{ Method = 'POST'; Body = @{ name = 'x' } } } |
                Should-Throw -ExceptionMessage '*The connection was closed.*'

            Should-Invoke Invoke-TestWebRequest -ModuleName TestEnvironment -Times 1 -Exactly
        }

        It 'sends a POST again after a server error' {
            (& $script:Send @(503, 200) @{ Method = 'POST'; Body = @{ name = 'x' } }).id | Should-Be '1'

            Should-Invoke Invoke-TestWebRequest -ModuleName TestEnvironment -Times 2 -Exactly
        }

        It 'gives up after -MaxRetry attempts' {
            { & $script:Send @(0, 0, 0, 200) @{ Method = 'GET'; MaxRetry = 3 } } |
                Should-Throw -ExceptionMessage '*The connection was closed.*'

            Should-Invoke Invoke-TestWebRequest -ModuleName TestEnvironment -Times 3 -Exactly
        }
    }

    Context 'Core Functionality' {

        It 'waits for the Retry-After of a server error' {
            (& $script:Send @(1503, 200) @{ Method = 'GET' }).id | Should-Be '1'

            Should-Invoke Start-Sleep -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter { $Seconds -eq 7 }
        }
    }
}

Describe 'A OneLogin request that was throttled before a server error' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        # The throttle and the token renewal have counts of their own, so they must not use up the
        # attempts -MaxRetry gives a server error, nor lengthen its first wait.
        It 'still sends a server error again <MaxRetry> times, from the first wait' -ForEach @(
            @{ MaxRetry = 3 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ MaxRetry = $MaxRetry } {
                param($MaxRetry)
                Mock Get-OneLoginAccessToken { 'token' }
                Mock Start-Sleep { }
                $script:Answers = [System.Collections.Generic.Queue[int]]::new([int[]]@(401, 429, 429, 429, 503, 503, 200))
                Mock Invoke-TestWebRequest {
                    $status = $script:Answers.Dequeue()
                    if ($status -eq 200) { return [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Content = '{"id":"1"}' } }
                    throw (New-TestWebRequestError -Method GET -Uri $Uri -StatusCode $status)
                }
                $requestArgs = @{
                    Method = 'GET'
                    Path = 'users/1'
                    MaxRetry = $MaxRetry
                    Connection = @{ ApiHost = 'lab.example.com' }
                    WarningAction = 'SilentlyContinue'
                }

                (Invoke-OneLoginRequest @requestArgs).id | Should-Be '1'

                Should-Invoke Invoke-TestWebRequest -Times 7 -Exactly
                Should-Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 2 }
                Should-Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 4 }
            }
        }
    }
}

Describe 'A 404 that answers an Entra DELETE' -Tag 'Unit', 'Private' {

    Context 'Error Handling' {

        It '<Outcome> for the answers <Answers>' -ForEach @(
            @{ Outcome = 'fails'; Answers = @(404); Arguments = @{}; Fails = $true; Times = 1 }
            @{ Outcome = 'fails'; Answers = @(429, 404); Arguments = @{}; Fails = $true; Times = 2 }
            @{ Outcome = 'fails'; Answers = @(404, 404, 404); Arguments = @{ RetryOnNotFound = $true; MaxRetry = 3 }; Fails = $true; Times = 3 }
            @{ Outcome = 'is done'; Answers = @(0, 404, 404); Arguments = @{ RetryOnNotFound = $true; MaxRetry = 3 }; Fails = $false; Times = 3 }
            @{ Outcome = 'deletes on a later attempt'; Answers = @(0, 404, 200); Arguments = @{ RetryOnNotFound = $true; MaxRetry = 3 }; Fails = $false; Times = 3 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Answers = $Answers; Arguments = $Arguments; Fails = $Fails; Times = $Times } {
                param($Answers, $Arguments, $Fails, $Times)
                Mock Get-EntraAccessToken { 'token' }
                Mock Start-Sleep { }
                $requestArgs = @{
                    Method = 'DELETE'
                    Path = '/groups/1'
                    Connection = @{ GraphBaseUri = 'https://lab.example.com' }
                    WarningAction = 'SilentlyContinue'
                }
                foreach ($key in $Arguments.Keys) { $requestArgs[$key] = $Arguments[$key] }
                $script:Answers = [System.Collections.Generic.Queue[int]]::new([int[]]$Answers)
                Mock Invoke-TestWebRequest {
                    $status = $script:Answers.Dequeue()
                    if ($status -eq 200) { return [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Content = '' } }
                    if ($status -eq 0) { throw 'The connection was closed.' }
                    throw (New-TestWebRequestError -Method DELETE -Uri $Uri -StatusCode $status)
                }
                $call = { Invoke-EntraRequest @requestArgs }

                if ($Fails) {
                    $call | Should-Throw -ExceptionMessage '*HTTP 404*'
                } else {
                    & $call | Should-BeNull
                }
                Should-Invoke Invoke-TestWebRequest -Times $Times -Exactly
            }
        }
    }
}
