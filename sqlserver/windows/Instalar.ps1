<#
.SYNOPSIS
  Instala la base de datos distribuida (versión SQL Server) en Windows, con sus dependencias.

.DESCRIPTION
  Modos:
    Simulacion  Los cuatro nodos como instancias de ESTA PC (CENTRAL, DISTRIBUIDOR, SUCURSALA, SUCURSALB).
    Sucursal    Prepara el equipo de una sucursal: instala SQL Server (instancia por omisión, puerto 1433),
                habilita TCP y autenticación SQL y abre el firewall. Se ejecuta en los equipos de A y B.
    Nodo1       En la máquina principal: instala CENTRAL (Publisher) y DISTRIBUIDOR (Distributor) y, a
                través de la red, crea las bases de las sucursales, la replicación, los datos y las consultas
                distribuidas. Requiere que las sucursales ya hayan corrido el modo Sucursal.

  Instala lo que falte: SQL Server 2022 Developer (descarga desatendida), sqlcmd y, si se pide,
  SQL Server Management Studio y Node.js (para el PDF). Cada paso se verifica y, si algo falla,
  se detiene con un mensaje que dice qué revisar. Se puede volver a ejecutar sin romper nada.

.EXAMPLE
  .\Instalar.ps1 -Modo Simulacion
.EXAMPLE
  .\Instalar.ps1 -Modo Sucursal -Sucursal A
.EXAMPLE
  .\Instalar.ps1 -Modo Nodo1 -IpSucursalA 192.168.1.20 -IpSucursalB 192.168.1.30
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Simulacion', 'Nodo1', 'Sucursal')][string]$Modo,
    [ValidateSet('A', 'B')][string]$Sucursal,
    [string]$IpSucursalA,
    [string]$IpSucursalB,
    [switch]$Reinstalar,      # borra bases y replicación existentes y empieza de cero
    [switch]$SinPruebas,
    [switch]$SinPdf,
    [switch]$ConSSMS          # instala también SQL Server Management Studio
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Comun.psm1') -Force -DisableNameChecking
$Cfg = Get-Configuracion
$Raiz = Get-RaizProyecto
$inicio = Get-Date
Start-Transcript -Path (Join-Path $env:TEMP "bdd-instalar-$(Get-Date -Format yyyyMMdd-HHmmss).log") | Out-Null

