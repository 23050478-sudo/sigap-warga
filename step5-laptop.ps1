# Step 5 - PHPStan (Larastan) dan SonarQube untuk SIGAP WARGA (tanpa Docker)
# Unduhan (sekali saja) ke C:\qa-tools: JDK 21, SonarQube Community Build, SonarScanner CLI
# Jalankan dari folder project (yang berisi artisan):
#   powershell -ExecutionPolicy Bypass -File .\step5-laptop.ps1
# Hasil disimpan di folder qa-step5\

$ErrorActionPreference = 'Continue'
$proj = (Get-Location).Path
if (-not (Test-Path "$proj\artisan")) { Write-Host "Jalankan skrip ini dari folder project SIGAP WARGA (yang ada file artisan)." -ForegroundColor Red; exit 1 }
$out = Join-Path $proj 'qa-step5'
New-Item -ItemType Directory -Force -Path $out | Out-Null
"php: $(php -r 'echo PHP_VERSION;')" | Out-File "$out\environment.txt"
"composer: $(composer --version 2>$null)" | Out-File "$out\environment.txt" -Append

# ---------------- 1. PHPStan + Larastan ----------------
Write-Host "`n[1/2] PHPStan + Larastan" -ForegroundColor Cyan
if (-not (Test-Path "$proj\vendor\larastan")) {
    composer require --dev "larastan/larastan:^3.0" --no-interaction -W 2>&1 | Tee-Object "$out\composer-larastan.txt"
}
@"
includes:
    - vendor/larastan/larastan/extension.neon
parameters:
    level: 5
    paths:
        - app
        - routes
    tmpDir: qa-step5/phpstan-tmp
"@ | Out-File -Encoding ascii "$proj\phpstan.neon"

$sw = [Diagnostics.Stopwatch]::StartNew()
php vendor\bin\phpstan analyse --memory-limit=2G --no-progress --error-format=json 2>$null | Out-File -Encoding utf8 "$out\phpstan.json"
php vendor\bin\phpstan analyse --memory-limit=2G --no-progress --error-format=table 2>&1 | Tee-Object "$out\phpstan.txt"
$sw.Stop(); "durasi_detik: $([int]$sw.Elapsed.TotalSeconds)" | Out-File "$out\phpstan-durasi.txt"

# ---------------- 2. SonarQube (tanpa Docker) ----------------
Write-Host "`n[2/2] SonarQube" -ForegroundColor Cyan
$ProgressPreference = 'SilentlyContinue'
$tools = 'C:\qa-tools'
New-Item -ItemType Directory -Force -Path $tools | Out-Null
$sqVer = '26.11.0.134175'; $scVer = '8.3.1.16491'
$sq = "$tools\sonarqube-$sqVer"; $jdk = "$tools\jdk21"; $sc = "$tools\sonar-scanner-$scVer-windows-x64"
if (-not (Test-Path $jdk)) {
    Write-Host "Mengunduh JDK 21 (Temurin)..."
    Invoke-WebRequest 'https://api.adoptium.net/v3/binary/latest/21/ga/windows/x64/jdk/hotspot/normal/eclipse' -OutFile "$tools\jdk21.zip"
    tar -xf "$tools\jdk21.zip" -C $tools
    $d = Get-ChildItem $tools -Directory | Where-Object { $_.Name -like 'jdk-21*' } | Select-Object -First 1
    Rename-Item $d.FullName $jdk
}
if (-not (Test-Path $sq)) {
    Write-Host "Mengunduh SonarQube Community Build $sqVer (sekitar 900 MB)..."
    Invoke-WebRequest "https://binaries.sonarsource.com/Distribution/sonarqube/sonarqube-$sqVer.zip" -OutFile "$tools\sonarqube.zip"
    tar -xf "$tools\sonarqube.zip" -C $tools
}
if (-not (Test-Path $sc)) {
    Write-Host "Mengunduh SonarScanner CLI $scVer..."
    Invoke-WebRequest "https://binaries.sonarsource.com/Distribution/sonar-scanner-cli/sonar-scanner-cli-$scVer-windows-x64.zip" -OutFile "$tools\scanner.zip"
    tar -xf "$tools\scanner.zip" -C $tools
}
"sonarqube: $sqVer; scanner: $scVer; java: $(& "$jdk\bin\java.exe" -version 2>&1 | Select-Object -First 1)" | Out-File "$out\environment.txt" -Append

