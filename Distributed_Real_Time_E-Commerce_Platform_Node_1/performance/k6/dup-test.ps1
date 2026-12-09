# dup-test.ps1  -  Duplicate email delivery test (3 workers)
#
# Idea: put the SAME notification messages into the queue several times while the workers are
# stopped, then start 3 workers at once. Without protection every copy becomes an email.
# With idempotency (Redis sent + lock keys) only one email per notification is sent.
#
# Run from the project folder that contains docker-compose.yml:
#   powershell -ExecutionPolicy Bypass -File .\dup-test.ps1 -Label "BEFORE (no idempotency)" -OutFile dup-before.txt
#   powershell -ExecutionPolicy Bypass -File .\dup-test.ps1 -Label "AFTER (idempotency ON)" -OutFile dup-after.txt

param(
    [string]$Label        = "AFTER (idempotency ON)",
    [string]$OutFile      = "dup-result.txt",
    [int]$Copies          = 5,
    [string]$Api          = "http://localhost:8080/api/v1",
    [string]$Rmq          = "http://localhost:15672",
    [string]$Mailpit      = "http://localhost:8025",
    [string]$RmqUser      = "ecommerce",
    [string]$RmqPass      = "ecommerce-local-pass",
    [string]$Email        = "ahmadhkalleh@gmail.com",
    [string]$Password     = "password",
    [int]$ProductId       = 1,
    [int]$Workers         = 3,
    [string]$RedisService = "redis"
)

$ErrorActionPreference = "Continue"

# ---- RabbitMQ management API through curl.exe (avoids the %2F problem in Windows PowerShell) ----
function Rmq-Call([string]$Method, [string]$Path, $Body) {
    $curlArgs = @("-s", "-u", ($RmqUser + ":" + $RmqPass), "-X", $Method, "-H", "content-type: application/json")
    $tmp = $null
    if ($Body -ne $null) {
        $tmp = [System.IO.Path]::GetTempFileName()
        $json = $Body | ConvertTo-Json -Depth 20 -Compress
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        $curlArgs += @("-d", ("@" + $tmp))
    }
    $curlArgs += ($Rmq + $Path)
    $out = & curl.exe @curlArgs
    if ($tmp) { Remove-Item $tmp -Force }
    if ($out) { return (($out -join "`n") | ConvertFrom-Json) }
}

function Peek-Queue([int]$Count) {
    $b = @{ count = $Count; ackmode = "ack_requeue_true"; encoding = "auto"; truncate = 50000 }
    return @(Rmq-Call "POST" "/api/queues/%2F/notification.email/get" $b)
}

# ---- 1) Reset state (Queue, Mailpit, Redis notification keys) and stop the workers ----
Write-Host "1) Reset queue + Mailpit + Redis notification keys, stop workers..."
Rmq-Call "DELETE" "/api/queues/%2F/notification.email/contents" $null | Out-Null
& curl.exe -s -X DELETE ($Mailpit + "/api/v1/messages") | Out-Null
& docker compose stop worker-email 2>&1 | Out-Null

# Delete only notification:email:* keys in Redis (safer than FLUSHDB so sessions/tokens remain intact)
$redisKeys = @(& docker compose exec -T $RedisService redis-cli --scan --pattern "notification:email:*" 2>$null | Where-Object { $_ -and $_.Trim() -ne "" })
if ($redisKeys.Count -gt 0) {
    $redisKeys | & docker compose exec -T $RedisService redis-cli -x DEL 2>&1 | Out-Null
    Write-Host "   Cleared $($redisKeys.Count) Redis key(s) matching notification:email:*"
} else {
    Write-Host "   No existing notification:email:* keys found in Redis."
}
Start-Sleep -Seconds 2

