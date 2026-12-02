# trace-test.ps1 - follow ONE request (Correlation ID) through API -> Inventory -> Worker
#   powershell -ExecutionPolicy Bypass -File .\trace-test.ps1
param(
    [string]$Api = "http://localhost:8080/api/v1",
    [string]$Email = "ahmadhkalleh@gmail.com",
    [string]$Password = "password",
    [int]$ProductId = 1,
    [string]$OutFile = "trace-result.txt"
)
$ErrorActionPreference = "Continue"
$cid = [guid]::NewGuid().ToString()

$login = Invoke-RestMethod -Method Post -Uri ($Api + "/auth/login") -ContentType "application/json" `
    -Body (@{ email = $Email; password = $Password } | ConvertTo-Json)
$token = $login.data.access_token
if (-not $token) { $token = $login.data.token }
if (-not $token) { $token = $login.access_token }
if (-not $token) { $token = $login.token }
if (-not $token) { Write-Host "ERROR: token not found"; exit 1 }

Write-Host "Sending one order with X-Correlation-ID = $cid"
$headers = @{ Authorization = ("Bearer " + $token); Accept = "application/json"; "X-Correlation-ID" = $cid }
$body = @{ items = @(@{ product_id = $ProductId; quantity = 1 }) } | ConvertTo-Json -Depth 5
$r = Invoke-WebRequest -Method Post -Uri ($Api + "/orders") -Headers $headers -ContentType "application/json" -Body $body -UseBasicParsing
$echo = $r.Headers["X-Correlation-ID"]
Write-Host "Order status: $($r.StatusCode) | ID echoed in the response header: $echo"

Write-Host "Waiting 10 seconds for the worker..."
Start-Sleep -Seconds 10

$events = @()
$names = @(& docker ps --format "{{.Names}}")
foreach ($n in $names) {
    $lines = @(& docker logs --since 10m $n 2>&1 | ForEach-Object { "$_" } | Where-Object { $_.Contains($cid) })
    foreach ($line in $lines) {
        $j = $null
        try { $j = $line | ConvertFrom-Json } catch { }
        $time = $null; $msg = $line; $svc = ""
        if ($j) {
            if ($j.extra -and $j.extra.timestamp) { $time = $j.extra.timestamp } elseif ($j.timestamp) { $time = $j.timestamp } elseif ($j.datetime) { $time = $j.datetime }
            if ($j.message) { $msg = $j.message }
            if ($j.extra -and $j.extra.service) { $svc = $j.extra.service } elseif ($j.service) { $svc = $j.service }
        }
        $sortKey = [datetime]::MinValue
        try { $sortKey = [datetime]$time } catch { }
        $events += New-Object PSObject -Property @{ Time = $sortKey; Container = $n; Service = $svc; Message = $msg }
    }
}
$events = @($events | Sort-Object Time)

$hasApi    = @($events | Where-Object { $_.Container -match "api" }).Count -gt 0
$hasInv    = @($events | Where-Object { $_.Container -match "inventory" }).Count -gt 0
$hasWorker = @($events | Where-Object { $_.Container -match "worker" }).Count -gt 0
if ($hasApi -and $hasInv -and $hasWorker) { $verdict = "PASS: the same ID appears in the API, the Inventory service and the Worker" }
else { $verdict = "INCOMPLETE: API=$hasApi Inventory=$hasInv Worker=$hasWorker (check container names / logging)" }

$out = @()
$out += "Correlation ID trace"
$out += "===================="
$out += "Correlation ID : $cid"
$out += "Order status   : $($r.StatusCode)"
$out += "Echoed header  : $echo"
$out += ""
$out += "Timeline (oldest first):"
foreach ($e in $events) {
    $out += ("  {0} | {1,-28} | {2} | {3}" -f $e.Time.ToString("HH:mm:ss.fff"), $e.Container, $e.Service, $e.Message)
}
$out += ""
$out += "Result: $verdict"
$text = $out -join "`r`n"
Set-Content -Path $OutFile -Value $text -Encoding UTF8
Write-Host ""
Write-Host $text
Write-Host ""
Write-Host "Saved to $OutFile"