try {
    # ------------------------------------------------------------ validaciones
    Write-Paso 'Requisitos'
    Assert-Requisitos
    if ($Modo -eq 'Sucursal' -and -not $Sucursal) { Stop-ConError 'Indica -Sucursal A o -Sucursal B.' }
    if ($Modo -eq 'Nodo1') {
        if (-not $IpSucursalA -or -not $IpSucursalB) { Stop-ConError 'En modo Nodo1 indica -IpSucursalA y -IpSucursalB.' }
        foreach ($ip in @($IpSucursalA, $IpSucursalB)) {
            if (-not ($ip -as [ipaddress])) { Stop-ConError "IP inválida: $ip" }
        }
    }
    New-Item -ItemType Directory -Force -Path $Cfg.Carpeta | Out-Null
    Write-Ok "Windows de 64 bits, administrador, carpeta de trabajo $($Cfg.Carpeta)"

    Write-Paso 'Dependencias'
    Install-Sqlcmd
    if ($ConSSMS) { Install-PaqueteWinget -Id 'Microsoft.SQLServerManagementStudio' -Comando '' -Nombre 'SQL Server Management Studio' }
    $generador = Join-Path (Split-Path -Parent $Raiz) 'docs\pdf\generar.mjs'
    $hacerPdf = (-not $SinPdf) -and ($Modo -ne 'Sucursal') -and (Test-Path $generador)
    if ($hacerPdf) { Install-PaqueteWinget -Id 'OpenJS.NodeJS.LTS' -Comando 'node' -Nombre 'Node.js' }

    # ------------------------------------------------------------ modo Sucursal
    if ($Modo -eq 'Sucursal') {
        Write-Paso "SQL Server para la Sucursal $Sucursal"
        Install-InstanciaSql $Cfg 'MSSQLSERVER' $Cfg.PuertoSucursal
        $srv = "127.0.0.1,$($Cfg.PuertoSucursal)"
        Wait-Condicion 'a SQL Server' 120 { Test-Sql $Cfg $srv }
        $nombre = Get-SqlValor $Cfg $srv 'SELECT @@SERVERNAME'
        if ($Reinstalar) {
            Invoke-SqlArchivo $Cfg $srv 'sql/limpiar/sucursal.sql' @{ SUC = $Sucursal } -Silencioso
            Write-Ok 'Base anterior eliminada'
        }
        $ips = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' }).IPAddress -join ', '
        Write-Paso 'Listo'
        Write-Ok "Sucursal $Sucursal preparada. Nombre de servidor: $nombre · IP(s): $ips"
        Write-Host "En la máquina principal ejecuta:  .\Instalar.ps1 -Modo Nodo1 -IpSucursal$Sucursal <IP de este equipo> …"
        return
    }

    # ------------------------------------------------------------ instancias del Nodo 1
    Write-Paso 'Instancias de SQL Server'
    Install-InstanciaSql $Cfg $Cfg.Central.Instancia $Cfg.Central.Puerto
    Install-InstanciaSql $Cfg $Cfg.Distribuidor.Instancia $Cfg.Distribuidor.Puerto
    $S = @{
        central      = "127.0.0.1,$($Cfg.Central.Puerto)"
        distribuidor = "127.0.0.1,$($Cfg.Distribuidor.Puerto)"
    }
    if ($Modo -eq 'Simulacion') {
        Install-InstanciaSql $Cfg $Cfg.SucursalA.Instancia $Cfg.SucursalA.Puerto
        Install-InstanciaSql $Cfg $Cfg.SucursalB.Instancia $Cfg.SucursalB.Puerto
        $S.sucursala = "127.0.0.1,$($Cfg.SucursalA.Puerto)"
        $S.sucursalb = "127.0.0.1,$($Cfg.SucursalB.Puerto)"
    } else {
        $S.sucursala = "$IpSucursalA,$($Cfg.PuertoSucursal)"
        $S.sucursalb = "$IpSucursalB,$($Cfg.PuertoSucursal)"
    }
    foreach ($n in @('central', 'distribuidor', 'sucursala', 'sucursalb')) {
        Wait-Condicion "a $n ($($S[$n]))" 120 { Test-Sql $Cfg $S[$n] }
    }
    # Nombres reales de servidor: la replicación solo acepta @@SERVERNAME (no IP ni alias)
    $N = @{}
    foreach ($n in $S.Keys) { $N[$n] = Get-SqlValor $Cfg $S[$n] 'SELECT @@SERVERNAME' }
    Write-Ok ("Servidores: " + (($N.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ', '))
    if ($Modo -eq 'Nodo1') {
        # El distribuidor se conecta a cada suscriptor por su nombre: se registra en hosts
        $hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
        $contenido = Get-Content $hosts -ErrorAction SilentlyContinue
        foreach ($par in @(@($N.sucursala, $IpSucursalA), @($N.sucursalb, $IpSucursalB))) {
            $nom = ($par[0] -split '\\')[0]
            if (-not ($contenido -match "\s$([regex]::Escape($nom))(\s|$)")) {
                Add-Content -Path $hosts -Value "$($par[1])`t$nom`t# BDD proyecto integrador"
                Write-Ok "hosts: $nom -> $($par[1])"
            }
        }
    }
    # Memoria máxima por instancia (varias instancias en la misma PC)
    foreach ($n in $S.Keys) {
        if ($Modo -eq 'Nodo1' -and $n -like 'sucursal*') { continue }
        $null = Invoke-SqlcmdBdd (@(Get-ArgsSqlcmd $Cfg $S[$n]) + @('-Q', "EXEC sp_configure 'show advanced options',1; RECONFIGURE; EXEC sp_configure 'max server memory (MB)',$($Cfg.MemoriaMaximaMB); RECONFIGURE;"))
    }
    $vars = @{
        SA_PASS = $Cfg.SaPassword; DIST_PASS = $Cfg.DistPassword
        PUBLISHER = $N.central; DISTRIBUTOR = $N.distribuidor; SUB_A = $N.sucursala; SUB_B = $N.sucursalb
    }

    # ------------------------------------------------------------ limpieza opcional
    $existe = (Get-SqlValor $Cfg $S.central "SELECT COUNT(*) FROM sys.databases WHERE name = 'CadenaCentral'") -eq '1'
    if ($existe -and -not $Reinstalar) {
        Write-Aviso 'Ya hay una instalación. Usa -Reinstalar para borrarla y empezar de cero. Se conservan los pasos ya hechos.'
    }
    if ($Reinstalar) {
        Write-Paso 'Borrando la instalación anterior'
        Invoke-SqlArchivo $Cfg $S.central 'sql/limpiar/central.sql' $vars
        Invoke-SqlArchivo $Cfg $S.distribuidor 'sql/limpiar/distribuidor.sql' $vars
        Invoke-SqlArchivo $Cfg $S.sucursala 'sql/limpiar/sucursal.sql' @{ SUC = 'A' }
        Invoke-SqlArchivo $Cfg $S.sucursalb 'sql/limpiar/sucursal.sql' @{ SUC = 'B' }
    }
    function Test-Base([string]$Nodo, [string]$Base) {
        return (Get-SqlValor $Cfg $S[$Nodo] "SELECT COUNT(*) FROM sys.databases WHERE name = '$Base'") -eq '1'
    }

    # ------------------------------------------------------------ bases y replicación
    Write-Paso 'Central: esquema y catálogo maestro'
    if (Test-Base 'central' 'CadenaCentral') { Write-Aviso 'CadenaCentral ya existe (se conserva)' }
    else {
        Invoke-SqlArchivo $Cfg $S.central 'sql/central/01_esquema.sql' $vars -Silencioso
        Invoke-SqlArchivo $Cfg $S.central 'sql/central/02_datos.sql' $vars
    }
    foreach ($x in @('A', 'B')) {
        Write-Paso "Sucursal ${x}: esquema y procedimientos"
        $n = "sucursal$($x.ToLower())"
        if (Test-Base $n "Sucursal$x") { Write-Aviso "Sucursal$x ya existe (se conserva)" }
        else {
            Invoke-SqlArchivo $Cfg $S[$n] 'sql/sucursal/01_esquema.sql' @{ SUC = $x } -Silencioso
            Invoke-SqlArchivo $Cfg $S[$n] 'sql/sucursal/02_procedimientos.sql' @{ SUC = $x } -Silencioso
            Write-Ok "Sucursal$x creada"
        }
    }

    Write-Paso 'Distribuidor'
    if ((Get-SqlValor $Cfg $S.distribuidor 'SELECT COUNT(*) FROM sys.databases WHERE is_distributor = 1') -ne '0') {
        Write-Aviso 'El distribuidor ya está configurado'
    } else {
        $snap = Join-Path $Cfg.Carpeta 'ReplData'
        New-Item -ItemType Directory -Force -Path $snap | Out-Null
        # Los agentes corren con las cuentas de servicio de la instancia distribuidora
        foreach ($cuenta in @("NT Service\SQLAgent`$$($Cfg.Distribuidor.Instancia)", "NT Service\MSSQL`$$($Cfg.Distribuidor.Instancia)")) {
            & icacls $snap /grant "${cuenta}:(OI)(CI)F" /T /Q | Out-Null
            if ($LASTEXITCODE -ne 0) { Stop-ConError "No se pudieron dar permisos a $cuenta sobre $snap" }
        }
        Invoke-SqlArchivo $Cfg $S.distribuidor 'sql/distribuidor/01_distribuidor.sql' ($vars + @{ SNAPSHOT_DIR = $snap }) -Silencioso
        Write-Ok "Distribuidor configurado (instantáneas en $snap)"
    }

    Write-Paso 'Publicación y suscripciones push'
    if ((Get-SqlValor $Cfg $S.central "SELECT COUNT(*) FROM CadenaCentral.sys.tables WHERE name = 'syspublications'") -ne '0') {
        Write-Aviso 'La publicación ya existe'
    } else {
        Invoke-SqlArchivo $Cfg $S.central 'sql/central/03_replicacion.sql' $vars -Silencioso
        Write-Ok 'Publicación pub_catalogo y suscripciones creadas'
    }
    foreach ($x in @('A', 'B')) {
        $n = "sucursal$($x.ToLower())"
        Wait-Condicion "la instantánea inicial en Sucursal $x" 300 {
            [int](Get-SqlValor $Cfg $S[$n] "SELECT COUNT(*) FROM Sucursal$x.dbo.product") -gt 0
        }
    }

    foreach ($x in @('A', 'B')) {
        Write-Paso "Sucursal ${x}: datos de prueba"
        $n = "sucursal$($x.ToLower())"
        if ([int](Get-SqlValor $Cfg $S[$n] "SELECT COUNT(*) FROM Sucursal$x.dbo.sale") -gt 0) { Write-Aviso 'Ya tiene ventas (se conservan)' }
        else { Invoke-SqlArchivo $Cfg $S[$n] 'sql/sucursal/03_datos.sql' @{ SUC = $x } }
    }

    Write-Paso 'Central: servidores vinculados, vistas distribuidas y consolidación'
    Invoke-SqlArchivo $Cfg $S.central 'sql/central/04_consultas_distribuidas.sql' ($vars + @{ SRC_A = $S.sucursala; SRC_B = $S.sucursalb }) -Silencioso
    (Invoke-SqlcmdBdd (@(Get-ArgsSqlcmd $Cfg $S.central) + @('-Q', 'EXEC CadenaCentral.dbo.sp_consolidar_ventas'))).Salida | Out-Host
    Write-Ok 'Base de datos distribuida instalada'

    # Guardar cómo conectarse para Ejecutar-Pruebas.ps1
    @{ Modo = $Modo; Servidores = $S; Nombres = $N } | ConvertTo-Json | Set-Content -Encoding UTF8 (Join-Path $Cfg.Carpeta 'nodos.json')

    if (-not $SinPruebas) {
        Write-Paso 'Matriz de pruebas P-01 … P-09'
        & (Join-Path $PSScriptRoot 'Ejecutar-Pruebas.ps1')
    }
    if ($hacerPdf) {
        Write-Paso 'Reporte técnico en PDF'
        Push-Location (Split-Path -Parent $generador)
        try {
            if (-not (Test-Path 'node_modules')) { & npm install --silent; if ($LASTEXITCODE -ne 0) { Stop-ConError 'npm install falló' } }
            & node generar.mjs --version sqlserver
            if ($LASTEXITCODE -ne 0) { Stop-ConError 'No se pudo generar el PDF' }
        } finally { Pop-Location }
    }

    Write-Paso "Terminado en $([int]((Get-Date) - $inicio).TotalMinutes) min"
    Write-Host 'Conexión desde SSMS (Autenticación de SQL Server, usuario sa):'
    foreach ($n in @('central', 'distribuidor', 'sucursala', 'sucursalb')) { Write-Host ("  {0,-13} {1,-22} ({2})" -f $n, $S[$n], $N[$n]) }
}
catch {
    Write-Host ''
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host "Detalle: $($_.InvocationInfo.PositionMessage)" -ForegroundColor DarkGray
    Write-Host 'Corrige lo indicado y vuelve a ejecutar: los pasos ya completados se conservan.' -ForegroundColor Yellow
    exit 1
}
finally {
    Stop-Transcript | Out-Null
}
