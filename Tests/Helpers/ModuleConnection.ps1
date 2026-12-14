function Get-TestModuleConnectionCacheKey {
    <#
    .SYNOPSIS
    Gets the key the loaded module's connection names are cached under, or nothing.

    .DESCRIPTION
    Returns the AppDomain data key for a root that is the loaded TestEnvironment module's own
    folder, and nothing for any other root, whose names are not cached. The key names the
    module object, so a module imported again is another object and is read again.

    .PARAMETER ModuleRoot
    The root the names are asked for.

    .EXAMPLE
    Get-TestModuleConnectionCacheKey -ModuleRoot (Get-Module -Name TestEnvironment).ModuleBase

    Returns the key the loaded module's names are kept under.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The key, or nothing when the root is not the loaded module's.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ModuleRoot
    )

    $module = Get-Module -Name TestEnvironment
    if ($null -eq $module) {
        return
    }

    $separators = [char[]]@('\', '/')
    $asked = [System.IO.Path]::GetFullPath($ModuleRoot).TrimEnd($separators)
    $loaded = [System.IO.Path]::GetFullPath($module.ModuleBase).TrimEnd($separators)
    $onWindows = $PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows
    $comparison = [System.StringComparison]::Ordinal
    if ($onWindows) {
        $comparison = [System.StringComparison]::OrdinalIgnoreCase
    }
    if (-not [string]::Equals($asked, $loaded, $comparison)) {
        return
    }

    'TestEnvironment.Tests.ConnectionName|{0}|{1}' -f $loaded,
        [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($module)
}


function Get-TestModuleConnectionName {
    <#
    .SYNOPSIS
    Lists the provider connection variables the module's source declares.

    .DESCRIPTION
    Reads every script under Core, Providers and Public and emits the name of each module-scope
    variable they name that ends in Connection, such as EntraConnection. The source is the
    list: a provider added tomorrow is found by existing, and a variable a test suite left in
    the module's scope, such as TestConnection, is not a provider connection because no
    source file names it. Save-TestModuleConnection, Restore-TestModuleConnection and the
    contract suite all take the names from here, so they cannot disagree about what a
    provider connection is.

    .PARAMETER ModuleRoot
    The folder that holds the module. The default is the folder the loaded TestEnvironment
    module was imported from, and the names found for the loaded module are kept for as long
    as that import lasts.

    .EXAMPLE
    Get-TestModuleConnectionName

    Lists the connection variables of the loaded module.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The name of each connection variable, without the scope, once, sorted.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [string]$ModuleRoot
    )

    # Every suite that saves and restores asks twice, and reading the source takes about
    # 200 ms, so the answer for the loaded module is kept for the process, whether the caller
    # named its root or left it out. Any other root is read every time.
    if (-not $ModuleRoot) {
        $ModuleRoot = (Get-Module -Name TestEnvironment).ModuleBase
    }
    $cacheKey = Get-TestModuleConnectionCacheKey -ModuleRoot $ModuleRoot
    if ($null -ne $cacheKey) {
        $cached = [System.AppDomain]::CurrentDomain.GetData($cacheKey)
        if ($null -ne $cached) {
            return $cached
        }
    }

    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $pattern = [regex]::new('\$script:(\w+Connection)\b')
    $allFolders = [System.IO.SearchOption]::AllDirectories
    foreach ($folder in 'Core', 'Providers', 'Public') {
        $folderPath = Join-Path -Path $ModuleRoot -ChildPath $folder
        foreach ($filePath in [System.IO.Directory]::GetFiles($folderPath, '*.ps1', $allFolders)) {
            $text = [System.IO.File]::ReadAllText($filePath)
            if ($text.IndexOf('Connection', [System.StringComparison]::Ordinal) -lt 0) { continue }
            foreach ($match in $pattern.Matches($text)) {
                $null = $names.Add($match.Groups[1].Value)
            }
        }
    }

    $sorted = [string[]]@($names | Sort-Object)
    if ($null -ne $cacheKey) {
        [System.AppDomain]::CurrentDomain.SetData($cacheKey, $sorted)
    }
    $sorted
}


