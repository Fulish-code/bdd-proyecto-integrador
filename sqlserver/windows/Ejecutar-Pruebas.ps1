<#
.SYNOPSIS
  Ejecuta la matriz de pruebas (pruebas\P-0N.pasos) y guarda la evidencia en evidencias\P-0N.txt
.EXAMPLE
  .\Ejecutar-Pruebas.ps1                 # todas
.EXAMPLE
  .\Ejecutar-Pruebas.ps1 P-06 P-07       # solo esas
.NOTES
  Usa los nodos que dejó registrados Instalar.ps1 (C:\BDD\nodos.json).
  Corte de red (P-07/P-08):
    - modo Simulacion: se detiene el punto de conexión TCP de la instancia SUCURSALB y se cierran
      sus conexiones de red; esa instancia se sigue consultando localmente por memoria compartida.
    - modo Nodo1: el script pide desconectar físicamente el equipo de la Sucursal B; los pasos que
      deben correr en B se muestran para ejecutarlos en ese equipo (SSMS).
#>
param([Parameter(ValueFromRemainingArguments)][string[]]$Pruebas)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Comun.psm1') -Force -DisableNameChecking
$Cfg = Get-Configuracion
$Raiz = Get-RaizProyecto
$archivoNodos = Join-Path $Cfg.Carpeta 'nodos.json'
if (-not (Test-Path $archivoNodos)) { Write-Host "No existe ${archivoNodos}: ejecuta primero Instalar.ps1" -ForegroundColor Red; exit 1 }
Update-RutaSistema
if (-not (Get-Command sqlcmd -ErrorAction SilentlyContinue)) { Install-Sqlcmd }

$info = Get-Content $archivoNodos -Raw | ConvertFrom-Json
$Modo = $info.Modo
$S = @{}; $N = @{}
foreach ($p in $info.Servidores.PSObject.Properties) { $S[$p.Name] = $p.Value }
foreach ($p in $info.Nombres.PSObject.Properties) { $N[$p.Name] = $p.Value }
$vars = @{ PUBLISHER = $N.central; SUB_A = $N.sucursala; SUB_B = $N.sucursalb }
$aislado = @{}
$EV = Join-Path $Raiz 'evidencias'
New-Item -ItemType Directory -Force -Path $EV | Out-Null
$TMP = Join-Path $env:TEMP "bdd-pruebas-$PID"
New-Item -ItemType Directory -Force -Path $TMP | Out-Null

foreach ($n in @('central', 'distribuidor', 'sucursala', 'sucursalb')) {
    if (-not (Test-Sql $Cfg $S[$n])) { Write-Host "No responde $n ($($S[$n])). ¿Está encendido y conectado?" -ForegroundColor Red; exit 1 }
}

# Servidor con el que se consulta un nodo (por memoria compartida si está aislado en simulación)
function Get-Destino([string]$Nodo) {
    if ($aislado.ContainsKey($Nodo) -and $Modo -eq 'Simulacion') { return "lpc:$($N[$Nodo])" }
    return $S[$Nodo]
}

function Invoke-Bloque([string]$Nodo, [string]$Base, [string[]]$Lineas, [int]$Num) {
    $o = New-Object System.Collections.Generic.List[string]
    $o.Add(''); $o.Add("┌─ $Nodo · $Base · $(Get-Date -Format 'HH:mm:ss.fff')")
    foreach ($l in $Lineas) { $o.Add("│ $l") }
    $o.Add('└─ resultado:')
    if ($aislado.ContainsKey($Nodo) -and $Modo -ne 'Simulacion') {
        $o.Add("(nodo aislado: este bloque se ejecutó a mano en SSMS en el equipo de $Nodo)")
        Write-Host ($Lineas -join "`n") -ForegroundColor Gray
        Read-Host "Ejecuta el bloque anterior en SSMS en el equipo de $Nodo y presiona Enter" | Out-Null
        return $o
    }
    $f = Join-Path $TMP "b$Num.sql"
    $texto = "USE [$Base];`r`nGO`r`n" + ($Lineas -join "`r`n") + "`r`n"
    [IO.File]::WriteAllText($f, $texto, (New-Object System.Text.UTF8Encoding($false)))
    $salida = (Invoke-SqlcmdBdd (@(Get-ArgsSqlcmd $Cfg (Get-Destino $Nodo)) + @(ConvertTo-ArgsVariables $vars) + @('-i', $f))).Salida
    foreach ($l in $salida) { if ("$l" -notmatch '^Changed database context') { $o.Add("$l") } }
    return $o
}

