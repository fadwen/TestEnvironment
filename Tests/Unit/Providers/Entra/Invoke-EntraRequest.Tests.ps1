#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Every Graph call in the module goes through this function, so a defect here is a defect
    everywhere. The cases below are the ones that actually bite.

    The pagination loop guard is a regression: Graph will return an @odata.nextLink pointing
    at the page just fetched, and following it without comparison spins forever while looking
    exactly like a slow tenant.

    The retry cases matter because replication lag is reported with three different status codes:
    404 for an object not yet addressable, 400 for a service principal whose application "does not
    reference a valid application object", and 403 for one whose "backing application" is not in
    the tenant yet or whose caller "is not the owner", which both read as a refusal. Only the 404 is
    inferable from the status, which is why the 400 and the two 403s are matched on their message by a
    separate parameter.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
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
            'CallCount', 'CapturedUri', 'TestCalls', 'TestConnection', 'TestDetail', 'TestErrorId',
            'TestStatus'
        )
    }
}


Describe 'Invoke-EntraRequest' -Tag 'Unit' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # A connection that never triggers a token request: the expiry is far enough out
            # that Get-EntraAccessToken returns the cached value untouched.
            $script:TestConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                ClientId = '00000000-0000-0000-0000-000000000002'
                Certificate = $null
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }
        }
    }

    Context 'Core Functionality' {

        Context 'Request construction' {

            It 'builds the URI from the base, the API version and the path' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{"id":"1"}'; Headers = @{} }
                    }

                    Invoke-EntraRequest -Method GET -Path '/users' -Connection $script:TestConnection | Out-Null

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        $Uri -eq 'https://graph.microsoft.com/v1.0/users'
                    }
                }
            }

            It 'uses the beta endpoint when asked' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{}'; Headers = @{} }
                    }

                    Invoke-EntraRequest -Method GET -Path '/users' -ApiVersion beta -Connection $script:TestConnection | Out-Null

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        $Uri -eq 'https://graph.microsoft.com/beta/users'
                    }
                }
            }

            It 'sends the bearer token' -Tag 'Safety' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{}'; Headers = @{} }
                    }

                    Invoke-EntraRequest -Method GET -Path '/users' -Connection $script:TestConnection | Out-Null

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        $Headers['Authorization'] -eq 'Bearer test-token'
                    }
                }
            }

            It 'sends ConsistencyLevel only when asked, since Graph rejects advanced queries without it' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{}'; Headers = @{} }
                    }

                    Invoke-EntraRequest -Method GET -Path '/users' -Connection $script:TestConnection | Out-Null
                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { -not $Headers.ContainsKey('ConsistencyLevel') }

                    Invoke-EntraRequest -Method GET -Path '/users' -ConsistencyLevel -Connection $script:TestConnection | Out-Null
                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Headers['ConsistencyLevel'] -eq 'eventual' }
                }
            }

            It 'leaves the dollar sign on OData parameters unescaped, and escapes the values' {
                InModuleScope TestEnvironment {
                    # The URI is captured rather than matched inside a ParameterFilter, so a
                    # failure prints the URI that was actually built instead of only reporting
                    # that nothing matched.
                    $script:CapturedUri = $null
                    Mock Invoke-WebRequest {
                        $script:CapturedUri = $Uri
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{}'; Headers = @{} }
                    }

                    $requestArgs = @{
                        Method = 'GET'
                        Path = '/users'
                        Connection = $script:TestConnection
                        Query = @{ '$filter' = "startswith(displayName,'A B')" }
                    }
                    Invoke-EntraRequest @requestArgs | Out-Null

                    # AbsoluteUri, not ToString(). Invoke-WebRequest types -Uri as [uri], and
                    # Uri.ToString() renders the value back in its UNESCAPED form - so asserting
                    # on it reports a space where the request really carries %20, and would fail
                    # against correctly escaped output.
                    $absolute = ([uri]$script:CapturedUri).AbsoluteUri

                    # Escaping the leading dollar to %24 is accepted by Graph and makes every
                    # verbose trace unreadable, so it is deliberately left alone.
                    $absolute | Should-MatchString '\?\$filter='
                    $absolute | Should-NotMatchString '%24filter'
                    # The value is escaped, so the space inside the filter cannot break the URI.
                    $absolute | Should-MatchString 'A%20B'
                }
            }

            It 'omits query parameters with no value rather than sending them empty' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{}'; Headers = @{} }
                    }

                    $requestArgs = @{
                        Method = 'GET'
                        Path = '/users'
                        Connection = $script:TestConnection
                        Query = @{ '$select' = 'id'; '$filter' = '' }
                    }
                    Invoke-EntraRequest @requestArgs | Out-Null

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Uri -notlike '*filter*' }
                }
            }

            It 'sends the body as UTF-8 bytes so accented names survive' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{}'; Headers = @{} }
                    }

                    $name = 'Zo' + [char]0x00EB + ' M' + [char]0x00FC + 'ller'
                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/users'
                        Connection = $script:TestConnection
                        Body = @{ displayName = $name }
                    }
                    Invoke-EntraRequest @requestArgs | Out-Null

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        # Decoding the bytes back as UTF-8 must yield the original name. On
                        # Windows PowerShell an unencoded body would arrive as question marks.
                        ([System.Text.Encoding]::UTF8.GetString($Body)) -like "*$name*"
                    }
                }
            }

            It 'sends a string body unchanged rather than re-serialising it' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{}'; Headers = @{} }
                    }

                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/users'
                        Connection = $script:TestConnection
                        Body = '{"already":"json"}'
                    }
                    Invoke-EntraRequest @requestArgs | Out-Null

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        ([System.Text.Encoding]::UTF8.GetString($Body)) -eq '{"already":"json"}'
                    }
                }
            }
        }

        Context 'Response decoding' {

            It 'decodes the raw stream as UTF-8 rather than trusting the declared charset' {
                InModuleScope TestEnvironment {
                    $name = 'Tom' + [char]0x00E1 + 's'
                    $json = "{`"displayName`":`"$name`"}"
                    $stream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($json))

                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $stream; Content = 'ignored'; Headers = @{} }
                    }

                    $result = Invoke-EntraRequest -Method GET -Path '/users/1' -Connection $script:TestConnection
                    $result.displayName | Should-Be $name
                }
            }

            It 'returns null for an empty response body' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ RawContentStream = $null; Content = ''; Headers = @{} }
                    }

                    $result = Invoke-EntraRequest -Method DELETE -Path '/users/1' -Connection $script:TestConnection
                    $result | Should-BeNull
                }
            }
        }

        Context 'Pagination' {

            It 'follows @odata.nextLink and returns every page' {
                InModuleScope TestEnvironment {
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        $body = if ($script:CallCount -eq 1) {
                            '{"value":[{"id":"1"},{"id":"2"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/users?$skiptoken=abc"}'
                        } else {
                            '{"value":[{"id":"3"}]}'
                        }
                        [PSCustomObject]@{
                            RawContentStream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($body))
                            Content = $body
                            Headers = @{}
                        }
                    }

                    $result = @(Invoke-EntraRequest -Method GET -Path '/users' -Paginate -Connection $script:TestConnection)

                    $result.Count | Should-Be 3
                    @($result.id) | Should-BeCollection @('1', '2', '3')
                    $script:CallCount | Should-Be 2
                }
            }

            It 'stops when nextLink points at the page just fetched' {
                InModuleScope TestEnvironment {
                    # The regression. Graph really does return a self-referential nextLink, and
                    # following it is an infinite loop that presents as a hang.
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        $body = '{"value":[{"id":"1"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/users"}'
                        [PSCustomObject]@{
                            RawContentStream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($body))
                            Content = $body
                            Headers = @{}
                        }
                    }

                    $result = @(Invoke-EntraRequest -Method GET -Path '/users' -Paginate -Connection $script:TestConnection)

                    $script:CallCount | Should-Be 1
                    $result.Count | Should-Be 1
                }
            }

            It 'returns an empty array rather than null when there is nothing to page' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        # Built inside the mock: a variable from the enclosing It block is not in
                        # scope here, and would arrive as null.
                        $emptyPage = '{"value":[]}'
                        [PSCustomObject]@{
                            RawContentStream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($emptyPage))
                            Content = $emptyPage
                            Headers = @{}
                        }
                    }

                    $result = @(Invoke-EntraRequest -Method GET -Path '/users' -Paginate -Connection $script:TestConnection)
                    $result.Count | Should-Be 0
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'Pagination' {

            It 'refuses a nextLink to another origin before the token is sent there' -Tag 'Safety' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        $body = '{"value":[{"id":"1"}],"@odata.nextLink":"https://elsewhere.example/v1.0/users?$skiptoken=abc"}'
                        [PSCustomObject]@{
                            RawContentStream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($body))
                            Content = $body
                            Headers = @{}
                        }
                    }

                    { Invoke-EntraRequest -Method GET -Path '/users' -Paginate -Connection $script:TestConnection } |
                        Should-Throw -ExceptionMessage '*next-page link that is not an absolute address on the origin that was asked*'

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly
                    Should-Invoke Invoke-WebRequest -Times 0 -Exactly -ParameterFilter { $Uri -like '*elsewhere.example*' }
                }
            }
        }

        Context 'Retry policy' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Nothing here should actually wait. A retry test that sleeps for real turns a
                    # fast suite into a slow one for no extra coverage.
                    Mock Start-Sleep { }
                }
            }

            It 'does not retry a 403, because a permission does not appear by waiting' {
                InModuleScope TestEnvironment {
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        $response = [PSCustomObject]@{ StatusCode = 403 }
                        $exception = [System.Exception]::new('Forbidden')
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                        throw [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                    }

                    { Invoke-EntraRequest -Method GET -Path '/users' -Connection $script:TestConnection } | Should-Throw -ExceptionMessage '*failed with HTTP 403*'
                    $script:CallCount | Should-Be 1
                }
            }

            It 'does not retry a 404 unless asked to' {
                InModuleScope TestEnvironment {
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        $response = [PSCustomObject]@{ StatusCode = 404 }
                        $exception = [System.Exception]::new('Not Found')
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                        throw [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                    }

                    { Invoke-EntraRequest -Method GET -Path '/users/1' -Connection $script:TestConnection } | Should-Throw -ExceptionMessage '*failed with HTTP 404*'
                    $script:CallCount | Should-Be 1
                }
            }

            It 'retries a 404 when told to, because replication lags a create' {
                InModuleScope TestEnvironment {
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        if ($script:CallCount -lt 3) {
                            $response = [PSCustomObject]@{ StatusCode = 404 }
                            $exception = [System.Exception]::new('Not Found')
                            $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                            throw [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                        }
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{"id":"1"}'; Headers = @{} }
                    }

                    $result = Invoke-EntraRequest -WarningAction SilentlyContinue -Method DELETE -Path '/users/1' -RetryOnNotFound -Connection $script:TestConnection
                    $script:CallCount | Should-Be 3
                    $result.id | Should-Be '1'
                }
            }

            It 'retries a 400 whose message matches, which is how a lagging service principal fails' {
                InModuleScope TestEnvironment {
                    # Not inferable from the status code: Graph reports this replication failure
                    # as 400, indistinguishable from a genuinely malformed request.
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        if ($script:CallCount -lt 2) {
                            $response = [PSCustomObject]@{ StatusCode = 400 }
                            $exception = [System.Exception]::new('Bad Request')
                            $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                            $record = [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                            $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                                '{"error":{"code":"Request_BadRequest","message":"The appId does not reference a valid application object."}}')
                            throw $record
                        }
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{"id":"sp1"}'; Headers = @{} }
                    }

                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/servicePrincipals'
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = 'does not reference a valid application object'
                        Body = @{ appId = 'x' }
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Invoke-EntraRequest @requestArgs

                    $script:CallCount | Should-Be 2
                    $result.id | Should-Be 'sp1'
                }
            }

            It 'does not retry a 400 whose message does not match' {
                InModuleScope TestEnvironment {
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        $response = [PSCustomObject]@{ StatusCode = 400 }
                        $exception = [System.Exception]::new('Bad Request')
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                            '{"error":{"code":"Request_BadRequest","message":"Something else entirely."}}')
                        throw $record
                    }

                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/servicePrincipals'
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = 'does not reference a valid application object'
                        Body = @{ appId = 'x' }
                    }
                    { Invoke-EntraRequest @requestArgs } |
                        Should-Throw -ExceptionMessage '*failed with HTTP 400*Something else entirely*'

                    $script:CallCount | Should-Be 1
                }
            }

            It 'retries a 403 that says <Message>' -ForEach @(
                # Only the message of the first is on record, so its code is a placeholder. The second is
                # the whole answer that Graph gave. Its code is the one of a plain refusal as well.
                @{ Code = 'Forbidden'
                    Message = ('backing application of the service principal being created must ' +
                        'in the local tenant')
                }
                @{ Code = 'Authorization_RequestDenied'
                    Message = ('Insufficient privileges to complete the operation. ' +
                        'Request principal is not the owner.')
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Code = $Code; Message = $Message } {
                    param($Code, $Message)
                    # Graph also answers the replication race with a 403 that reads as a refusal.
                    # The pattern is the one the three service principal callers pass, and it
                    # decides by the message alone.
                    $script:TestDetail = '{"error":{"code":"' + $Code + '","message":"' + $Message + '"}}'
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        if ($script:CallCount -lt 2) {
                            $response = [PSCustomObject]@{ StatusCode = 403 }
                            $exception = [System.Exception]::new('Forbidden')
                            $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                            $record = [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                            $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                                $script:TestDetail)
                            throw $record
                        }
                        [PSCustomObject]@{ RawContentStream = $null; Content = '{"id":"sp1"}'; Headers = @{} }
                    }

                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/servicePrincipals'
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = $script:EntraServicePrincipalRaceMatch
                        Body = @{ appId = 'x' }
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Invoke-EntraRequest @requestArgs

                    $script:CallCount | Should-Be 2
                    $result.id | Should-Be 'sp1'
                }
            }

            It 'does not retry a 403 whose message does not match, although a pattern was passed' {
                InModuleScope TestEnvironment {
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        $response = [PSCustomObject]@{ StatusCode = 403 }
                        $exception = [System.Exception]::new('Forbidden')
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                            ('{"error":{"code":"Authorization_RequestDenied","message":"Insufficient privileges ' +
                                'to complete the operation."}}'))
                        throw $record
                    }

                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/servicePrincipals'
                        Connection = $script:TestConnection
                        RetryOnErrorMatch = $script:EntraServicePrincipalRaceMatch
                        Body = @{ appId = 'x' }
                    }
                    { Invoke-EntraRequest @requestArgs } |
                        Should-Throw -ExceptionMessage '*failed with HTTP 403*Insufficient privileges*'

                    $script:CallCount | Should-Be 1
                }
            }

            It 'gives up after MaxRetry attempts' {
                InModuleScope TestEnvironment {
                    $script:CallCount = 0
                    Mock Invoke-WebRequest {
                        $script:CallCount++
                        $response = [PSCustomObject]@{ StatusCode = 503 }
                        $exception = [System.Exception]::new('Service Unavailable')
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                        throw [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                    }

                    { Invoke-EntraRequest -WarningAction SilentlyContinue -Method GET -Path '/users' -MaxRetry 3 -Connection $script:TestConnection } | Should-Throw -ExceptionMessage '*failed with HTTP 503*'
                    $script:CallCount | Should-Be 3
                }
            }

            It 'says on its error that a request answered <Status> <Ran>' -ForEach @(
                @{ Status = 503; MayHaveRun = $true; Ran = 'may have run' }
                @{ Status = 0; MayHaveRun = $true; Ran = 'may have run, as a dropped connection' }
                @{ Status = 429; MayHaveRun = $false; Ran = 'did not run' }
                @{ Status = 400; MayHaveRun = $false; Ran = 'did not run' }
                @{ Status = 0; MayHaveRun = $false; Ran = 'did not run, as a refused redirect'; ErrorId = 'TestWebRequestRedirectRefused' }
            ) {
                # Variable names ignore case, so the case's own ErrorId cannot be given a default in place.
                $recordId = 'E'
                if ($ErrorId) { $recordId = $ErrorId }
                InModuleScope TestEnvironment -Parameters @{ Status = $Status; MayHaveRun = $MayHaveRun; ErrorId = $recordId } {
                    param($Status, $MayHaveRun, $ErrorId)
                    # Invoke-EntraBatch reads it to tell a batch that ran from one that was refused.
                    $script:TestStatus = $Status
                    $script:TestErrorId = $ErrorId
                    # Invoke-TestWebRequest is what raises a refused redirect, so it is the boundary here.
                    Mock Invoke-TestWebRequest {
                        $exception = [System.Exception]::new('No answer')
                        if ($script:TestStatus) {
                            $response = [PSCustomObject]@{ StatusCode = $script:TestStatus }
                            $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                        }
                        throw [System.Management.Automation.ErrorRecord]::new($exception, $script:TestErrorId, 'NotSpecified', $null)
                    }

                    $failure = $null
                    try {
                        Invoke-EntraRequest -Method POST -Path '/$batch' -MaxRetry 1 -Connection $script:TestConnection
                    } catch {
                        $failure = $_.Exception
                    }

                    $failure | Should-NotBeNull
                    $failure.Data['EntraMayHaveRun'] | Should-Be $MayHaveRun
                    $failure.Data['EntraStatusCode'] | Should-Be $Status
                }
            }

            It 'under -NoRepeatIfMayHaveRun sends a <Status> <Times> time(s)' -ForEach @(
                @{ Status = 503; Times = 1 }
                @{ Status = 0; Times = 1 }
                @{ Status = 429; Times = 3 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Status = $Status; Times = $Times } {
                    param($Status, $Times)
                    # A request that may have run is not repeated; one that was refused still is.
                    $script:TestStatus = $Status
                    $script:TestCalls = 0
                    Mock Start-Sleep { }
                    Mock Invoke-WebRequest {
                        $script:TestCalls++
                        $exception = [System.Exception]::new('No answer')
                        if ($script:TestStatus) {
                            $response = [PSCustomObject]@{ StatusCode = $script:TestStatus }
                            $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                        }
                        throw [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                    }

                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/$batch'
                        MaxRetry = 3
                        NoRepeatIfMayHaveRun = $true
                        Connection = $script:TestConnection
                        WarningAction = 'SilentlyContinue'
                    }
                    { Invoke-EntraRequest @requestArgs } | Should-Throw -ExceptionMessage '*v1.0/$batch failed*'
                    $script:TestCalls | Should-Be $Times
                }
            }
        }

        It 'surfaces the Graph error code and message rather than the bare HTTP status' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest {
                    $response = [PSCustomObject]@{ StatusCode = 403 }
                    $exception = [System.Exception]::new('Forbidden')
                    $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                    $record = [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                    $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                        '{"error":{"code":"Authorization_RequestDenied","message":"Insufficient privileges to complete the operation."}}')
                    throw $record
                }

                { Invoke-EntraRequest -Method GET -Path '/users' -Connection $script:TestConnection } |
                    Should-Throw -ExceptionMessage '*Authorization_RequestDenied*Insufficient privileges*'
            }
        }

        It 'includes the request id, which is the only handle Microsoft support has' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest {
                    $response = [PSCustomObject]@{ StatusCode = 400 }
                    $exception = [System.Exception]::new('Bad Request')
                    $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                    $record = [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                    $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                        '{"error":{"code":"Request_BadRequest","message":"Bad.","innerError":{"request-id":"abc-123"}}}')
                    throw $record
                }

                { Invoke-EntraRequest -Method GET -Path '/users' -Connection $script:TestConnection } |
                    Should-Throw -ExceptionMessage '*abc-123*'
            }
        }

        It 'sets the inner exception rather than stringifying it into the message' {
            InModuleScope TestEnvironment {
                # The New-Object(string, exception) trap: a concatenation written inline binds
                # as one array argument, producing a message with the inner exception's whole
                # stack trace in it and no InnerException set at all.
                Mock Invoke-WebRequest {
                    $response = [PSCustomObject]@{ StatusCode = 400 }
                    $exception = [System.Exception]::new('The original failure')
                    $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                    throw [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                }

                $caught = $null
                try {
                    Invoke-EntraRequest -Method GET -Path '/users' -Connection $script:TestConnection
                } catch {
                    $caught = $_.Exception
                }

                $caught | Should-NotBeNull
                $caught.InnerException | Should-NotBeNull
                # Invoke-TestWebRequest's own record sits between: it names the status, and
                # keeps what the cmdlet threw as its inner exception.
                $caught.InnerException.Message | Should-MatchString 'answered HTTP 400'
                $caught.InnerException.InnerException.Message | Should-Be 'The original failure'
            }
        }

        It 'names the method and path in the failure' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest {
                    $response = [PSCustomObject]@{ StatusCode = 400 }
                    $exception = [System.Exception]::new('Bad')
                    $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response -Force
                    throw [System.Management.Automation.ErrorRecord]::new($exception, 'E', 'NotSpecified', $null)
                }

                { Invoke-EntraRequest -Method PATCH -Path '/groups/xyz' -Connection $script:TestConnection } |
                    Should-Throw -ExceptionMessage '*PATCH*/groups/xyz*'
            }
        }
    }
}