$sonar = 'http://localhost:9000'
$adminPass = 'SigapQa2026!Sonar'
try { $st = (Invoke-RestMethod "$sonar/api/system/status").status } catch { $st = 'DOWN' }
if ($st -ne 'UP') {
    $env:SONAR_JAVA_PATH = "$jdk\bin\java.exe"
    Start-Process -FilePath "$sq\bin\windows-x86-64\StartSonar.bat" -WorkingDirectory "$sq\bin\windows-x86-64"
}
Write-Host "Menunggu SonarQube siap (bisa 2-5 menit, jendela StartSonar jangan ditutup)..."
for ($i = 0; $i -lt 120; $i++) {
    try { $st = (Invoke-RestMethod "$sonar/api/system/status").status } catch { $st = 'DOWN' }
    if ($st -eq 'UP') { break }; Start-Sleep 5
}
if ($st -ne 'UP') { Write-Host "SonarQube tidak siap. Lihat log di $sq\logs" -ForegroundColor Red; exit 1 }

function Hdr($u, $p) { @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${u}:${p}")) } }
# Ganti password default admin/admin (wajib di SonarQube baru)
try { Invoke-RestMethod -Method Post "$sonar/api/users/change_password?login=admin&previousPassword=admin&password=$([uri]::EscapeDataString($adminPass))" -Headers (Hdr 'admin' 'admin') | Out-Null } catch {}
$h = Hdr 'admin' $adminPass
try { Invoke-RestMethod -Method Post "$sonar/api/projects/create?project=sigap-warga&name=SIGAP%20WARGA" -Headers $h | Out-Null } catch {}
try { Invoke-RestMethod -Method Post "$sonar/api/user_tokens/revoke?name=sigap-qa" -Headers $h | Out-Null } catch {}
$token = (Invoke-RestMethod -Method Post "$sonar/api/user_tokens/generate?name=sigap-qa" -Headers $h).token

Set-Location $proj
$sw = [Diagnostics.Stopwatch]::StartNew()
& "$sc\bin\sonar-scanner.bat" `
  "-Dsonar.host.url=$sonar" "-Dsonar.token=$token" `
  "-Dsonar.projectKey=sigap-warga" "-Dsonar.projectName=SIGAP WARGA" `
  "-Dsonar.sources=app,routes,config,database,resources" `
  "-Dsonar.exclusions=vendor/**,node_modules/**,public/build/**,storage/**,bootstrap/cache/**,qa-step5/**" `
  "-Dsonar.sourceEncoding=UTF-8" "-Dsonar.scm.disabled=true" 2>&1 | Tee-Object "$out\sonar-scanner.txt"
$sw.Stop(); "durasi_detik: $([int]$sw.Elapsed.TotalSeconds)" | Out-File "$out\sonar-durasi.txt"

Write-Host "Menunggu SonarQube memproses hasil..."
for ($i = 0; $i -lt 60; $i++) {
    $q = Invoke-RestMethod "$sonar/api/ce/component?component=sigap-warga" -Headers $h
    if (-not $q.queue -or $q.queue.Count -eq 0) { break }; Start-Sleep 5
}
$m = 'bugs,vulnerabilities,code_smells,security_hotspots,coverage,duplicated_lines_density,ncloc,files,reliability_rating,security_rating,sqale_rating,sqale_index,alert_status'
Invoke-RestMethod "$sonar/api/measures/component?component=sigap-warga&metricKeys=$m" -Headers $h | ConvertTo-Json -Depth 8 | Out-File -Encoding utf8 "$out\sonar-measures.json"
Invoke-RestMethod "$sonar/api/qualitygates/project_status?projectKey=sigap-warga" -Headers $h | ConvertTo-Json -Depth 8 | Out-File -Encoding utf8 "$out\sonar-qualitygate.json"
$all = @(); $p = 1
do {
    $r = Invoke-RestMethod "$sonar/api/issues/search?componentKeys=sigap-warga&ps=500&p=$p" -Headers $h
    $all += $r.issues; $p++
} while ($all.Count -lt $r.total -and $p -le 20)
$all | ConvertTo-Json -Depth 8 | Out-File -Encoding utf8 "$out\sonar-issues.json"
Invoke-RestMethod "$sonar/api/hotspots/search?project=sigap-warga&ps=500" -Headers $h | ConvertTo-Json -Depth 8 | Out-File -Encoding utf8 "$out\sonar-hotspots.json"

Write-Host "`nSelesai. Hasil ada di folder qa-step5." -ForegroundColor Green
Write-Host "Buka $sonar/dashboard?id=sigap-warga (login admin / $adminPass) lalu screenshot halaman Overview dan Issues."
Start-Process "$sonar/dashboard?id=sigap-warga"
