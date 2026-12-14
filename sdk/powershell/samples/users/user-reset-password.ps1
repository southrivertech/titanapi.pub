# Reset a native user's password to a new random password
#
# Prompts for the server name and username, generates a random password,
# sets it on the user and prints it so the admin can send it to the user.
#
# You must be logged in first (run ..\login.ps1), which sets $env:SRTAuthToken

if ([string]::IsNullOrEmpty($env:SRTAuthToken)) {
    Write-Host "Not logged in. Run login.ps1 first, aborting script"
    return
}

$serverName = Read-Host "Server name (use the servername or ""las"" for local admin)"
$userName = Read-Host "Username"
if ([string]::IsNullOrWhiteSpace($serverName) -or [string]::IsNullOrWhiteSpace($userName)) {
    Write-Host "Server name and username are required, aborting script"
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

$newPassword = New-RandomPassword -Length 16

# Set the user's password
$r = Start-UsrAction -ServerGuid $serverName -AuthGuid native -UserGuid $userName -byUserName -Action setpassword -Password $newPassword -AdminUrl localhost:31443
if (0 -ne $r.Result.ErrorCode) {
    Write-Host "Error: " $r.Result.ErrorCode - $r.Result.ErrorStr
    Write-Host "Password was not changed, aborting script"
    return
}

Write-Host "Password reset for user '$userName' on server '$serverName'"
Write-Host "New password: $newPassword"
Write-Host "Send this password to the user over a secure channel."
