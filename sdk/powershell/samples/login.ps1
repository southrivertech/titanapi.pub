# Login to Titan server
# Prompts for the username and password instead of hard-coding them.

# Prompt in the console. Get-Credential opens a separate dialog in Windows PowerShell 5.1, and from a plain
# PowerShell window that dialog can open behind other windows where it cannot be reached.
$adminUser = Read-Host "Titan administrator username"
$credential = $null
if (-not [string]::IsNullOrWhiteSpace($adminUser)) {
    $credential = New-Object System.Management.Automation.PSCredential($adminUser.Trim(), (Read-Host "Password" -AsSecureString))
}
if ($null -eq $credential) {
    Write-Host "Login cancelled"
    return
}

$userName = $credential.UserName
$passWord = $credential.GetNetworkCredential().Password

$login = Invoke-Login -UserName $userName -PassWord $passWord -AdminUrl localhost:31443
$passWord = $null

if (0 -eq $login.Result.ErrorCode) {
    $env:SRTAuthToken = $login.Response.SessionInfo.BearerToken
    Write-Host "Logged in successfully"
} else {
    Write-Host "Error: " $login.Result.ErrorCode - $login.Result.ErrorStr
}
