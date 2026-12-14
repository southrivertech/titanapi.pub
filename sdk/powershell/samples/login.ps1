# Login to Titan server
# Prompts for the username and password instead of hard-coding them.

$credential = Get-Credential -Message "Enter Titan administrator credentials"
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