function Set-Red([string]$Accion, [string]$Nodo) {
    $o = @()
    if ($Modo -ne 'Simulacion') {
        if ($Accion -eq 'cortar') { Read-Host ">>> Desconecta el cable / Wi-Fi del equipo de $Nodo y presiona Enter" | Out-Null; $aislado[$Nodo] = $true }
        else { Read-Host ">>> Vuelve a conectar el equipo de $Nodo y presiona Enter" | Out-Null; $aislado.Remove($Nodo) }
        return @("(corte físico de red: $Accion a las $(Get-Date -Format HH:mm:ss))")
    }
    $local = "lpc:$($N[$Nodo])"
    if ($Accion -eq 'cortar') {
        $q = "ALTER ENDPOINT [TSQL Default TCP] STATE = STOPPED; " +
             "DECLARE @k NVARCHAR(MAX) = N''; SELECT @k += N'KILL ' + CAST(session_id AS NVARCHAR(10)) + N';' " +
             "FROM sys.dm_exec_connections WHERE net_transport = 'TCP' AND session_id <> @@SPID; EXEC (@k);"
        $aislado[$Nodo] = $true
        $o += "> ALTER ENDPOINT [TSQL Default TCP] STATE = STOPPED en $($N[$Nodo]) y cierre de sus conexiones TCP"
    } else {
        $q = 'ALTER ENDPOINT [TSQL Default TCP] STATE = STARTED;'
        $aislado.Remove($Nodo)
        $o += "> ALTER ENDPOINT [TSQL Default TCP] STATE = STARTED en $($N[$Nodo])"
    }
    $r = Invoke-SqlcmdBdd (@(Get-ArgsSqlcmd $Cfg $local) + @('-b', '-Q', $q))
    if ($r.Codigo -ne 0) { throw "No se pudo cambiar la red de $Nodo por memoria compartida: $($r.Salida -join ' ')" }
    $o += "hecho a las $(Get-Date -Format HH:mm:ss)"
    return $o
}