function Get-TestConnectionWrite {
    <#
    .SYNOPSIS
    Lists the connection variables a piece of parsed code writes in script scope.

    .DESCRIPTION
    Finds the two forms a write takes: an assignment to $script:<name>, with or without a type
    in front, and a call of Set-Variable, New-Variable, Remove-Variable or Clear-Variable that
    names the variable and the Script scope as literals. A name that is computed cannot be
    read from the source and is not found.

    .PARAMETER Ast
    The parsed code: a file, a function or a script block.

    .PARAMETER ConnectionName
    The names of the connection variables, as Get-TestModuleConnectionName lists them.

    .EXAMPLE
    Get-TestConnectionWrite -Ast $functionAst -ConnectionName (Get-TestModuleConnectionName)

    Lists the connections the function assigns or removes.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The name of each connection variable the code writes, once, sorted.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast,

        [Parameter(Mandatory)]
        [string[]]$ConnectionName
    )

    # Walking a tree with a script block is slow, and most code holds neither form.
    $mayWrite = '\$script:\w*Connection\s*[-+]?=|\b(Set|New|Remove|Clear)-Variable\b'
    if ($Ast.Extent.Text -notmatch $mayWrite) { return }

    $variableCommands = 'Set-Variable', 'New-Variable', 'Remove-Variable', 'Clear-Variable'
    $nodes = $Ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -or
            $node -is [System.Management.Automation.Language.CommandAst]
        }, $true)

    $written = foreach ($node in $nodes) {
        if ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            $target = $node.Left
            while ($target -is [System.Management.Automation.Language.AttributedExpressionAst]) {
                $target = $target.Child
            }
            if ($target -is [System.Management.Automation.Language.VariableExpressionAst] -and
                $target.VariablePath.IsScript) {
                $name = $target.VariablePath.UserPath -replace '^script:', ''
                if ($ConnectionName -contains $name) { $name }
            }
            continue
        }

        if ($variableCommands -notcontains $node.GetCommandName()) { continue }
        $constants = @($node.FindAll({
                    param($child)
                    $child -is [System.Management.Automation.Language.StringConstantExpressionAst]
                }, $true) | ForEach-Object { $_.Value })
        if ($constants -notcontains 'Script') { continue }
        foreach ($constant in $constants) {
            if ($ConnectionName -contains $constant) { $constant }
        }
    }

    $written | Sort-Object -Unique
}


