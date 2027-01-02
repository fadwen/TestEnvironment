function New-AuthentikFlow {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded stages and flows and attaches the flows to seeded providers
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('AuthentikFlowResult')]
    param(
        [Parameter()]
        [string[]]$FlowName,

        [Parameter()]
        [switch]$SkipProvider,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection
    $dataPath = Get-AuthentikDataPath

    $flowFile = Join-Path -Path $dataPath -ChildPath 'AuthentikFlows.csv'
    $stageFile = Join-Path -Path $dataPath -ChildPath 'AuthentikStages.csv'
    $flowRows = @(Import-Csv -LiteralPath $flowFile -Encoding UTF8)
    $stageRows = @(Import-Csv -LiteralPath $stageFile -Encoding UTF8)

    if ($FlowName) {
        $flowRows = @($flowRows | Where-Object { $FlowName -contains $_.Name })
        $unknown = @($FlowName | Where-Object { $flowRows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in AuthentikFlows.csv for: $($unknown -join ', ')" }
        $wantedStages = @($flowRows | ForEach-Object { $_.Stages -split ';' } | Where-Object { $_ } |
                Sort-Object -Unique)
        $stageRows = @($stageRows | Where-Object { $wantedStages -contains $_.Name })
    }

    # Each stage type has its own endpoint for create and update and one shared endpoint for
    # listing and deleting, the same shape as the policies.
    $stagePath = @{
        Identification = 'identification'
        Password = 'password'
        UserLogin = 'user_login'
        Consent = 'consent'
        AuthenticatorValidate = 'authenticator/validate'
        Deny = 'deny'
    }
    $stageTypeByModel = @{
        'authentik_stages_identification.identificationstage' = 'Identification'
        'authentik_stages_password.passwordstage' = 'Password'
        'authentik_stages_user_login.userloginstage' = 'UserLogin'
        'authentik_stages_consent.consentstage' = 'Consent'
        'authentik_stages_authenticator_validate.authenticatorvalidatestage' = 'AuthenticatorValidate'
        'authentik_stages_deny.denystage' = 'Deny'
    }
    # The flow field a provider holds for each designation, and the endpoint each provider
    # type is edited at.
    $flowFieldByDesignation = @{
        authentication = 'authentication_flow'
        authorization = 'authorization_flow'
        invalidation = 'invalidation_flow'
    }
    # Settings the API wants as a list even when the CSV holds one item, which the parser
    # would otherwise hand over as a string.
    $listSettings = @('backends', 'user_fields', 'device_classes', 'sources', 'configuration_stages',
        'webauthn_allowed_device_types', 'webauthn_hints')
    # A proxy provider is validated whole on every update, so a partial PATCH that carries
    # only the flow is refused for the hosts it does not mention. These come back from a GET.
    $providerFieldsToResend = @{
        proxy = @('external_host', 'internal_host', 'mode', 'internal_host_ssl_validation')
    }
    $providerPathByComponent = @{
        'ak-provider-oauth2-form' = 'oauth2'
        'ak-provider-proxy-form' = 'proxy'
        'ak-provider-saml-form' = 'saml'
        'ak-provider-ldap-form' = 'ldap'
        'ak-provider-radius-form' = 'radius'
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikFlowResult'
        TotalFlows = $flowRows.Count
        CreatedFlows = 0
        UpdatedFlows = 0
        StagesCreated = 0
        StagesUpdated = 0
        BindingsCreated = 0
        ProvidersUpdated = 0
        Flows = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingStageByName = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Stages @listArgs)) {
            $existingStageByName[[string]$existing.name] = $existing
        }
        $existingFlowBySlug = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Flows @listArgs)) {
            $existingFlowBySlug[[string]$existing.slug] = $existing
        }
        $applicationBySlug = @{}
        if (-not $SkipProvider) {
            foreach ($application in (Get-AuthentikSeededObject -Type Applications @listArgs)) {
                $applicationBySlug[[string]$application.slug] = $application
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # --- Stages ------------------------------------------------------------------------------
    $stagePkByKey = @{}
    foreach ($row in $stageRows) {
        $name = '{0}{1}' -f $marker.Prefix, $row.DisplayName
        if (-not $stagePath.ContainsKey($row.Type)) {
            $message = "Stage '$name' has type '$($row.Type)', which the seed cannot create. Skipped."
            Add-TestStepFailure -ErrorList $result.Errors -Message $message
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($name, "Create Authentik $($row.Type) stage")) { continue }

        $action = if ($existingStageByName.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $body = @{ name = $name }
            $settings = ConvertFrom-AuthentikSetting -Text $row.Settings
            foreach ($key in $settings.Keys) {
                $value = $settings[$key]
                # Assigned as a variable, not from an if expression, because the pipeline
                # would unroll a one-element array back into the scalar the API refuses.
                if ($listSettings -contains $key) { $value = [object[]]@($value) }
                $body[$key] = $value
            }

            $stage = $null
            if ($existingStageByName.ContainsKey($name)) {
                $existing = $existingStageByName[$name]
                $existingType = $stageTypeByModel[[string]$existing.meta_model_name]
                if ($existingType -and $existingType -ne $row.Type) {
                    throw ("A stage named '$name' already exists as a $existingType stage; the seed defines it " +
                        "as $($row.Type). Remove it first.")
                }
                # Known from here on, because a refused update leaves a stage that a flow can bind.
                $stagePkByKey[$row.Name] = [string]$existing.pk
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/stages/$($stagePath[$row.Type])/$($existing.pk)/"
                    Body = $body
                    Connection = $connection
                }
                $stage = Invoke-AuthentikRequest @requestArgs
                $result.StagesUpdated++
                Write-Verbose "Updated $($row.Type) stage $name"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = "/stages/$($stagePath[$row.Type])/"
                    Body = $body
                    Connection = $connection
                }
                $stage = Invoke-AuthentikRequest @requestArgs
                $result.StagesCreated++
                Write-Verbose "Created $($row.Type) stage $name"
            }
            $stagePkByKey[$row.Name] = [string]$stage.pk
        } catch {
            $errorArgs = @{
                Message = "Failed to $action stage '$name': $($_.Exception.Message)"
                ErrorId = 'AuthentikStageNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    # --- Flows, their stage bindings, and the providers they are attached to ----------------
    $flows = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $flowRows) {
        $slug = '{0}-{1}' -f $marker.SlugPrefix, $row.Slug
        $name = '{0}{1}' -f $marker.Prefix, $row.Title

        if (-not $PSCmdlet.ShouldProcess("$name ($slug)", "Create Authentik $($row.Designation) flow")) {
            continue
        }

        $action = if ($existingFlowBySlug.ContainsKey($slug)) { 'update' } else { 'create' }
        try {
            $body = @{
                name = $name
                slug = $slug
                title = $row.Title
                designation = $row.Designation
                layout = $(if ($row.Layout) { $row.Layout } else { 'stacked' })
                policy_engine_mode = 'any'
                denied_action = 'message_continue'
            }

            $flow = $null
            if ($existingFlowBySlug.ContainsKey($slug)) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/flows/instances/$slug/"
                    Body = $body
                    Connection = $connection
                }
                $flow = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedFlows++
                Write-Verbose "Updated flow $slug"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/flows/instances/'
                    Body = $body
                    Connection = $connection
                }
                $flow = Invoke-AuthentikRequest @requestArgs
                $result.CreatedFlows++
                Write-Verbose "Created flow $slug"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action flow '$slug': $($_.Exception.Message)"
                ErrorId = 'AuthentikFlowNotCreated'
                TargetObject = $slug
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        # The flow stands from here on, so it is in the result whatever becomes of its stages and providers.
        $seededFlow = [PSCustomObject]@{
            PSTypeName = 'AuthentikFlow'
            Id = [string]$flow.pk
            Key = $row.Name
            Name = $name
            Slug = $slug
            Designation = $row.Designation
            Stages = @()
            Applications = @()
        }
        $flows.Add($seededFlow)

        # Stage bindings, in the CSV's order, ten apart so one can be slotted in by hand. The
        # order comes from the CSV position, not from what was created, so a stage that
        # failed on one run and exists on the next lands where the CSV puts it, and an
        # existing binding that has drifted is moved rather than duplicated.
        $stageKeys = @($row.Stages -split ';' | Where-Object { $_ })
        $existingBindings = @()
        try {
            $requestArgs = @{
                Method = 'GET'
                Path = '/flows/bindings/'
                Query = @{ target = [string]$flow.pk }
                Connection = $connection
                Paginate = $true
            }
            $existingBindings = @(Invoke-AuthentikRequest @requestArgs)
        } catch {
            # Without them a stage that is bound already would be bound a second time.
            $stageKeys = @()
            $errorArgs = @{
                Message = ("Flow '$slug' was ${action}d, but its stage bindings could not be read, so no " +
                    "stage was bound: $($_.Exception.Message)")
                ErrorId = 'AuthentikFlowStageNotBound'
                TargetObject = $slug
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
        $boundStages = [System.Collections.Generic.List[string]]::new()
        for ($index = 0; $index -lt $stageKeys.Count; $index++) {
            $stageKey = $stageKeys[$index]
            $order = $index * 10
            if (-not $stagePkByKey.ContainsKey($stageKey)) {
                $message = ("Flow '$slug' binds stage '$stageKey', which was not created or has another type. " +
                    'Skipped.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }
            $stagePk = $stagePkByKey[$stageKey]
            $existingBinding = @($existingBindings | Where-Object { [string]$_.stage -eq $stagePk })
            try {
                if ($existingBinding.Count -eq 0) {
                    $requestArgs = @{ Method = 'POST'; Path = '/flows/bindings/'; Connection = $connection }
                    $null = Invoke-AuthentikRequest @requestArgs -Body @{
                        target = [string]$flow.pk
                        stage = $stagePk
                        order = $order
                    }
                    $result.BindingsCreated++
                } elseif ([int]$existingBinding[0].order -ne $order) {
                    $requestArgs = @{
                        Method = 'PATCH'
                        Path = "/flows/bindings/$($existingBinding[0].pk)/"
                        Body = @{ order = $order }
                        Connection = $connection
                    }
                    $null = Invoke-AuthentikRequest @requestArgs
                }
                $boundStages.Add($stageKey)
            } catch {
                $errorArgs = @{
                    Message = ("Flow '$slug' was ${action}d, but stage '$stageKey' could not be bound to it " +
                        "at order ${order}: $($_.Exception.Message)")
                    ErrorId = 'AuthentikFlowStageNotBound'
                    TargetObject = $slug
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
        }
        $seededFlow.Stages = $boundStages.ToArray()

        # Attach to the providers behind the named applications, at the field the flow's
        # designation dictates. Only a seeded application ever resolves here, so the seed
        # can only ever change a provider it created.
        if ($SkipProvider) { continue }
        if (-not $flowFieldByDesignation.ContainsKey($row.Designation)) {
            if ($row.Applications) {
                $message = ("Flow '$slug' is a $($row.Designation) flow, which no provider holds a field for. " +
                    'Not attached.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
            }
            continue
        }

        $attached = [System.Collections.Generic.List[string]]::new()
        $field = $flowFieldByDesignation[$row.Designation]
        foreach ($applicationKey in @($row.Applications -split ';' | Where-Object { $_ })) {
            $applicationSlug = '{0}-{1}' -f $marker.SlugPrefix, $applicationKey
            $application = $applicationBySlug[$applicationSlug]
            $component = if ($application -and $application.provider_obj) {
                [string]$application.provider_obj.component
            } else {
                ''
            }
            if (-not $application -or -not $application.provider -or
                -not $providerPathByComponent.ContainsKey($component)) {
                $message = ("Flow '$slug' names application '$applicationSlug', which does not exist, is not " +
                    'one the seed may use, or has no provider the seed can edit. Skipped.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }
            $providerType = $providerPathByComponent[$component]
            try {
                $patch = @{ $field = [string]$flow.pk }
                if ($providerFieldsToResend.ContainsKey($providerType)) {
                    $requestArgs = @{
                        Method = 'GET'
                        Path = "/providers/$providerType/$($application.provider)/"
                        Connection = $connection
                    }
                    $current = Invoke-AuthentikRequest @requestArgs
                    foreach ($resend in $providerFieldsToResend[$providerType]) {
                        if ($current.PSObject.Properties[$resend]) { $patch[$resend] = $current.$resend }
                    }
                }
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/providers/$providerType/$($application.provider)/"
                    Body = $patch
                    Connection = $connection
                }
                $null = Invoke-AuthentikRequest @requestArgs
                $result.ProvidersUpdated++
                $attached.Add($applicationSlug)
            } catch {
                $errorArgs = @{
                    Message = ("Flow '$slug' was ${action}d, but could not be set on the provider of " +
                        "'${applicationSlug}': " + $_.Exception.Message)
                    ErrorId = 'AuthentikFlowProviderNotUpdated'
                    TargetObject = $slug
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
        }
        $seededFlow.Applications = $attached.ToArray()
    }

    $result.Flows = $flows.ToArray()

    Write-Verbose ("Flows: $($result.CreatedFlows) created, $($result.UpdatedFlows) updated, " +
        "$($result.StagesCreated) stages created, $($result.BindingsCreated) bindings, " +
        "$($result.ProvidersUpdated) providers updated, $($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
