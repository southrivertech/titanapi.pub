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

$userList = @($list.Response.UserList)
$users = New-Object System.Collections.Generic.List[object]
foreach ($user in $userList) {
    Write-Progress -Activity "Reading user details" -Status $user.UserName -PercentComplete ($users.Count * 100 / [math]::Max($userList.Count, 1))
    $upr = Get-UsrParam -ServerGuid $serverName -AuthGuid native -UserGuid $user.UserName -byUserName -AdminUrl $adminUrl
    if (0 -ne $upr.Result.ErrorCode) {
        Write-Warning "Could not read details for user '$($user.UserName)': $($upr.Result.ErrorStr)"
    }
    $users.Add([pscustomobject]@{
        UserName     = $user.UserName
        EmailAddress = $upr.Response.General.EmailAddress
        PhoneNumber  = $upr.Response.General.MobileNumber
    })
}
Write-Progress -Activity "Reading user details" -Completed

if ($users.Count -eq 0) {
    Write-Host "No native users found on server '$serverName', nothing to do"
    return
}

# 3. Tell the admin what is about to happen and show a sample of the first users
#    (only a sample, so the output stays manageable on servers with thousands of users)
$sample = $users | Select-Object -First $sampleSize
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

# Create the output file now, before any password is changed, so passwords are
# never reset without somewhere to save them
if ($OutFile) {
    try {
        New-Item -ItemType File -Path $OutFile -ErrorAction Stop | Out-Null
    } catch {
        Write-Host "Cannot create output file '$OutFile': $($_.Exception.Message)"
        Write-Host "No passwords were changed, aborting script"
        return
    }
}

# 4. Reset each user's password to a new random value
$results = New-Object System.Collections.Generic.List[object]
$failed = New-Object System.Collections.Generic.List[object]
$done = 0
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
    $results.Add([pscustomobject]@{
        UserName     = $u.UserName
        EmailAddress = $u.EmailAddress
        PhoneNumber  = $u.PhoneNumber
        NewPassword  = $newPassword
    })
}
Write-Progress -Activity "Resetting passwords" -Completed

# Output the results in CSV format
Write-Host ""
if ($DryRun) {
    Write-Host "*** DRY RUN: no passwords were changed. These are the $($results.Count) passwords that would have been set: ***"
} else {
    Write-Host "Reset $($results.Count) of $($users.Count) passwords."
}

$savedToFile = $false
if ($OutFile) {
    try {
        $results | Export-Csv -LiteralPath $OutFile -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
        $savedToFile = $true
        Write-Host "Results saved to '$OutFile'"
    } catch {
        # Never lose the new passwords: fall back to printing them
        Write-Warning "Could not write '$OutFile': $($_.Exception.Message). Printing the results instead."
    }
}
if (-not $savedToFile) {
    Write-Host ""
    $results | ConvertTo-Csv -NoTypeInformation | ForEach-Object { Write-Host $_ }
}

if ($failed.Count -gt 0) {
    Write-Host ""
    Write-Host "The password was NOT changed for these $($failed.Count) users:"
    $failed | Format-Table -AutoSize | Out-Host
}