function Get-TestModuleConnectionGraph {
    <#
    .SYNOPSIS
    Reads from the module's source which functions can change a provider connection.

    .DESCRIPTION
    Parses every script under Core, Providers and Public. It finds the functions whose body
    writes a connection variable (Get-TestConnectionWrite), then the functions that call one of
    those, then the functions that call one of those, until no more are found. A call is a
    command in the body, or a string with a {0} placeholder that names the function once a
    provider's name is put in, which is how the shared dispatchers reach
    Disconnect-<Provider>Environment. A command whose name is computed any other way is not
    found.

    Only a function whose text names one of the functions looked for, outside a block comment,
    is walked, because walking all of them took eleven seconds. Get-TestModuleConnectionWriter
    turns the result into the commands that change a connection with a given set of mocks in
    place.

    .PARAMETER ModuleRoot
    The folder that holds the module. The default is the folder the loaded TestEnvironment
    module was imported from.

    .PARAMETER SourceAst
    The parsed scripts under Core, Providers and Public, from a caller that has parsed them
    already. Without it the function parses them itself.

    .EXAMPLE
    $graph = Get-TestModuleConnectionGraph -ModuleRoot $moduleRoot

    Reads the module's source once, for any number of Get-TestModuleConnectionWriter calls.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.ConnectionGraph. ConnectionName is the connection variables, Writer a
    table of the connections each function writes itself, and CalledBy a table that gives, for
    each function that can change a connection, the functions that call it.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.ConnectionGraph')]
    param(
        [Parameter()]
        [string]$ModuleRoot,

        [Parameter()]
        [System.Management.Automation.Language.ScriptBlockAst[]]$SourceAst
    )

    if (-not $ModuleRoot) {
        $ModuleRoot = (Get-Module -Name TestEnvironment).ModuleBase
    }

    $connectionNames = @(Get-TestModuleConnectionName -ModuleRoot $ModuleRoot)
    $providerRoot = Join-Path -Path $ModuleRoot -ChildPath 'Providers'
    $providers = @([System.IO.Directory]::GetDirectories($providerRoot) |
            ForEach-Object { [System.IO.Path]::GetFileName($_) })

    if (-not $SourceAst) {
        $allFolders = [System.IO.SearchOption]::AllDirectories
        $SourceAst = foreach ($folder in 'Core', 'Providers', 'Public') {
            $folderPath = Join-Path -Path $ModuleRoot -ChildPath $folder
            foreach ($filePath in [System.IO.Directory]::GetFiles($folderPath, '*.ps1', $allFolders)) {
                [System.Management.Automation.Language.Parser]::ParseFile($filePath, [ref]$null, [ref]$null)
            }
        }
    }

    # A module function is a statement of its file. Its text is kept without block comments,
    # which is where a function's help names the commands that call it.
    $functions = @{}
    $text = @{}
    foreach ($ast in $SourceAst) {
        foreach ($block in $ast.BeginBlock, $ast.ProcessBlock, $ast.EndBlock) {
            if ($null -eq $block) { continue }
            foreach ($statement in $block.Statements) {
                if ($statement -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { continue }
                $functions[$statement.Name] = $statement
                $text[$statement.Name] = [regex]::Replace($statement.Extent.Text, '(?s)<#.*?#>', '')
            }
        }
    }

    # The names in $Target that the function calls, by name or through a {0} string.
    $findCall = {
        param($Definition, [string[]]$Target)
        $nodes = $Definition.Body.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -or
                $node -is [System.Management.Automation.Language.StringConstantExpressionAst]
            }, $true)
        $called = foreach ($node in $nodes) {
            if ($node -is [System.Management.Automation.Language.CommandAst]) {
                $node.GetCommandName()
            } elseif ($node.Value.Contains('{0}')) {
                foreach ($provider in $providers) { $node.Value.Replace('{0}', $provider) }
            }
        }
        $called | Where-Object { $Target -contains $_ -and $_ -ne $Definition.Name } | Sort-Object -Unique
    }

    # A pattern for the text of a function that could call one of the names: the name itself,
    # or the name with a provider's name replaced by the placeholder.
    $newNeedle = {
        param([string[]]$Name)
        $forms = foreach ($item in $Name) {
            $item
            foreach ($provider in $providers) {
                if ($item.Contains($provider)) { $item.Replace($provider, '{0}') }
            }
        }
        $escaped = @($forms | Sort-Object -Unique | ForEach-Object { [regex]::Escape($_) })
        [regex]::new(($escaped -join '|'), [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }

    $writer = @{}
    foreach ($name in $functions.Keys) {
        $writes = @(Get-TestConnectionWrite -Ast $functions[$name].Body -ConnectionName $connectionNames)
        if ($writes.Count -gt 0) {
            $writer[$name] = $writes
        }
    }

    $known = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $frontier = @($writer.Keys)
    foreach ($name in $frontier) { $null = $known.Add($name) }
    while ($frontier.Count -gt 0) {
        $needle = & $newNeedle $frontier
        $frontier = @(
            foreach ($name in $functions.Keys) {
                if ($known.Contains($name) -or -not $needle.IsMatch($text[$name])) { continue }
                if (@(& $findCall $functions[$name] $frontier).Count -gt 0) { $name }
            }
        )
        foreach ($name in $frontier) { $null = $known.Add($name) }
    }

    $calledBy = @{}
    $knownNames = @($known)
    foreach ($name in $knownNames) {
        foreach ($callee in @(& $findCall $functions[$name] $knownNames)) {
            if (-not $calledBy.ContainsKey($callee)) {
                $calledBy[$callee] = [System.Collections.Generic.List[string]]::new()
            }
            $calledBy[$callee].Add($name)
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.ConnectionGraph'
        ConnectionName = $connectionNames
        Writer = $writer
        CalledBy = $calledBy
    }
}


function Get-TestModuleConnectionWriter {
    <#
    .SYNOPSIS
    Lists the module commands that can change a provider connection.

    .DESCRIPTION
    Starts from the functions that write a connection themselves and adds every function that
    calls one of them, and every function that calls one of those. A mocked function is left
    out and nothing is reached through it: a test file that mocks Clear-ADTestConnection can
    call Disconnect-ADEnvironment without the connection changing.

    .PARAMETER Graph
    What Get-TestModuleConnectionGraph read from the module's source.

    .PARAMETER Mocked
    The names of the module functions that are mocked where the commands are called.

    .EXAMPLE
    Get-TestModuleConnectionWriter -Graph $graph -Mocked 'Connect-OktaEnvironment'

    Lists the commands that change a connection in a test file that mocks the Okta connect.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The name of each command that can change a connection, once, sorted.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('TestEnvironment.Tests.ConnectionGraph')]
        [object]$Graph,

        [Parameter()]
        [string[]]$Mocked = @()
    )

    $found = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $queue = [System.Collections.Generic.Queue[string]]::new()
    foreach ($name in $Graph.Writer.Keys) {
        if ($Mocked -notcontains $name -and $found.Add($name)) {
            $queue.Enqueue($name)
        }
    }

    while ($queue.Count -gt 0) {
        $name = $queue.Dequeue()
        if (-not $Graph.CalledBy.ContainsKey($name)) { continue }
        foreach ($caller in $Graph.CalledBy[$name]) {
            if ($Mocked -notcontains $caller -and $found.Add($caller)) {
                $queue.Enqueue($caller)
            }
        }
    }

    $found | Sort-Object
}


