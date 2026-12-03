function Get-TestCsvFieldCountMismatch {
    <#
    .SYNOPSIS
    Finds the rows of a CSV file whose field count differs from its header's.

    .DESCRIPTION
    Import-Csv says nothing about a row with the wrong number of fields. A row one field short
    gets $null for its last column and every value after the gap moves one column left; a row
    one field long has its extra value dropped. Either way each value lands under the wrong
    name, and a seed step reads the wrong thing without an error.

    This reads the file with a quote-aware parser, counts the fields of the header and of every
    row, and emits one object for each row whose count differs. A file whose rows all match
    emits nothing. TextFieldParser ships with .NET Framework 4.x and with .NET, so the same
    code runs on Windows PowerShell 5.1 and PowerShell 7.

    .PARAMETER LiteralPath
    The CSV file to read. The first line is the header.

    .EXAMPLE
    Get-TestCsvFieldCountMismatch -LiteralPath $csvPath

    Emits each row of the file whose field count differs from the header's.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.CsvFieldCountMismatch. Line is the row's line number in the file,
    Expected the header's field count and Actual the row's.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.CsvFieldCountMismatch')]
    param(
        [Parameter(Mandatory)]
        [string]$LiteralPath
    )

    Add-Type -AssemblyName Microsoft.VisualBasic
    $fullPath = Convert-Path -LiteralPath $LiteralPath
    $parser = $null
    try {
        $parser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new($fullPath, [System.Text.Encoding]::UTF8)
        $parser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
        $parser.SetDelimiters(',')
        $parser.HasFieldsEnclosedInQuotes = $true

        $expected = @($parser.ReadFields()).Count
        while (-not $parser.EndOfData) {
            # LineNumber is the line the next read starts on, so it is taken before the read.
            $line = $parser.LineNumber
            $actual = @($parser.ReadFields()).Count
            if ($actual -ne $expected) {
                [PSCustomObject]@{
                    PSTypeName = 'TestEnvironment.Tests.CsvFieldCountMismatch'
                    Line = $line
                    Expected = $expected
                    Actual = $actual
                }
            }
        }
    } finally {
        if ($null -ne $parser) {
            $parser.Dispose()
        }
    }
}
