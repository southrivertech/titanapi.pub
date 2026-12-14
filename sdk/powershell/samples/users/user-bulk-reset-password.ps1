# Reset the password of every native user on a server to a new random password
#
# Prompts for the server name, lists the native users on it, asks the admin to
# confirm, then sets a new random password for each user and prints the results
# in CSV format (username, email address, phone number, new password) so the
# admin can send each user their new password.
#
# You must be logged in first (run ..\login.ps1), which sets $env:SRTAuthToken
#
# Usage:
#   .\user-bulk-reset-password.ps1                        reset the passwords, print CSV to the console
#   .\user-bulk-reset-password.ps1 -OutFile .\reset.csv   reset the passwords, save the CSV to a new file
#   .\user-bulk-reset-password.ps1 -DryRun                do every step but do not change any password
#
# -OutFile will not overwrite an existing file, so a previous run's passwords are never lost.
# The file is made readable by you only before any password is written to it.
# The CSV contains every user's new password in plain text: keep it safe and delete it when done.

param(
    [switch]$DryRun,
    [string]$OutFile
)

if ($DryRun) {
    Write-Host "*** DRY RUN: no passwords will be changed ***"
    Write-Host ""
}

$adminUrl = "localhost:31443"
$sampleSize = 10

# 1. Make sure we are logged in
if ([string]::IsNullOrEmpty($env:SRTAuthToken)) {
    Write-Host "Not logged in. Run login.ps1 first, aborting script"
    return
}

# Check the output file up front so a bad path is caught before any work is done.
# (The file itself is created just before the passwords are reset.)
if ($OutFile) {
    $OutFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
    if (Test-Path -LiteralPath $OutFile) {
        Write-Host "Output file '$OutFile' already exists, choose a new file name, aborting script"
        return
    }
    $outDir = Split-Path -Parent $OutFile
    if (-not (Test-Path -LiteralPath $outDir -PathType Container)) {
        Write-Host "Folder '$outDir' for the output file does not exist, aborting script"
        return
    }
}

$serverName = (Read-Host "Server name").Trim()
if ([string]::IsNullOrWhiteSpace($serverName)) {
    Write-Host "Server name is required, aborting script"
    return
}

# "las" is the local admin server, not a server with users to reset
if ($serverName -eq "las") {
    Write-Host "'las' (local admin server) is not allowed, enter the name of a server, aborting script"
    return
}

# Generate a random password using a cryptographically secure random number generator.
# Look-alike characters (0/O, 1/l/I) are left out so the password is easy to read and type.
function New-RandomPassword {
    param([int]$Length = 16)

    $sets = @(
        'ABCDEFGHJKLMNPQRSTUVWXYZ',
        'abcdefghijkmnopqrstuvwxyz',
        '23456789',
        '!@#$%^&*-_=+?'
    )
    $all = -join $sets
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()

    # Random integer in [0, max) without modulo bias
    function Get-RandomIndex([int]$max) {
        $bytes = New-Object byte[] 4
        $limit = [uint32]::MaxValue - ([uint32]::MaxValue % [uint32]$max)
        do {
            $rng.GetBytes($bytes)
            $value = [System.BitConverter]::ToUInt32($bytes, 0)
        } while ($value -ge $limit)
        return [int]($value % [uint32]$max)
    }

    # At least one character from each set, then fill the rest from all sets
    $chars = New-Object System.Collections.Generic.List[char]
    foreach ($set in $sets) { $chars.Add($set[(Get-RandomIndex $set.Length)]) }
    while ($chars.Count -lt $Length) { $chars.Add($all[(Get-RandomIndex $all.Length)]) }

    # Shuffle so the guaranteed characters are not always at the start
    for ($i = $chars.Count - 1; $i -gt 0; $i--) {
        $j = Get-RandomIndex ($i + 1)
        $tmp = $chars[$i]; $chars[$i] = $chars[$j]; $chars[$j] = $tmp
    }

    $rng.Dispose()
    return -join $chars
}