function Get-TestConnectionChange {
    <#
    .SYNOPSIS
    Lists what a test file does that changes a provider connection in the module.

    .DESCRIPTION
    A test file changes a connection in two ways: it writes the variable itself, or it calls a
    module command that does. This emits one line for each: 'sets <name>' for a connection the
    file writes (Get-TestConnectionWrite), and 'calls <command>' for a command the file calls
    that can change one with the file's own mocks in place (Get-TestModuleConnectionWriter).
    A file that gives any line has to save and restore the connections.

    The mocks are read with Get-TestStubbedMock from CommandAst.ps1, which the caller
    dot-sources as well. A Mock anywhere in the file counts for the whole file.

    .PARAMETER Ast
    The parsed test file.

    .PARAMETER Graph
    What Get-TestModuleConnectionGraph read from the module's source.

    .EXAMPLE
    Get-TestConnectionChange -Ast $fileAst -Graph $graph

    Lists the ways the test file changes a connection.

    .INPUTS
    None.

    .OUTPUTS
    System.String. 'sets <name>' or 'calls <command>', once each, sets first, sorted.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast,

        [Parameter(Mandatory)]
        [PSTypeName('TestEnvironment.Tests.ConnectionGraph')]
        [object]$Graph
    )

    foreach ($name in @(Get-TestConnectionWrite -Ast $Ast -ConnectionName $Graph.ConnectionName)) {
        'sets {0}' -f $name
    }

    # Most test files name no command that changes a connection, and reading the text says so
    # without walking the tree.
    $candidates = @(Get-TestModuleConnectionWriter -Graph $Graph)
    $text = $Ast.Extent.Text
    $named = $false
    foreach ($candidate in $candidates) {
        if ($text.IndexOf($candidate, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $named = $true
            break
        }
    }
    if (-not $named) { return }

    $mocked = @(Get-TestStubbedMock -Ast $Ast -StubbedName $candidates)
    $writers = @(Get-TestModuleConnectionWriter -Graph $Graph -Mocked $mocked)
    $called = $Ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and
            $writers -contains $node.GetCommandName()
        }, $true) | ForEach-Object { $_.GetCommandName() } | Sort-Object -Unique
    foreach ($name in @($called)) {
        'calls {0}' -f $name
    }
}


function Save-TestModuleConnection {
    <#
    .SYNOPSIS
    Saves every provider connection held in the module's scope.

    .DESCRIPTION
    A suite that sets $script:EntraConnection or any other provider connection inside
    InModuleScope, or calls a command that does, changes the one module the whole run shares.
    The run is shuffled, so whatever the suite leaves there is met by a random suite after it.
    This reads the module-scope variables Get-TestModuleConnectionName lists, the connections
    the module's own source declares, so that Restore-TestModuleConnection can put back exactly
    what was there, including a connection that did not exist yet.

    It manages those and nothing else. Another module-scope variable whose name happens to end
    in Connection, such as a TestConnection a suite assigned inside InModuleScope, is neither
    saved nor restored: it is that suite's to clean up.

    .EXAMPLE
    $script:SavedModuleConnection = Save-TestModuleConnection

    Saves the connections in a test file's top-level BeforeAll.

    .INPUTS
    None.

    .OUTPUTS
    System.Collections.Hashtable. The value of each connection variable that exists, by name.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $module = Get-Module -Name TestEnvironment
    $names = @(Get-TestModuleConnectionName -ModuleRoot $module.ModuleBase)
    & $module {
        param($Names)
        $saved = @{}
        foreach ($variable in @(Get-Variable -Scope Script -Name $Names -ErrorAction Ignore)) {
            $saved[$variable.Name] = $variable.Value
        }
        $saved
    } $names
}


function Restore-TestModuleConnection {
    <#
    .SYNOPSIS
    Puts back the provider connections Save-TestModuleConnection saved.

    .DESCRIPTION
    Sets each saved connection variable in the module's scope to its saved value, and removes a
    connection the tests created that did not exist when the connections were saved. Like
    Save-TestModuleConnection it touches only the connections the module's source declares
    (Get-TestModuleConnectionName); any other module-scope variable is left as it is.

    .PARAMETER Saved
    The hashtable Save-TestModuleConnection returned.

    .EXAMPLE
    Restore-TestModuleConnection -Saved $script:SavedModuleConnection

    Restores the connections in a test file's top-level AfterAll.

    .INPUTS
    None.

    .OUTPUTS
    None.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Saved
    )

    $module = Get-Module -Name TestEnvironment
    $names = @(Get-TestModuleConnectionName -ModuleRoot $module.ModuleBase)
    & $module {
        param($Names, $Saved)
        foreach ($variable in @(Get-Variable -Scope Script -Name $Names -ErrorAction Ignore)) {
            if (-not $Saved.ContainsKey($variable.Name)) {
                Remove-Variable -Name $variable.Name -Scope Script
            }
        }
        foreach ($name in $Names) {
            if ($Saved.ContainsKey($name)) {
                Set-Variable -Name $name -Scope Script -Value $Saved[$name]
            }
        }
    } $names $Saved
}