# ---- 2) Place ONE order (creates 2 notifications: customer + admin) ----
Write-Host "2) Place one order..."
$login = Invoke-RestMethod -Method Post -Uri ($Api + "/auth/login") -ContentType "application/json" `
    -Body (@{ email = $Email; password = $Password } | ConvertTo-Json)
$token = $login.data.access_token
if (-not $token) { $token = $login.data.token }
if (-not $token) { $token = $login.access_token }
if (-not $token) { $token = $login.token }
if (-not $token) { Write-Host "ERROR: token not found in login response"; exit 1 }
$headers = @{ Authorization = ("Bearer " + $token); Accept = "application/json" }
$orderBody = @{ items = @(@{ product_id = $ProductId; quantity = 1 }) } | ConvertTo-Json -Depth 5
try {
    Invoke-RestMethod -Method Post -Uri ($Api + "/orders") -Headers $headers -ContentType "application/json" -Body $orderBody | Out-Null
} catch {
    Write-Host ("ERROR: order failed: " + $_.Exception.Message)
    exit 1
}

# ---- 3) Read the 2 original messages (requeued, not consumed) ----
Write-Host "3) Read the original messages from the queue..."
$msgs = @()
for ($i = 0; $i -lt 20; $i++) {
    $msgs = Peek-Queue 10
    if ($msgs.Count -ge 2) { break }
    Start-Sleep -Seconds 1
}
if ($msgs.Count -lt 2) { Write-Host "ERROR: expected 2 messages in notification.email, found $($msgs.Count)"; exit 1 }
$originals = @($msgs | Select-Object -First 2)

# ---- 4) Publish duplicates (same payload + properties) ----
Write-Host "4) Publish $Copies duplicate copies of each message..."
$duplicates = 0
foreach ($m in $originals) {
    $ex = $m.exchange
    if (-not $ex) { $ex = "amq.default" }
    for ($i = 0; $i -lt $Copies; $i++) {
        $pub = @{ properties = $m.properties; routing_key = $m.routing_key; payload = $m.payload; payload_encoding = $m.payload_encoding }
        $r = Rmq-Call "POST" ("/api/exchanges/%2F/" + $ex + "/publish") $pub
        if ($r.routed -ne $true) { Write-Host "ERROR: duplicate was not routed"; exit 1 }
        $duplicates++
    }
}
$queued = (Peek-Queue 200).Count
Write-Host "   Messages waiting in the queue: $queued (2 originals + $duplicates duplicates)"

# ---- 5) Start the workers all at once and wait until the queue is empty ----
Write-Host "5) Start $Workers workers and wait for the queue to drain..."
& docker compose up -d --scale ("worker-email=" + $Workers) 2>&1 | Out-Null
$zeroInARow = 0
$maxConsumers = 0
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Seconds 3
    $q = Rmq-Call "GET" "/api/queues/%2F/notification.email" $null
    if ($q.consumers -gt $maxConsumers) { $maxConsumers = $q.consumers }
    if ($q.messages -eq 0) { $zeroInARow++ } else { $zeroInARow = 0 }
    if ($zeroInARow -ge 2) { break }
}
Start-Sleep -Seconds 6

# ---- 6) Collect the numbers ----
$actual = (Invoke-RestMethod -Uri ($Mailpit + "/api/v1/messages")).total
$skipped = @(& docker compose logs worker-email --no-log-prefix --since 10m 2>$null | Select-String "already sent").Count
$expectedWith = 2
$expectedWithout = 2 + $duplicates

if ($actual -eq $expectedWith) { $verdict = "PASS: no duplicate emails ($duplicates duplicate messages were suppressed)" }
elseif ($actual -gt $expectedWith) { $verdict = "DUPLICATES DELIVERED: " + ($actual - $expectedWith) + " extra emails were sent" }
else { $verdict = "MISSING EMAILS: fewer than the expected $expectedWith (wait and recount in Mailpit)" }

$lines = @()
$lines += "Duplicate Delivery Test: $Label"
$lines += "================================================"
$lines += "Workers running                          : $maxConsumers consumers on notification.email"
$lines += "Original messages (1 order x 2 emails)   : 2"
$lines += "Duplicate copies published               : $duplicates ($Copies per message)"
$lines += "Messages queued before workers started   : $queued"
$lines += ""
$lines += "Emails received in Mailpit (actual)      : $actual"
$lines += "Expected WITH idempotency                : $expectedWith"
$lines += "Expected WITHOUT idempotency             : $expectedWithout"
$lines += "Duplicates skipped (worker log lines)    : $skipped"
$lines += ""
$lines += "Result: $verdict"
$text = $lines -join "`r`n"
Set-Content -Path $OutFile -Value $text -Encoding UTF8
Write-Host ""
Write-Host $text
Write-Host ""
Write-Host "Saved to $OutFile"
