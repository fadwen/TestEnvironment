<#
.SYNOPSIS
Runs a script block in a runspace whose host answers confirmation prompts.

.DESCRIPTION
Dot-source this file to get Invoke-WithAnswer. A mock cannot answer the prompt of ShouldProcess, and
-WhatIf and -Confirm:$false both take the same way through every question, so neither shows what a
command does when a person answers No to one of them.
#>

if (-not ('TestEnvironmentAnsweringHost' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Security;

public class TestEnvironmentAnsweringUI : PSHostUserInterface {
    private readonly Queue<string> answers;
    public readonly List<string> Questions = new List<string>();
    public TestEnvironmentAnsweringUI(string[] answers) { this.answers = new Queue<string>(answers); }
    public override PSHostRawUserInterface RawUI { get { return null; } }
    public override int PromptForChoice(
        string caption, string message, Collection<ChoiceDescription> choices, int defaultChoice) {
        Questions.Add(message);
        if (answers.Count == 0) { throw new InvalidOperationException("No answer is left for: " + message); }
        string answer = answers.Dequeue();
        for (int i = 0; i < choices.Count; i++) {
            if (choices[i].Label.Replace("&", "") == answer) { return i; }
        }
        throw new InvalidOperationException("The prompt does not offer the answer " + answer);
    }
    public override Dictionary<string, PSObject> Prompt(
        string caption, string message, Collection<FieldDescription> descriptions) {
        throw new NotSupportedException(message);
    }
    public override PSCredential PromptForCredential(
        string caption, string message, string userName, string targetName) {
        throw new NotSupportedException(message);
    }
    public override PSCredential PromptForCredential(
        string caption, string message, string userName, string targetName,
        PSCredentialTypes allowedCredentialTypes, PSCredentialUIOptions options) {
        throw new NotSupportedException(message);
    }
    public override string ReadLine() { throw new NotSupportedException(); }
    public override SecureString ReadLineAsSecureString() { throw new NotSupportedException(); }
    public override void Write(string value) { }
    public override void Write(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value) { }
    public override void WriteLine(string value) { }
    public override void WriteErrorLine(string value) { }
    public override void WriteDebugLine(string message) { }
    public override void WriteVerboseLine(string message) { }
    public override void WriteWarningLine(string message) { }
    public override void WriteProgress(long sourceId, ProgressRecord record) { }
}

public class TestEnvironmentAnsweringHost : PSHost {
    private readonly Guid id = Guid.NewGuid();
    private readonly TestEnvironmentAnsweringUI ui;
    public TestEnvironmentAnsweringHost(string[] answers) { ui = new TestEnvironmentAnsweringUI(answers); }
    public override Guid InstanceId { get { return id; } }
    public override string Name { get { return "TestEnvironmentAnsweringHost"; } }
    public override Version Version { get { return new Version(1, 0); } }
    public override PSHostUserInterface UI { get { return ui; } }
    public override CultureInfo CurrentCulture { get { return CultureInfo.InvariantCulture; } }
    public override CultureInfo CurrentUICulture { get { return CultureInfo.InvariantCulture; } }
    public override void EnterNestedPrompt() { throw new NotSupportedException(); }
    public override void ExitNestedPrompt() { throw new NotSupportedException(); }
    public override void NotifyBeginApplication() { }
    public override void NotifyEndApplication() { }
    public override void SetShouldExit(int exitCode) { }
}
'@
}


function Invoke-WithAnswer {
    <#
    .SYNOPSIS
    Runs a script block and answers the confirmation prompts it meets.

    .DESCRIPTION
    Runs the script block in a runspace of its own, so nothing of the calling session is there: the
    block imports what it needs. Each prompt takes the next answer. An error that ends the block ends
    this function, and so does a prompt for which no answer is left.

    .PARAMETER ScriptBlock
    The code to run.

    .PARAMETER Answer
    The answers in order, as the prompt labels them: Yes, No, Yes to All or No to All.

    .PARAMETER Argument
    The arguments of the script block, by position.

    .EXAMPLE
    $run = Invoke-WithAnswer -Answer 'No' -ScriptBlock { Remove-Item -LiteralPath './a.txt' -Confirm }

    Answers the one question with No. $run.Question holds its text.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.AnsweredRun. Output is what the block wrote, and Question the text of each prompt.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.AnsweredRun')]
    param(
        [Parameter(Mandatory)]
        [scriptblock]$ScriptBlock,

        [Parameter(Mandatory)]
        [string[]]$Answer,

        [Parameter()]
        [object[]]$Argument = @()
    )

    $answeringHost = [TestEnvironmentAnsweringHost]::new($Answer)
    $runspace = [runspacefactory]::CreateRunspace($answeringHost)
    $shell = [powershell]::Create()
    try {
        $runspace.Open()
        $shell.Runspace = $runspace
        $null = $shell.AddScript($ScriptBlock.ToString())
        foreach ($item in $Argument) { $null = $shell.AddArgument($item) }
        $output = @($shell.Invoke())
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    } finally {
        $shell.Dispose()
        $runspace.Dispose()
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.AnsweredRun'
        Output = $output
        Question = @($answeringHost.UI.Questions)
    }
}
