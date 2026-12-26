#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Batching is what makes AD parity practical, and it fails in ways a single request cannot.

    The three that matter are all pinned below. A batch returns 200 even when every request
    inside it failed, so a caller checking only the outer result sees success while nothing was
    created. Responses come back in arbitrary order, so correlating by position rather than by
    id silently attributes results to the wrong objects. And a throttled or lagging individual
    request has to be retried on its own, not by resending the whole chunk, or the nineteen
    that succeeded alongside it are created twice.

    The 404 case is a regression: without it, placing 305 users into an administrative unit
    landed 72 and reported the other 233 as failures.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'FirstAnswer', 'Pass', 'Requests', 'SentBatches', 'TestCalls', 'TestConnection',
            'TestMayHaveRun', 'TestMessage', 'TestStatus'
        )
    }
}


Describe 'Invoke-EntraBatch' -Tag 'Unit' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                ClientId = '00000000-0000-0000-0000-000000000002'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }
            $script:SentBatches = [System.Collections.Generic.List[object]]::new()
            Mock Start-Sleep { }
        }
    }

    Context 'Core Functionality' {

        Context 'Chunking' {

            It 'sends nothing at all for an empty request list' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest { throw 'should not be called' }

                    $result = @(Invoke-EntraBatch -Request @() -Connection $script:TestConnection)
                    $result.Count | Should-Be 0
                    Should-NotInvoke Invoke-EntraRequest
                }
            }

            It 'sends one batch for twenty requests' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:SentBatches.Add($Body.requests)
                        [PSCustomObject]@{ responses = @($Body.requests | ForEach-Object {
                                    [PSCustomObject]@{ id = $_.id; status = 201; body = [PSCustomObject]@{ id = 'x' } } })
                        }
                    }

                    $requests = 1..20 | ForEach-Object { [PSCustomObject]@{ Reference = "r$_"; Method = 'POST'; Url = '/users'; Body = @{} } }
                    $result = @(Invoke-EntraBatch -Request $requests -Connection $script:TestConnection)

                    $script:SentBatches.Count | Should-Be 1
                    $result.Count | Should-Be 20
                }
            }

            It 'splits twenty-one requests into two batches, because Graph refuses more than twenty' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:SentBatches.Add($Body.requests)
                        [PSCustomObject]@{ responses = @($Body.requests | ForEach-Object {
                                    [PSCustomObject]@{ id = $_.id; status = 201; body = [PSCustomObject]@{ id = 'x' } } })
                        }
                    }

                    $requests = 1..21 | ForEach-Object { [PSCustomObject]@{ Reference = "r$_"; Method = 'POST'; Url = '/users'; Body = @{} } }
                    $result = @(Invoke-EntraBatch -Request $requests -Connection $script:TestConnection)

                    $script:SentBatches.Count | Should-Be 2
                    @($script:SentBatches[0]).Count | Should-Be 20
                    @($script:SentBatches[1]).Count | Should-Be 1
                    $result.Count | Should-Be 21
                }
            }

            It 'attaches a Content-Type header to any request carrying a body' {
                InModuleScope TestEnvironment {
                    # Without it Graph rejects the inner request rather than the batch, so the
                    # failure reads like a bad payload.
                    Mock Invoke-EntraRequest {
                        $script:SentBatches.Add($Body.requests)
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 201; body = $null }) }
                    }

                    Invoke-EntraBatch -Connection $script:TestConnection -Request @(
                        [PSCustomObject]@{ Reference = 'r1'; Method = 'POST'; Url = '/users'; Body = @{ a = 1 } }) | Out-Null

                    @($script:SentBatches[0])[0].headers['Content-Type'] | Should-Be 'application/json'
                }
            }
        }

        Context 'Correlation' {

            It 'matches responses to requests by id, not by position' {
                InModuleScope TestEnvironment {
                    # Graph returns responses in arbitrary order. Correlating by position would
                    # silently attribute each result to the wrong object.
                    Mock Invoke-EntraRequest {
                        [PSCustomObject]@{ responses = @(
                                [PSCustomObject]@{ id = '2'; status = 201; body = [PSCustomObject]@{ id = 'third' } }
                                [PSCustomObject]@{ id = '0'; status = 201; body = [PSCustomObject]@{ id = 'first' } }
                                [PSCustomObject]@{ id = '1'; status = 201; body = [PSCustomObject]@{ id = 'second' } }
                            )
                        }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -Request @(
                            [PSCustomObject]@{ Reference = 'alpha'; Method = 'POST'; Url = '/users' }
                            [PSCustomObject]@{ Reference = 'beta'; Method = 'POST'; Url = '/users' }
                            [PSCustomObject]@{ Reference = 'gamma'; Method = 'POST'; Url = '/users' }
                        ))

                    ($result | Where-Object -Property Reference -EQ -Value 'alpha').Body.id | Should-Be 'first'
                    ($result | Where-Object -Property Reference -EQ -Value 'beta').Body.id | Should-Be 'second'
                    ($result | Where-Object -Property Reference -EQ -Value 'gamma').Body.id | Should-Be 'third'
                }
            }

            It 'returns exactly one result per request sent' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        [PSCustomObject]@{ responses = @($Body.requests | ForEach-Object {
                                    [PSCustomObject]@{ id = $_.id; status = 400; body = [PSCustomObject]@{ error = [PSCustomObject]@{ code = 'Bad'; message = 'no' } } } })
                        }
                    }

                    $requests = 1..5 | ForEach-Object { [PSCustomObject]@{ Reference = "r$_"; Method = 'POST'; Url = '/users' } }
                    $result = @(Invoke-EntraBatch -Request $requests -Connection $script:TestConnection)

                    # Failures are reported, never dropped, so a caller counting results always
                    # gets one per request.
                    $result.Count | Should-Be 5
                    @($result | Where-Object { -not $_.Success }).Count | Should-Be 5
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'Per-response status' {

            It 'reports a failure inside an otherwise successful batch' {
                InModuleScope TestEnvironment {
                    # The outer call returns 200 even when a request inside it failed, so a caller
                    # checking only the outer result sees success while nothing was created.
                    Mock Invoke-EntraRequest {
                        [PSCustomObject]@{ responses = @(
                                [PSCustomObject]@{ id = '0'; status = 201; body = [PSCustomObject]@{ id = 'ok' } }
                                [PSCustomObject]@{ id = '1'; status = 400; body = [PSCustomObject]@{ error = [PSCustomObject]@{ code = 'Request_BadRequest'; message = 'Already exists' } } }
                            )
                        }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -Request @(
                            [PSCustomObject]@{ Reference = 'good'; Method = 'POST'; Url = '/users' }
                            [PSCustomObject]@{ Reference = 'bad'; Method = 'POST'; Url = '/users' }
                        ))

                    ($result | Where-Object -Property Reference -EQ -Value 'good').Success | Should-BeTrue
                    ($result | Where-Object -Property Reference -EQ -Value 'bad').Success | Should-BeFalse
                    ($result | Where-Object -Property Reference -EQ -Value 'bad').Error | Should-MatchString 'Request_BadRequest.*Already exists'
                }
            }
        }

        Context 'Retry' {

            It 'retries only the throttled request, not the whole chunk' {
                InModuleScope TestEnvironment {
                    # Resending the chunk would create the requests that already succeeded a
                    # second time.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $script:SentBatches.Add($Body.requests)
                        if ($script:Pass -eq 1) {
                            return [PSCustomObject]@{ responses = @(
                                    [PSCustomObject]@{ id = '0'; status = 201; body = [PSCustomObject]@{ id = 'ok' } }
                                    [PSCustomObject]@{ id = '1'; status = 429; body = $null }
                                )
                            }
                        }
                        return [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 201; body = [PSCustomObject]@{ id = 'later' } }) }
                    }

                    $result = @(Invoke-EntraBatch -WarningAction SilentlyContinue -Connection $script:TestConnection -Request @(
                            [PSCustomObject]@{ Reference = 'first'; Method = 'POST'; Url = '/users' }
                            [PSCustomObject]@{ Reference = 'throttled'; Method = 'POST'; Url = '/users' }
                        ))

                    # The second batch carried only the throttled request.
                    @($script:SentBatches[1]).Count | Should-Be 1
                    $result.Count | Should-Be 2
                    @($result | Where-Object -Property Success).Count | Should-Be 2
                }
            }

            It 'waits for the longest Retry-After the throttled requests of a pass asked for' {
                InModuleScope TestEnvironment {
                    # Without it the passes wait 2, 4, 8 and 16 seconds whatever Graph asked for,
                    # and spend themselves before Graph takes the requests again.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -eq 1) {
                            return [PSCustomObject]@{ responses = @(
                                    [PSCustomObject]@{ id = '0'; status = 429; body = $null; headers = [PSCustomObject]@{ 'Retry-After' = '9' } }
                                    [PSCustomObject]@{ id = '1'; status = 429; body = $null; headers = [PSCustomObject]@{ 'retry-after' = '23' } }
                                )
                            }
                        }
                        return [PSCustomObject]@{ responses = @(
                                [PSCustomObject]@{ id = '0'; status = 201; body = [PSCustomObject]@{ id = 'a' } }
                                [PSCustomObject]@{ id = '1'; status = 201; body = [PSCustomObject]@{ id = 'b' } }
                            )
                        }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request @(
                            [PSCustomObject]@{ Reference = 'one'; Method = 'POST'; Url = '/users' }
                            [PSCustomObject]@{ Reference = 'two'; Method = 'POST'; Url = '/users' }
                        ))

                    @($result | Where-Object -Property Success) | Should-BeCollection -Count 2
                    Should-Invoke Start-Sleep -ModuleName TestEnvironment -Times 1 -Exactly
                    Should-Invoke Start-Sleep -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter { $Seconds -eq 23 }
                }
            }

            It 'waits the doubling pass delay when a throttled request asked for less or nothing' {
                InModuleScope TestEnvironment {
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -eq 1) {
                            return [PSCustomObject]@{ responses = @(
                                    [PSCustomObject]@{ id = '0'; status = 429; body = $null; headers = [PSCustomObject]@{ 'Retry-After' = '1' } }
                                    [PSCustomObject]@{ id = '1'; status = 503; body = $null }
                                )
                            }
                        }
                        return [PSCustomObject]@{ responses = @(
                                [PSCustomObject]@{ id = '0'; status = 201; body = [PSCustomObject]@{ id = 'a' } }
                                [PSCustomObject]@{ id = '1'; status = 201; body = [PSCustomObject]@{ id = 'b' } }
                            )
                        }
                    }

                    $null = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request @(
                            [PSCustomObject]@{ Reference = 'one'; Method = 'PATCH'; Url = '/users/1' }
                            [PSCustomObject]@{ Reference = 'two'; Method = 'PATCH'; Url = '/users/2' }
                        ))

                    Should-Invoke Start-Sleep -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter { $Seconds -eq 2 }
                }
            }

            It 'does not retry a 404 unless asked to' {
                InModuleScope TestEnvironment {
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 404; body = $null }) }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = 'DELETE'; Url = '/users/1' }))

                    $script:Pass | Should-Be 1
                    $result[0].Success | Should-BeFalse
                }
            }

            It 'retries a 404 when told to, because a reference can outrun replication' {
                InModuleScope TestEnvironment {
                    # The regression: placing 305 users into an administrative unit landed 72 and
                    # reported the other 233 as failures, because the reference named objects the
                    # handling replica had not seen yet.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -lt 3) {
                            return [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 404; body = $null }) }
                        }
                        return [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 204; body = $null }) }
                    }

                    $result = @(Invoke-EntraBatch -WarningAction SilentlyContinue -Connection $script:TestConnection -RetryOnNotFound -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = 'POST'; Url = '/directory/administrativeUnits/x/members/$ref' }))

                    $script:Pass | Should-Be 3
                    $result[0].Success | Should-BeTrue
                }
            }

            It 'retries a 400 whose message matches the text the caller named' {
                InModuleScope TestEnvironment {
                    # A just-created directory extension answers 400 until it has replicated, and
                    # the message is the only thing that tells it from a real bad request.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -eq 1) {
                            $graphError = [PSCustomObject]@{
                                code = 'Request_BadRequest'
                                message = 'The following extension properties are not available: ext_a.'
                            }
                            $errorBody = [PSCustomObject]@{ error = $graphError }
                            $failed = [PSCustomObject]@{ id = '0'; status = 400; body = $errorBody }
                            return [PSCustomObject]@{ responses = @($failed) }
                        }
                        $done = [PSCustomObject]@{ id = '0'; status = 204; body = $null }
                        return [PSCustomObject]@{ responses = @($done) }
                    }

                    $batchArgs = @{
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = 'extension properties are not available'
                        Request = @([PSCustomObject]@{ Reference = 'r1'; Method = 'PATCH'; Url = '/users/1' })
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = @(Invoke-EntraBatch @batchArgs)

                    $script:Pass | Should-Be 2
                    $result.Count | Should-Be 1
                    $result[0].Success | Should-BeTrue
                }
            }

            It 'does not retry that 400 when no text was named' {
                InModuleScope TestEnvironment {
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $graphError = [PSCustomObject]@{
                            code = 'Request_BadRequest'
                            message = 'The following extension properties are not available: ext_a.'
                        }
                        $errorBody = [PSCustomObject]@{ error = $graphError }
                        $failed = [PSCustomObject]@{ id = '0'; status = 400; body = $errorBody }
                        [PSCustomObject]@{ responses = @($failed) }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = 'PATCH'; Url = '/users/1' }))

                    $script:Pass | Should-Be 1
                    $result.Count | Should-Be 1
                    $result[0].Success | Should-BeFalse
                    $result[0].Error | Should-MatchString 'extension properties are not available'
                }
            }

            It 'does not retry a 400 whose message is not the text the caller named' {
                InModuleScope TestEnvironment {
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $graphError = [PSCustomObject]@{
                            code = 'Request_BadRequest'
                            message = 'Invalid value specified.'
                        }
                        $errorBody = [PSCustomObject]@{ error = $graphError }
                        $failed = [PSCustomObject]@{ id = '0'; status = 400; body = $errorBody }
                        [PSCustomObject]@{ responses = @($failed) }
                    }

                    $batchArgs = @{
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = 'extension properties are not available'
                        Request = @([PSCustomObject]@{ Reference = 'r1'; Method = 'PATCH'; Url = '/users/1' })
                    }
                    $result = @(Invoke-EntraBatch @batchArgs)

                    $script:Pass | Should-Be 1
                    $result.Count | Should-Be 1
                    $result[0].Success | Should-BeFalse
                }
            }

            It 'retries a 403 whose message is the text the caller named' {
                InModuleScope TestEnvironment {
                    # A sub-request is judged as a single request is, so a 403 that the caller's
                    # text describes is retried in a later batch as a 400 is.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -eq 1) {
                            $graphError = [PSCustomObject]@{
                                code = 'Forbidden'
                                message = ('backing application of the service principal being created ' +
                                    'must in the local tenant')
                            }
                            $errorBody = [PSCustomObject]@{ error = $graphError }
                            $failed = [PSCustomObject]@{ id = '0'; status = 403; body = $errorBody }
                            return [PSCustomObject]@{ responses = @($failed) }
                        }
                        $done = [PSCustomObject]@{ id = '0'; status = 201; body = [PSCustomObject]@{ id = 'sp1' } }
                        return [PSCustomObject]@{ responses = @($done) }
                    }

                    $batchArgs = @{
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = $script:EntraServicePrincipalRaceMatch
                        Request = @([PSCustomObject]@{ Reference = 'r1'; Method = 'POST'; Url = '/servicePrincipals' })
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = @(Invoke-EntraBatch @batchArgs)

                    $script:Pass | Should-Be 2
                    $result.Count | Should-Be 1
                    $result[0].Success | Should-BeTrue
                }
            }

            It 'does not retry a 403 whose message is not the text the caller named' {
                InModuleScope TestEnvironment {
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $graphError = [PSCustomObject]@{
                            code = 'Authorization_RequestDenied'
                            message = 'Insufficient privileges to complete the operation.'
                        }
                        $errorBody = [PSCustomObject]@{ error = $graphError }
                        $failed = [PSCustomObject]@{ id = '0'; status = 403; body = $errorBody }
                        [PSCustomObject]@{ responses = @($failed) }
                    }

                    $batchArgs = @{
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = $script:EntraServicePrincipalRaceMatch
                        Request = @([PSCustomObject]@{ Reference = 'r1'; Method = 'POST'; Url = '/servicePrincipals' })
                    }
                    $result = @(Invoke-EntraBatch @batchArgs)

                    $script:Pass | Should-Be 1
                    $result.Count | Should-Be 1
                    $result[0].Success | Should-BeFalse
                    $result[0].Status | Should-Be 403
                }
            }

            It 'does not retry a success whose body happens to carry the named text' {
                InModuleScope TestEnvironment {
                    # The text is looked for in an error only: a 2xx has no error text to match.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $okBody = [PSCustomObject]@{ description = 'extension properties are not available' }
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 200; body = $okBody }) }
                    }

                    $batchArgs = @{
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = 'extension properties are not available'
                        Request = @([PSCustomObject]@{ Reference = 'r1'; Method = 'GET'; Url = '/users/1' })
                    }
                    $result = @(Invoke-EntraBatch @batchArgs)

                    $script:Pass | Should-Be 1
                    $result[0].Success | Should-BeTrue
                }
            }

            It 'ends every request with the error of a batch call that failed without an answer to judge' {
                InModuleScope TestEnvironment {
                    # A failure that carries no status, such as a token that could not be had, is
                    # not one the shared rule sends again, so its message is each request's error.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        throw 'the token request failed'
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -Request @(
                            [PSCustomObject]@{ Reference = 'a'; Method = 'POST'; Url = '/users' }
                            [PSCustomObject]@{ Reference = 'b'; Method = 'POST'; Url = '/users' }
                        ))

                    $script:Pass | Should-Be 1
                    $result.Count | Should-Be 2
                    $result | Should-All { -not $_.Success -and $_.Error -eq 'the token request failed' }
                }
            }

            It 'gives up after MaxRetry passes and reports the survivors as failures, waiting only between passes' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 429; body = $null }) }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -MaxRetry 2 -WarningAction SilentlyContinue -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = 'POST'; Url = '/users' }))

                    $result.Count | Should-Be 1
                    $result[0].Success | Should-BeFalse
                    $result[0].Error | Should-Be 'Still failing after 2 pass(es). Last answer: HTTP 429'
                    Should-Invoke Invoke-EntraRequest -Times 2 -Exactly
                    Should-Invoke Start-Sleep -Times 1 -Exactly
                }
            }

            It 'keeps the last answer of a request that ran out of passes, not an earlier one' {
                InModuleScope TestEnvironment {
                    # Throttled first, then refused because the property has not replicated: the
                    # second is what stopped it.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -eq 1) {
                            return [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 429; body = $null }) }
                        }
                        $graphError = [PSCustomObject]@{
                            code = 'Request_BadRequest'
                            message = 'The following extension properties are not available: extension_1_x.'
                        }
                        $failed = [PSCustomObject]@{ id = '0'; status = 400; body = [PSCustomObject]@{ error = $graphError } }
                        [PSCustomObject]@{ responses = @($failed) }
                    }

                    $batchArgs = @{
                        Connection = $script:TestConnection
                        MaxRetry = 2
                        RetryOnErrorMatch = 'extension properties are not available'
                        WarningAction = 'SilentlyContinue'
                        Request = @([PSCustomObject]@{ Reference = 'r1'; Method = 'PATCH'; Url = '/users/1' })
                    }
                    $result = @(Invoke-EntraBatch @batchArgs)

                    $result | Should-BeCollection -Count 1
                    $result[0].Success | Should-BeFalse
                    $result[0].Status | Should-Be 400
                    $result[0].Body.error.code | Should-Be 'Request_BadRequest'
                    $result[0].Error | Should-Be ('Still failing after 2 pass(es). Last answer: HTTP 400, ' +
                        'Request_BadRequest: The following extension properties are not available: extension_1_x.')
                }
            }

            It 'keeps the error of a batch call that failed on the last pass, with <Case>' -ForEach @(
                # The messages Invoke-EntraRequest gives: with a status it is already in the text.
                @{ Case = 'a status'; Status = 503
                    Message = 'Graph POST v1.0/$batch failed with HTTP 503: serviceUnavailable: The service is unavailable.'
                }
                @{ Case = 'no answer at all'; Status = 0
                    Message = 'Graph POST v1.0/$batch failed: No such host is known. (graph.example.com:443)'
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Status = $Status; Message = $Message } {
                    param($Status, $Message)
                    $script:TestStatus = $Status
                    $script:TestMessage = $Message
                    Mock Invoke-EntraRequest {
                        $failure = [System.Exception]::new($script:TestMessage)
                        $failure.Data['EntraMayHaveRun'] = $true
                        $failure.Data['EntraStatusCode'] = $script:TestStatus
                        throw $failure
                    }

                    $batchArgs = @{
                        Connection = $script:TestConnection
                        MaxRetry = 2
                        WarningAction = 'SilentlyContinue'
                        Request = @([PSCustomObject]@{ Reference = 'r1'; Method = 'GET'; Url = '/users/1' })
                    }
                    $result = @(Invoke-EntraBatch @batchArgs)

                    $result | Should-BeCollection -Count 1
                    $result[0].Status | Should-Be $Status
                    $result[0].Error | Should-Be "Still failing after 2 pass(es). Last answer: $Message"
                }
            }

            It 'does not let the batch call be repeated where this function cannot see it' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 204; body = $null }) }
                    }

                    $null = Invoke-EntraBatch -Connection $script:TestConnection -Request @(
                        [PSCustomObject]@{ Reference = 'r1'; Method = 'DELETE'; Url = '/users/1' })

                    Should-Invoke Invoke-EntraRequest -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/$batch' -and $NoRepeatIfMayHaveRun
                    }
                }
            }

            It 'waits as long as Graph asks for a throttled batch call, and spends no pass on it' {
                InModuleScope TestEnvironment {
                    # The real Invoke-EntraRequest, so that its own retry of a 429 runs. A throttled
                    # batch call did not run, and one pass is enough when the wait is honoured.
                    $script:TestCalls = 0
                    Mock Invoke-TestWebRequest {
                        $script:TestCalls++
                        if ($script:TestCalls -eq 1) {
                            $response = [PSCustomObject]@{ StatusCode = 429; Headers = @{ 'Retry-After' = '37' } }
                            $exception = [System.Exception]::new('Too many requests')
                            $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                            throw [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                        }
                        [PSCustomObject]@{ Content = '{"responses":[{"id":"0","status":204}]}' }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -MaxRetry 1 -WarningAction SilentlyContinue -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = 'DELETE'; Url = '/users/1' }))

                    $script:TestCalls | Should-Be 2
                    Should-Invoke Start-Sleep -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter { $Seconds -eq 37 }
                    $result.Count | Should-Be 1
                    $result[0].Success | Should-BeTrue
                }
            }
        }

        Context 'A batch whose reply was lost' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:Requests = @(
                        [PSCustomObject]@{ Reference = 'make'; Method = 'POST'; Url = '/groups' }
                        [PSCustomObject]@{ Reference = 'link'; Method = 'POST'; Url = '/groups/1/members/$ref' }
                        [PSCustomObject]@{ Reference = 'change'; Method = 'PATCH'; Url = '/groups/1' }
                        [PSCustomObject]@{ Reference = 'manage'; Method = 'PUT'; Url = '/users/1/manager/$ref' }
                        [PSCustomObject]@{ Reference = 'read'; Method = 'GET'; Url = '/groups/2' }
                        [PSCustomObject]@{ Reference = 'remove'; Method = 'DELETE'; Url = '/groups/3' }
                    )
                }
            }

            It 'sends again everything but a creation after the connection dropped' {
                InModuleScope TestEnvironment {
                    # Graph may have run the batch: a second POST would make a second group of the
                    # same name, and nothing would say so. A reference, a PATCH and a PUT give the
                    # same result twice, and are sent again.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $script:SentBatches.Add(@($Body.requests))
                        if ($script:Pass -eq 1) {
                            $failure = [System.Exception]::new('Graph POST v1.0/$batch failed: connection reset')
                            $failure.Data['EntraMayHaveRun'] = $true
                            $failure.Data['EntraStatusCode'] = 0
                            throw $failure
                        }
                        [PSCustomObject]@{ responses = @($Body.requests | ForEach-Object {
                                    [PSCustomObject]@{ id = $_.id; status = 200; body = $null } })
                        }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request $script:Requests)

                    $script:SentBatches.Count | Should-Be 2
                    (@($script:SentBatches[1] | ForEach-Object { $_.method }) -join ',') | Should-Be 'POST,PATCH,PUT,GET,DELETE'
                    @($script:SentBatches[1] | Where-Object { $_.method -eq 'POST' })[0].url | Should-Be '/groups/1/members/$ref'
                    $result.Count | Should-Be 6
                    $notSent = @($result | Where-Object { -not $_.Success })
                    $notSent.Count | Should-Be 1
                    $notSent[0].Reference | Should-Be 'make'
                    $notSent[0].Error | Should-BeLikeString '*may have created its object*connection reset'
                    @($result | Where-Object -Property Success).Count | Should-Be 5
                }
            }

            It 'gives one result for each request when the answer <Case>, and creates nothing twice' -ForEach @(
                # Of the six requests, the first is the creation.
                @{ Case = 'holds the creation only'; FirstAnswer = @('0'); Again = 5; Failed = 0 }
                @{ Case = 'leaves out the creation'; FirstAnswer = @('1', '2', '3', '4', '5'); Again = 0; Failed = 1 }
                @{ Case = 'is empty'; FirstAnswer = @(); Again = 5; Failed = 1 }
                @{ Case = 'holds no list of responses'; FirstAnswer = $null; Again = 5; Failed = 1 }
            ) {
                $case = @{ FirstAnswer = $FirstAnswer; Again = $Again; Failed = $Failed }
                InModuleScope TestEnvironment -Parameters $case {
                    param($FirstAnswer, $Again, $Failed)
                    $script:Pass = 0
                    $script:FirstAnswer = $FirstAnswer
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $script:SentBatches.Add(@($Body.requests))
                        if ($script:Pass -eq 1 -and $null -eq $script:FirstAnswer) { return [PSCustomObject]@{} }
                        $answered = @($Body.requests | Where-Object {
                                $script:Pass -gt 1 -or $script:FirstAnswer -contains $_.id
                            } | ForEach-Object { [PSCustomObject]@{ id = $_.id; status = 200; body = $null } })
                        [PSCustomObject]@{ responses = $answered }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request $script:Requests)

                    $result | Should-BeCollection -Count 6
                    @($result.Reference | Select-Object -Unique) | Should-BeCollection -Count 6
                    $repeated = @($script:SentBatches | Select-Object -Skip 1 | ForEach-Object { $_ })
                    $repeated | Should-BeCollection -Count $Again
                    @($repeated | Where-Object { $_.method -eq 'POST' -and $_.url -notlike '*/$ref' }) |
                        Should-BeCollection -Count 0
                    $failures = @($result | Where-Object { -not $_.Success })
                    $failures | Should-BeCollection -Count $Failed
                    if ($Failed) {
                        $failures[0].Reference | Should-Be 'make'
                        $failures[0].Error |
                            Should-BeLikeString '*may have created its object*held no response for this request.'
                    }
                }
            }

            It 'takes the 404 to a repeated DELETE as done when the first answer left the DELETE out' {
                InModuleScope TestEnvironment {
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -eq 1) { return [PSCustomObject]@{ responses = @() } }
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 404; body = $null }) }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = 'DELETE'; Url = '/users/1' }))

                    $result | Should-BeCollection -Count 1
                    $result[0].Success | Should-BeTrue
                }
            }

            It 'sends every request again after a <Status>, as the shared rule does for one request' -ForEach @(
                @{ Status = 503; MayHaveRun = $true }
                @{ Status = 429; MayHaveRun = $false }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Status = $Status; MayHaveRun = $MayHaveRun } {
                    param($Status, $MayHaveRun)
                    $script:Pass = 0
                    $script:TestStatus = $Status
                    $script:TestMayHaveRun = $MayHaveRun
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $script:SentBatches.Add(@($Body.requests))
                        if ($script:Pass -eq 1) {
                            $failure = [System.Exception]::new("Graph POST v1.0/`$batch failed with HTTP $script:TestStatus")
                            $failure.Data['EntraMayHaveRun'] = $script:TestMayHaveRun
                            $failure.Data['EntraStatusCode'] = $script:TestStatus
                            throw $failure
                        }
                        [PSCustomObject]@{ responses = @($Body.requests | ForEach-Object {
                                    [PSCustomObject]@{ id = $_.id; status = 200; body = $null } })
                        }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request $script:Requests)

                    @($script:SentBatches[1]).Count | Should-Be 6
                    @($result | Where-Object -Property Success).Count | Should-Be 6
                }
            }

            It 'sends nothing again after a <Status> on the batch call, and gives each request its error' -ForEach @(
                @{ Status = 400 }
                @{ Status = 403 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Status = $Status } {
                    param($Status)
                    # A refusal is the same on every pass, so waiting through them only hides what
                    # Graph said.
                    $script:TestStatus = $Status
                    Mock Invoke-EntraRequest {
                        $script:SentBatches.Add(@($Body.requests))
                        $failure = [System.Exception]::new("Graph POST v1.0/`$batch failed with HTTP $script:TestStatus`: Request_BadRequest")
                        $failure.Data['EntraMayHaveRun'] = $false
                        $failure.Data['EntraStatusCode'] = $script:TestStatus
                        throw $failure
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request $script:Requests)

                    $script:SentBatches.Count | Should-Be 1
                    $result.Count | Should-Be 6
                    $result | Should-All { -not $_.Success -and $_.Status -eq $Status -and $_.Error -like '*Request_BadRequest*' }
                }
            }
        }

        Context 'A DELETE that may already have run' {

            It 'takes a 404 as done when the first answer was a server error<Flag>' -ForEach @(
                @{ Flag = ''; RetryOnNotFound = $false; Passes = 2 }
                @{ Flag = ', after the attempts -RetryOnNotFound gives'; RetryOnNotFound = $true; Passes = 3 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ RetryOnNotFound = $RetryOnNotFound; Passes = $Passes } {
                    param($RetryOnNotFound, $Passes)
                    # The first DELETE worked and its answer was lost to the error, so the repeat
                    # finds nothing to delete.
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $status = 404
                        if ($script:Pass -eq 1) { $status = 503 }
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = $status; body = $null }) }
                    }

                    $batchArgs = @{
                        Connection = $script:TestConnection
                        MaxRetry = 3
                        RetryOnNotFound = $RetryOnNotFound
                        WarningAction = 'SilentlyContinue'
                        Request = @([PSCustomObject]@{ Reference = 'r1'; Method = 'DELETE'; Url = '/users/1' })
                    }
                    $result = @(Invoke-EntraBatch @batchArgs)

                    $script:Pass | Should-Be $Passes
                    $result.Count | Should-Be 1
                    $result[0].Success | Should-BeTrue
                    $result[0].Error | Should-BeNull
                }
            }

            It 'takes a 404 as done when the batch call that carried it may have run' {
                InModuleScope TestEnvironment {
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -eq 1) {
                            $failure = [System.Exception]::new('Graph POST v1.0/$batch failed with HTTP 502')
                            $failure.Data['EntraMayHaveRun'] = $true
                            throw $failure
                        }
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 404; body = $null }) }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = 'DELETE'; Url = '/users/1' }))

                    $result[0].Success | Should-BeTrue
                }
            }

            It 'reports a 404 as a failure when the batch call was refused before it ran' {
                InModuleScope TestEnvironment {
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        if ($script:Pass -eq 1) {
                            $failure = [System.Exception]::new('Graph POST v1.0/$batch failed with HTTP 429')
                            $failure.Data['EntraMayHaveRun'] = $false
                            throw $failure
                        }
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = 404; body = $null }) }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = 'DELETE'; Url = '/users/1' }))

                    $result[0].Success | Should-BeFalse
                    $result[0].Status | Should-Be 404
                }
            }

            It 'reports a 404 to a <Method> as a failure after a server error' -ForEach @(
                @{ Method = 'POST' }
                @{ Method = 'PATCH' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Method = $Method } {
                    param($Method)
                    $script:Pass = 0
                    Mock Invoke-EntraRequest {
                        $script:Pass++
                        $status = 404
                        if ($script:Pass -eq 1) { $status = 503 }
                        [PSCustomObject]@{ responses = @([PSCustomObject]@{ id = '0'; status = $status; body = $null }) }
                    }

                    $result = @(Invoke-EntraBatch -Connection $script:TestConnection -WarningAction SilentlyContinue -Request @(
                            [PSCustomObject]@{ Reference = 'r1'; Method = $Method; Url = '/groups/1/members/$ref' }))

                    $result[0].Success | Should-BeFalse
                }
            }
        }
    }
}
