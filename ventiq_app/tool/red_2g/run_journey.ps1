<#
.SYNOPSIS
  Prepara una captura de 2G: arranca el proxy, deja el móvil apuntando a él y
  resume el JSONL al terminar.

.DESCRIPTION
  No lanza `flutter run` por ti: deja el comando listo para pegar en otra
  terminal. Al pulsar Ctrl+C resume las conexiones y bytes por host del JSONL.

.EXAMPLE
  .\run_journey.ps1 -Perfil gprs
  .\run_journey.ps1 -Perfil edge -Puerto 8888
#>
param(
    [ValidateSet('gprs', 'edge', 'medido')]
    [string]$Perfil = 'gprs',
    [int]$Puerto = 8888,
    [string]$Etiqueta = ''
)

$ErrorActionPreference = 'Stop'

$raizApp = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$dart = 'C:\Users\cesar\Documents\develop\flutter\bin\cache\dart-sdk\bin\dart.exe'
$proxy = Join-Path $PSScriptRoot 'latency_proxy.dart'
$adb = 'C:\Users\cesar\Documents\android\sdk\platform-tools\adb.exe'

if (-not (Test-Path $dart)) { throw "No encuentro dart.exe en $dart" }
if (-not (Test-Path $proxy)) { throw "No encuentro $proxy" }

if ([string]::IsNullOrWhiteSpace($Etiqueta)) {
    $Etiqueta = (Get-Date -Format 'yyyy-MM-ddTHH-mm-ss')
}
$carpetaCapturas = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '..\docs\planes\red-2g\capturas'
$carpetaCapturas = [System.IO.Path]::GetFullPath($carpetaCapturas)
if (-not (Test-Path $carpetaCapturas)) { New-Item -ItemType Directory -Force -Path $carpetaCapturas | Out-Null }
$log = Join-Path $carpetaCapturas "$Perfil-$Etiqueta.jsonl"

Write-Host "Proxy:  $Perfil  ->  puerto $Puerto"
Write-Host "Log:    $log"

$env:APPDATA = 'C:\Users\cesar\Documents\VentIQ-seller-App\.dsh\dart-tool'
$procesos = Start-Process -FilePath $dart -ArgumentList @(
    $proxy, "--profile=$Perfil", "--port=$Puerto", "--log=$log"
) -WorkingDirectory $raizApp -PassThru -NoNewWindow

Start-Sleep -Seconds 2

if (Test-Path $adb) {
    & $adb reverse "tcp:$Puerto" "tcp:$Puerto" 2>$null
    Write-Host ''
    Write-Host 'Túnel adb:'
    & $adb reverse --list
} else {
    Write-Host 'AVISO: no encontré adb. Usa el emulador con NET_PROXY=http://10.0.2.2:' -NoNewline
    Write-Host $Puerto
}

Write-Host ''
Write-Host 'En otra terminal, desde ventiq_app:' -ForegroundColor Yellow
Write-Host "  flutter run --dart-define=NET_PROXY=http://127.0.0.1:$Puerto" -ForegroundColor Yellow
Write-Host ''
Write-Host 'Ctrl+C para terminar y ver el resumen.'

try {
    while (-not $procesos.HasExited) {
        Start-Sleep -Seconds 1
    }
} finally {
    if (-not $procesos.HasExited) { Stop-Process -Id $procesos.Id -Force }
    if (Test-Path $adb) { & $adb reverse --remove "tcp:$Puerto" 2>$null | Out-Null }

    if (Test-Path $log) {
        $filas = Get-Content $log | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }
        Write-Host ''
        Write-Host "=== Resumen ($($filas.Count) conexiones) ==="

        $porHost = $filas | Group-Object host
        foreach ($grupo in $porHost) {
            $bajada = ($grupo.Group | Measure-Object bytes_down -Sum).Sum
            $subida = ($grupo.Group | Measure-Object bytes_up -Sum).Sum
            $ms = ($grupo.Group | Measure-Object close_ms -Sum).Sum
            $kb = [math]::Round($bajada / 1024, 1)
            Write-Host ("  {0,-40} {1,3} con  bajada {2,7} KB  subida {3,6} KB  {4} ms" -f `
                $grupo.Name, $grupo.Count, $kb, [math]::Round($subida / 1024, 1), $ms)
        }

        $totalKb = [math]::Round((($filas | Measure-Object bytes_down -Sum).Sum) / 1024, 1)
        Write-Host ("  TOTAL bajado: {0} KB en {1} conexiones" -f $totalKb, $filas.Count)
        Write-Host ''
        Write-Host 'Pega estos números en docs/planes/red-2g/presupuestos.md'
    } else {
        Write-Host 'No se generó el JSONL.'
    }
}
