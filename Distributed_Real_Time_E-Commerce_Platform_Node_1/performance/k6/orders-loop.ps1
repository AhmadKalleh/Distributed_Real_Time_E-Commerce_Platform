# orders-loop.ps1 - send a series of orders (used to trigger the queue and error alerts)
#   powershell -ExecutionPolicy Bypass -File .\orders-loop.ps1 -Count 15 -DelaySeconds 0.5
param(
    [int]$Count = 15,
    [double]$DelaySeconds = 0.5,
    [string]$Api = "http://localhost:8080/api/v1",
    [string]$Email = "ahmadhkalleh@gmail.com",
    [string]$Password = "password",
    [int]$ProductId = 1
)
$ErrorActionPreference = "Continue"

$login = Invoke-RestMethod -Method Post -Uri ($Api + "/auth/login") -ContentType "application/json" `
    -Body (@{ email = $Email; password = $Password } | ConvertTo-Json)
$token = $login.data.access_token
if (-not $token) { $token = $login.data.token }
if (-not $token) { $token = $login.access_token }
if (-not $token) { $token = $login.token }
if (-not $token) { Write-Host "ERROR: token not found"; exit 1 }

$headers = @{ Authorization = ("Bearer " + $token); Accept = "application/json" }
$body = @{ items = @(@{ product_id = $ProductId; quantity = 1 }) } | ConvertTo-Json -Depth 5
$codes = @{}

for ($i = 1; $i -le $Count; $i++) {
    try {
        $r = Invoke-WebRequest -Method Post -Uri ($Api + "/orders") -Headers $headers -ContentType "application/json" -Body $body -UseBasicParsing
        $code = [int]$r.StatusCode
    } catch {
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode } else { $code = 0 }
    }
    if ($codes.ContainsKey($code)) { $codes[$code]++ } else { $codes[$code] = 1 }
    Start-Sleep -Milliseconds ([int]($DelaySeconds * 1000))
}

Write-Host "Sent $Count orders. Status codes:"
$codes.GetEnumerator() | Sort-Object Name | ForEach-Object { Write-Host ("  " + $_.Name + " : " + $_.Value) }
