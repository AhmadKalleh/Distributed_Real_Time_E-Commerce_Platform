# secrets-test.ps1 - make sure passwords and tokens never appear in any container log
#   powershell -ExecutionPolicy Bypass -File .\secrets-test.ps1
param(
    [string]$Api = "http://localhost:8080/api/v1",
    [string]$Email = "ahmadhkalleh@gmail.com",
    [string]$Password = "password",
    [int]$ProductId = 1,
    [string]$OutFile = "secrets-result.txt"
)
$ErrorActionPreference = "Continue"
$marker = "WrongPw-" + [guid]::NewGuid().ToString("N")

# 1) failed login with a unique fake password
try {
    Invoke-RestMethod -Method Post -Uri ($Api + "/auth/login") -ContentType "application/json" `
        -Body (@{ email = $Email; password = $marker } | ConvertTo-Json) | Out-Null
} catch { }

# 2) successful login, then authenticated calls
$login = Invoke-RestMethod -Method Post -Uri ($Api + "/auth/login") -ContentType "application/json" `
    -Body (@{ email = $Email; password = $Password } | ConvertTo-Json)
$token = $login.data.access_token
if (-not $token) { $token = $login.data.token }
if (-not $token) { $token = $login.access_token }
if (-not $token) { $token = $login.token }
if (-not $token) { Write-Host "ERROR: token not found"; exit 1 }
$headers = @{ Authorization = ("Bearer " + $token); Accept = "application/json" }
$body = @{ items = @(@{ product_id = $ProductId; quantity = 1 }) } | ConvertTo-Json -Depth 5
try { Invoke-RestMethod -Method Post -Uri ($Api + "/orders") -Headers $headers -ContentType "application/json" -Body $body | Out-Null } catch { }
try { Invoke-RestMethod -Method Get -Uri ($Api + "/orders") -Headers $headers | Out-Null } catch { }
Start-Sleep -Seconds 8

# 3) search every running container's recent logs
$patterns = @(
    @{ Name = "fake password used in the failed login"; Text = $marker },
    @{ Name = "the JWT token itself";                   Text = $token },
    @{ Name = "'Bearer ey...' header";                  Text = "Bearer ey" },
    @{ Name = "real password as a JSON field";          Text = ('"password":"' + $Password + '"') }
)
$names = @(& docker ps --format "{{.Names}}")
$total = 0
$out = @()
$out += "Secrets in logs test"
$out += "===================="
$out += "Containers searched: $($names.Count) (last 10 minutes of logs)"
$out += ""
foreach ($p in $patterns) {
    $hits = 0
    $where = @()
    foreach ($n in $names) {
        $c = @(& docker logs --since 10m $n 2>&1 | ForEach-Object { "$_" } | Where-Object { $_.Contains($p.Text) }).Count
        if ($c -gt 0) { $hits += $c; $where += "$n($c)" }
    }
    $total += $hits
    $line = "{0,-42}: {1} matches" -f $p.Name, $hits
    if ($where.Count -gt 0) { $line += "  -> " + ($where -join ", ") }
    $out += $line
}
$out += ""
if ($total -eq 0) { $out += "Result: PASS: no passwords or tokens found in any log" }
else { $out += "Result: FAIL: $total secret(s) found in logs" }
$text = $out -join "`r`n"
Set-Content -Path $OutFile -Value $text -Encoding UTF8
Write-Host $text
Write-Host ""
Write-Host "Saved to $OutFile"