function Invoke-Pasos([string]$Archivo) {
    $o = New-Object System.Collections.Generic.List[string]
    $lineas = Get-Content $Archivo -Encoding UTF8
    $i = 0; $num = 0; $t0 = Get-Date; $paralelo = $false; $trabajos = @()
    while ($i -lt $lineas.Count) {
        $l = $lineas[$i].TrimEnd(); $i++
        if ($l -match '^SQL\s+(\S+)\s+(\S+)$') {
            $nodo = $Matches[1]; $base = $Matches[2]; $cuerpo = @()
            while ($i -lt $lineas.Count -and $lineas[$i].TrimEnd() -ne 'FIN') { $cuerpo += $lineas[$i]; $i++ }
            $i++; $num++
            if ($paralelo) {
                $f = Join-Path $TMP "p$num.sql"
                [IO.File]::WriteAllText($f, "USE [$base];`r`nGO`r`n" + ($cuerpo -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
                $args1 = @(Get-ArgsSqlcmd $Cfg (Get-Destino $nodo)) + @(ConvertTo-ArgsVariables $vars) + @('-i', $f)
                $cab = @('', "┌─ $nodo · $base · $(Get-Date -Format 'HH:mm:ss.fff')") + ($cuerpo | ForEach-Object { "│ $_" }) + @('└─ resultado:')
                $trabajos += [pscustomobject]@{ Cab = $cab; Job = (Start-Job -ScriptBlock { param($a) $ErrorActionPreference = 'Continue'; & sqlcmd @a 2>&1 | ForEach-Object { "$_" } } -ArgumentList (,$args1)) }
                Start-Sleep -Milliseconds 500
            } else {
                foreach ($x in (Invoke-Bloque $nodo $base $cuerpo $num)) { $o.Add($x) }
            }
            continue
        }
        switch -Regex ($l) {
            '^TITULO (.*)' { $o.Add($Matches[1]); $o.Add('=' * 72); $o.Add("Ejecutado: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"); break }
            '^NOTA (.*)'   { $o.Add(''); $o.Add(">>> $($Matches[1])"); break }
            '^PARALELO$'   { $paralelo = $true; $trabajos = @(); break }
            '^FIN PARALELO$' {
                foreach ($t in $trabajos) {
                    $r = Receive-Job -Job $t.Job -Wait -AutoRemoveJob
                    foreach ($x in $t.Cab) { $o.Add($x) }
                    foreach ($x in $r) { if ("$x" -notmatch '^Changed database context') { $o.Add("$x") } }
                }
                $paralelo = $false; break
            }
            '^ESPERAR (\d+)$' { Start-Sleep -Seconds ([int]$Matches[1]); break }
            '^ESPERAR_HASTA (\S+) (\d+) (\S+) :: (.*)$' {
                $en = $Matches[1]; $seg = [int]$Matches[2]; $val = $Matches[3]; $q = $Matches[4]
                $fin = (Get-Date).AddSeconds($seg); $ok = $false
                while ((Get-Date) -lt $fin) { if ((Get-SqlValor $Cfg (Get-Destino $en) $q) -eq $val) { $ok = $true; break }; Start-Sleep -Milliseconds 500 }
                if (-not $ok) { $o.Add(''); $o.Add(">>> (aviso) $en no devolvió $val en $seg s") }
                break
            }
            '^CRONO_INICIO$' { $t0 = Get-Date; break }
            '^CRONO_FIN (.*)' { $o.Add(''); $o.Add(">>> $($Matches[1]): $([int]((Get-Date) - $t0).TotalMilliseconds) ms"); break }
            '^RED_CORTAR (\S+)' { $o.Add(''); $o.Add(">>> Se aísla $($Matches[1]) de la red"); foreach ($x in (Set-Red 'cortar' $Matches[1])) { $o.Add($x) }; break }
            '^RED_RESTAURAR (\S+)' { $o.Add(''); $o.Add(">>> Se restablece la red de $($Matches[1])"); foreach ($x in (Set-Red 'restaurar' $Matches[1])) { $o.Add($x) }; break }
            '^\s*$' { break }
            '^#' { break }
            default { Write-Warning "Instrucción desconocida en $(Split-Path -Leaf $Archivo): $l" }
        }
    }
    return $o
}

if (-not $Pruebas -or $Pruebas.Count -eq 0) { $Pruebas = 1..9 | ForEach-Object { "P-0$_" } }
try {
    foreach ($p in $Pruebas) {
        $archivo = Join-Path $Raiz "pruebas\$p.pasos"
        if (-not (Test-Path $archivo)) { throw "No existe pruebas\$p.pasos" }
        Write-Host -NoNewline "Ejecutando $p… "
        $salida = Invoke-Pasos $archivo
        [IO.File]::WriteAllLines((Join-Path $EV "$p.txt"), [string[]]$salida, (New-Object System.Text.UTF8Encoding($false)))
        Write-Host "evidencias\$p.txt" -ForegroundColor Green
    }
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
finally {
    # Nunca dejar un nodo aislado si la prueba se interrumpe
    if ($Modo -eq 'Simulacion' -and $aislado.Count -gt 0) {
        foreach ($n in @($aislado.Keys)) { try { Set-Red 'restaurar' $n | Out-Null } catch { Write-Warning $_ } }
    }
    Remove-Item -Recurse -Force $TMP -ErrorAction SilentlyContinue
}