# 2. Get the native users on the server, with their email address and phone number
$list = Get-UsrList -ServerGuid $serverName -AuthGuid native -AdminUrl $adminUrl
if (0 -ne $list.Result.ErrorCode) {
    Write-Host "Error: " $list.Result.ErrorCode - $list.Result.ErrorStr
    Write-Host "Could not get the user list for server '$serverName', aborting script"
    return
}

# The user list already includes each user's email address and mobile number,
# so no extra call per user is needed. UserList can be null when there are no
# users, so skip null entries and entries without a username.
$users = New-Object System.Collections.Generic.List[object]
foreach ($user in $list.Response.UserList) {
    if ($null -eq $user -or [string]::IsNullOrWhiteSpace($user.UserName)) { continue }
    $users.Add([pscustomobject]@{
        UserName     = $user.UserName
        EmailAddress = $user.EmailAddress
        PhoneNumber  = $user.MobileNumber
    })
}

if ($users.Count -eq 0) {
    Write-Host "No native users found on server '$serverName', nothing to do"
    return
}

# 3. Tell the admin what is about to happen and show a sample of the first users
#    (only a sample, so the output stays manageable on servers with thousands of users)
$sample = @($users | Select-Object -First $sampleSize)
Write-Host ""
Write-Host "This script will reset the password for all $($users.Count) users on the server '$serverName'."
Write-Host "Here is a sample of the first $($sample.Count) users:"
$sample | Format-Table -AutoSize | Out-Host

if ($DryRun) {
    $answer = Read-Host "DRY RUN: type YES to continue (no passwords will be changed)"
} else {
    $answer = Read-Host "Type YES to reset all $($users.Count) passwords"
}
if ($answer -cne "YES") {
    Write-Host "No passwords were changed, aborting script"
    return
}

# Each result is written out as soon as that user's password has been reset
# (to the output file, flushed line by line, or to the console), so if the
# script is interrupted the passwords already set are never lost.
$csvHeader = '"UserName","EmailAddress","PhoneNumber","NewPassword"'
# Windows PowerShell 5.1 ("Desktop") only runs on Windows; PowerShell 7 sets $IsWindows
$onWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows

# The output file holds plain text passwords, so make it readable by the current user only.
# Throws if the permissions cannot be set.
function Set-OwnerOnlyAccess([string]$Path) {
    if ($onWindows) {
        # Remove inherited permissions and allow only the current user
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = Get-Acl -LiteralPath $Path
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($rule in @($acl.Access)) { [void]$acl.RemoveAccessRuleAll($rule) }
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'FullControl', 'Allow')))
        Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop

        # Check it worked: the only access rule must be for the current user
        $rules = @((Get-Acl -LiteralPath $Path).Access)
        $mine = @($rules | Where-Object { $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]) -eq $me })
        if ($rules.Count -ne 1 -or $mine.Count -ne 1) {
            throw "could not restrict access to the current user only"
        }
    } else {
        # Linux / macOS: owner read/write only
        chmod 600 -- $Path
        if ($LASTEXITCODE -ne 0) { throw "chmod 600 failed" }
    }
}

