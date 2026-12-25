function Copy-ADTestSeedData {
    <#
    .SYNOPSIS
    Copies the AD seed data to a new folder, keeping only the first rows of devices.

    .DESCRIPTION
    Copies every CSV file of the AD provider's Data folder into the destination, which is
    created, and keeps only the header and the first DeviceCount rows of ADDevices.csv. The
    other files are copied whole, so every person, group and record the data describes is
    still there.

    The AD steps and the verifier write or read four or five DNS records and a computer for
    every seeded device, and a mocked call costs about a millisecond, so a test that
    ran them over the whole data took seconds. A test that proves something about one device,
    or about the rules, gets the same answer from a few dozen. A test that has to prove a
    property of every device keeps the full data.

    The default of 40 rows holds the devices the AD suites name: the one at 10.214.10.11,
    every device of danj, mobile devices and a printer.

    .PARAMETER SourcePath
    The provider's Data folder, as Get-ADTestDataPath gives it.

    .PARAMETER DestinationPath
    The folder to create, usually under TestDrive. It must not exist.

    .PARAMETER DeviceCount
    How many device rows to keep, at least 1. A count larger than the file keeps every row.

    .EXAMPLE
    $smallPath = Join-Path -Path $TestDrive -ChildPath 'ADData'
    $small = Copy-ADTestSeedData -SourcePath $dataPath -DestinationPath $smallPath

    Makes a copy of the seed data with the first 40 devices and returns its path.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The full path of the destination folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$SourcePath,

        [Parameter(Mandatory)]
        [string]$DestinationPath,

        [ValidateRange(1, [int]::MaxValue)]
        [int]$DeviceCount = 40
    )

    $null = New-Item -Path $DestinationPath -ItemType Directory -ErrorAction Stop
    foreach ($file in @(Get-ChildItem -LiteralPath $SourcePath -Filter '*.csv' -File -ErrorAction Stop)) {
        $target = Join-Path -Path $DestinationPath -ChildPath $file.Name
        if ($file.Name -eq 'ADDevices.csv') {
            # Written back with the byte order mark the seed files carry.
            $lines = [System.IO.File]::ReadAllLines($file.FullName)
            $kept = [string[]]($lines | Select-Object -First ($DeviceCount + 1))
            [System.IO.File]::WriteAllLines($target, $kept, [System.Text.UTF8Encoding]::new($true))
        } else {
            Copy-Item -LiteralPath $file.FullName -Destination $target -ErrorAction Stop
        }
    }

    (Resolve-Path -LiteralPath $DestinationPath).ProviderPath
}