$writer = $null
$stream = $null
if ($OutFile) {
    # CreateNew refuses to overwrite a file, even one created since the check at the start.
    # This runs before any password is changed, so passwords are never reset without somewhere to save them.
    #
    # No other process may open the file before it is locked down, because a handle opened
    # before the permissions change keeps working afterwards:
    #  - Windows: FileShare.None stops anyone else opening the file while the script has it open.
    #  - Linux/macOS: FileShare is only advisory, so the file is created owner-only (600) from the
    #    start where .NET supports it (PowerShell 7.3+); older versions fall back to chmod below.
    try {
        $fsOptionsType = 'System.IO.FileStreamOptions' -as [type]
        if (-not $onWindows -and $fsOptionsType -and $fsOptionsType.GetProperty('UnixCreateMode')) {
            $fsOptions = New-Object System.IO.FileStreamOptions
            $fsOptions.Mode   = [System.IO.FileMode]::CreateNew
            $fsOptions.Access = [System.IO.FileAccess]::Write
            $fsOptions.Share  = [System.IO.FileShare]::None
            $fsOptions.UnixCreateMode = [System.IO.UnixFileMode]'UserRead, UserWrite'
            $stream = New-Object System.IO.FileStream($OutFile, $fsOptions)
        } else {
            $stream = New-Object System.IO.FileStream($OutFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        }
    } catch {
        Write-Host "Cannot create output file '$OutFile': $($_.Exception.Message)"
        Write-Host "No passwords were changed, aborting script"
        return
    }
    # Lock the file down while it is still empty, before any password is written to it
    try {
        Set-OwnerOnlyAccess $OutFile
        $writer = New-Object System.IO.StreamWriter($stream, (New-Object System.Text.UTF8Encoding($true)))
        $writer.AutoFlush = $true
        $writer.WriteLine($csvHeader)
    } catch {
        if ($writer) { $writer.Dispose() } else { $stream.Dispose() }
        Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue
        Write-Host "Cannot make output file '$OutFile' private to you: $($_.Exception.Message)"
        Write-Host "No passwords were changed, aborting script"
        return
    }
} else {
    Write-Host ""
    Write-Host $csvHeader
}

# 4. Reset each user's password to a new random value
$saved = 0
$failed = New-Object System.Collections.Generic.List[object]
$done = 0
$writeFailed = $false
try {
    foreach ($u in $users) {
        Write-Progress -Activity "Resetting passwords" -Status $u.UserName -PercentComplete ($done * 100 / $users.Count)
        $done++
        $newPassword = New-RandomPassword -Length 16
        if (-not $DryRun) {
            $r = Start-UsrAction -ServerGuid $serverName -AuthGuid native -UserGuid $u.UserName -byUserName -Action setpassword -Password $newPassword -AdminUrl $adminUrl
            if (0 -ne $r.Result.ErrorCode) {
                $failed.Add([pscustomobject]@{ UserName = $u.UserName; Error = "$($r.Result.ErrorCode) - $($r.Result.ErrorStr)" })
                continue
            }
        }

        # The data row is always the last line: PowerShell 5.1 also outputs a #TYPE line
        # (-NoTypeInformation would remove it, but PowerShell 7 warns that it is obsolete)
        $line = [pscustomobject]@{
            UserName     = $u.UserName
            EmailAddress = $u.EmailAddress
            PhoneNumber  = $u.PhoneNumber
            NewPassword  = $newPassword
        } | ConvertTo-Csv | Select-Object -Last 1

        if ($writer) {
            try {
                $writer.WriteLine($line)
            } catch {
                # Could not save this password: show it so it is not lost, and stop resetting
                Write-Warning "Could not write to '$OutFile': $($_.Exception.Message)"
                Write-Host "The password below WAS changed but could not be saved to the file:"
                Write-Host $csvHeader
                Write-Host $line
                $saved++
                $writeFailed = $true
                break
            }
        } else {
            Write-Host $line
        }
        $saved++
    }
} finally {
    # Runs even if the script is stopped with Ctrl+C, so everything written so far is kept
    Write-Progress -Activity "Resetting passwords" -Completed
    if ($writer) { $writer.Dispose() }
}

Write-Host ""
if ($writeFailed) {
    Write-Host "Stopped after $done of $($users.Count) users because the output file could not be written."
    Write-Host "The passwords that were changed are in '$OutFile' and above."
}
if ($DryRun) {
    Write-Host "*** DRY RUN: no passwords were changed. $saved passwords were generated but not set. ***"
} else {
    Write-Host "Reset $saved of $($users.Count) passwords."
}
if ($OutFile -and -not $writeFailed) {
    Write-Host "Results saved to '$OutFile'"
}

if ($failed.Count -gt 0) {
    Write-Host ""
    Write-Host "The password was NOT changed for these $($failed.Count) users:"
    $failed | Format-Table -AutoSize | Out-Host
}
