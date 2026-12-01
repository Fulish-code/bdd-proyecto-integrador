# Funciones comunes de los scripts de Windows (PowerShell 5.1 o 7)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$script:Raiz = Split-Path -Parent $PSScriptRoot

# ---------------------------------------------------------------- mensajes
function Write-Paso([string]$Texto)  { Write-Host ''; Write-Host "== $Texto ==" -ForegroundColor Cyan }
function Write-Ok([string]$Texto)    { Write-Host "[OK] $Texto" -ForegroundColor Green }
function Write-Aviso([string]$Texto) { Write-Host "[!]  $Texto" -ForegroundColor Yellow }
function Stop-ConError([string]$Texto) { throw "ERROR: $Texto" }

function Get-Configuracion {
    $ruta = Join-Path $PSScriptRoot 'config.psd1'
    if (-not (Test-Path $ruta)) { Stop-ConError "No existe $ruta" }
    return Import-PowerShellDataFile $ruta
}
function Get-RaizProyecto { return $script:Raiz }

# ---------------------------------------------------------------- entorno
function Test-Administrador {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Assert-Requisitos {
    if ($env:OS -ne 'Windows_NT') { Stop-ConError 'Este script es para Windows. En Linux usa linux/instalar.sh' }
    if (-not [Environment]::Is64BitOperatingSystem) { Stop-ConError 'SQL Server 2022 requiere Windows de 64 bits.' }
    if (-not (Test-Administrador)) { Stop-ConError 'Ejecuta como administrador (clic derecho > Ejecutar como administrador).' }
    $mem = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
    if ($mem -lt 4) { Write-Aviso "La PC tiene $mem GB de RAM; SQL Server puede ir lento." }
    $libre = [math]::Round((Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':'))).Free / 1GB, 1)
    if ($libre -lt 8) { Stop-ConError "Se necesitan al menos 8 GB libres en $env:SystemDrive (hay $libre GB)." }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}
function Update-RutaSistema {
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}

# Reintenta un bloque varias veces (descargas, servicios que tardan en arrancar)
function Invoke-ConReintentos([scriptblock]$Bloque, [int]$Intentos = 3, [int]$Pausa = 5, [string]$Que = 'la operación') {
    for ($i = 1; $i -le $Intentos; $i++) {
        try { return & $Bloque }
        catch {
            if ($i -eq $Intentos) { throw }
            Write-Aviso "Falló $Que (intento $i de $Intentos): $($_.Exception.Message). Reintentando en $Pausa s…"
            Start-Sleep -Seconds $Pausa
        }
    }
}

function Wait-Condicion([string]$Descripcion, [int]$Segundos, [scriptblock]$Condicion) {
    Write-Host -NoNewline "Esperando $Descripcion"
    $fin = (Get-Date).AddSeconds($Segundos)
    while ((Get-Date) -lt $fin) {
        $ok = $false
        try { $ok = [bool](& $Condicion) } catch { $ok = $false }
        if ($ok) { Write-Host ' listo'; return }
        Write-Host -NoNewline '.'; Start-Sleep -Seconds 2
    }
    Write-Host ''
    Stop-ConError "Tiempo agotado ($Segundos s) esperando $Descripcion."
}

# ---------------------------------------------------------------- dependencias
function Install-PaqueteWinget([string]$Id, [string]$Comando, [string]$Nombre) {
    Update-RutaSistema
    if ($Comando -and (Get-Command $Comando -ErrorAction SilentlyContinue)) { Write-Ok "$Nombre ya está instalado"; return }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Stop-ConError "Falta winget para instalar $Nombre. Instala 'Instalador de aplicación' desde Microsoft Store (o instala $Nombre a mano) y vuelve a ejecutar."
    }
    Write-Aviso "Instalando $Nombre con winget…"
    Invoke-ConReintentos -Que "la instalación de $Nombre" {
        & winget install --id $Id -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Host
        if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) {   # -1978335189 = ya instalado
            throw "winget terminó con código $LASTEXITCODE"
        }
    }
    Update-RutaSistema
    if ($Comando -and -not (Get-Command $Comando -ErrorAction SilentlyContinue)) {
        Stop-ConError "$Nombre se instaló pero '$Comando' no está en el PATH. Cierra y abre la terminal y vuelve a ejecutar."
    }
    Write-Ok "$Nombre instalado"
}
function Install-Sqlcmd { Install-PaqueteWinget -Id 'Microsoft.Sqlcmd' -Comando 'sqlcmd' -Nombre 'sqlcmd (go-sqlcmd)' }

# ---------------------------------------------------------------- SQL Server
$script:ClaveSql = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'

function Get-IdInstancia([string]$Instancia) {
    $k = Join-Path $script:ClaveSql 'Instance Names\SQL'
    if (-not (Test-Path $k)) { return $null }
    $p = Get-ItemProperty $k
    if ($p.PSObject.Properties.Name -contains $Instancia) { return $p.$Instancia }
    return $null
}
function Get-NombreServicio([string]$Instancia) {
    if ($Instancia -eq 'MSSQLSERVER') { return @{ Motor = 'MSSQLSERVER'; Agente = 'SQLSERVERAGENT' } }
    return @{ Motor = "MSSQL`$$Instancia"; Agente = "SQLAgent`$$Instancia" }
}

# Descarga (una sola vez) el medio de instalación de SQL Server 2022 Developer
function Get-MedioSqlServer($Cfg) {
    $dir = Join-Path $Cfg.Carpeta 'SQL2022'
    $setup = Join-Path $dir 'Setup\setup.exe'
    if (Test-Path $setup) { return $setup }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $boot = Join-Path $dir 'SQL2022-SSEI-Dev.exe'
    if (-not (Test-Path $boot)) {
        Write-Aviso 'Descargando el instalador de SQL Server 2022 Developer…'
        Invoke-ConReintentos -Que 'la descarga' {
            Invoke-WebRequest -UseBasicParsing -Uri 'https://go.microsoft.com/fwlink/p/?linkid=2215158' -OutFile $boot
        }
    }
    Write-Aviso 'Descargando el medio completo (≈1.5 GB, puede tardar)…'
    $p = Start-Process -FilePath $boot -ArgumentList '/Action=Download', "/MediaPath=$dir", '/MediaType=CAB', '/Quiet' -Wait -PassThru
    if ($p.ExitCode -ne 0) { Stop-ConError "La descarga del medio de SQL Server falló (código $($p.ExitCode))." }
    $exe = Get-ChildItem $dir -Filter 'SQLServer2022-DEV-x64-*.exe' | Select-Object -First 1
    if (-not $exe) { Stop-ConError "No se encontró el paquete descargado en $dir" }
    $p = Start-Process -FilePath $exe.FullName -ArgumentList '/q', "/x:$(Join-Path $dir 'Setup')" -Wait -PassThru
    if ($p.ExitCode -ne 0 -or -not (Test-Path $setup)) { Stop-ConError "No se pudo extraer el medio (código $($p.ExitCode))." }
    return $setup
}

# Instala una instancia (si no existe) con motor + replicación + agente, autenticación mixta y TCP en un puerto fijo
function Install-InstanciaSql($Cfg, [string]$Instancia, [int]$Puerto) {
    if (Get-IdInstancia $Instancia) {
        Write-Ok "La instancia $Instancia ya existe"
    } else {
        $setup = Get-MedioSqlServer $Cfg
        Write-Aviso "Instalando la instancia $Instancia de SQL Server (10-20 min)…"
        $argumentos = @(
            '/Q', '/ACTION=Install', '/IACCEPTSQLSERVERLICENSETERMS', '/SUPPRESSPRIVACYSTATEMENTNOTICE',
            '/FEATURES=SQLENGINE,REPLICATION', "/INSTANCENAME=$Instancia",
            '/SQLSYSADMINACCOUNTS="BUILTIN\Administrators"', '/SECURITYMODE=SQL', "/SAPWD=`"$($Cfg.SaPassword)`"",
            '/TCPENABLED=1', '/NPENABLED=1', '/SQLSVCSTARTUPTYPE=Automatic', '/AGTSVCSTARTUPTYPE=Automatic',
            '/BROWSERSVCSTARTUPTYPE=Automatic', '/UPDATEENABLED=False', '/INDICATEPROGRESS=False')
        $p = Start-Process -FilePath $setup -ArgumentList $argumentos -Wait -PassThru -NoNewWindow
        if ($p.ExitCode -eq 3010) { Write-Aviso 'SQL Server pide reiniciar Windows; se continúa y se reinicia al final.' }
        elseif ($p.ExitCode -ne 0) {
            $log = Join-Path $env:ProgramFiles 'Microsoft SQL Server\160\Setup Bootstrap\Log\Summary.txt'
            Stop-ConError "La instalación de $Instancia falló (código $($p.ExitCode)). Revisa $log"
        }
        if (-not (Get-IdInstancia $Instancia)) { Stop-ConError "La instancia $Instancia no quedó registrada." }
        Write-Ok "Instancia $Instancia instalada"
    }
    Set-PuertoTcp $Instancia $Puerto
    Open-PuertoFirewall $Puerto "SQL Server $Instancia"
}

# Fija el puerto TCP de la instancia, habilita TCP y reinicia los servicios
function Set-PuertoTcp([string]$Instancia, [int]$Puerto) {
    $id = Get-IdInstancia $Instancia
    $base = Join-Path $script:ClaveSql "$id\MSSQLServer\SuperSocketNetLib"
    $ipall = Join-Path $base 'Tcp\IPAll'
    $actual = (Get-ItemProperty $ipall).TcpPort
    $tcpOn = (Get-ItemProperty (Join-Path $base 'Tcp')).Enabled
    $s = Get-NombreServicio $Instancia
    if ($actual -ne "$Puerto" -or $tcpOn -ne 1) {
        Set-ItemProperty (Join-Path $base 'Tcp') -Name Enabled -Value 1
        Set-ItemProperty $ipall -Name TcpPort -Value "$Puerto"
        Set-ItemProperty $ipall -Name TcpDynamicPorts -Value ''
        Set-ItemProperty (Join-Path $base 'Np') -Name Enabled -Value 1 -ErrorAction SilentlyContinue
        Write-Aviso "Reiniciando $Instancia para escuchar en el puerto $Puerto…"
        Restart-Service -Name $s.Motor -Force
    }
    foreach ($svc in @($s.Motor, $s.Agente, 'SQLBrowser')) {
        $o = Get-Service -Name $svc -ErrorAction SilentlyContinue
        if ($o) {
            if ($o.StartType -ne 'Automatic') { Set-Service -Name $svc -StartupType Automatic }
            if ($o.Status -ne 'Running') { Start-Service -Name $svc }
        }
    }
    Write-Ok "$Instancia escucha en TCP $Puerto (agente y Browser en ejecución)"
}

function Open-PuertoFirewall([int]$Puerto, [string]$Nombre) {
    $regla = "BDD - $Nombre ($Puerto)"
    if (-not (Get-NetFirewallRule -DisplayName $regla -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $regla -Direction Inbound -Protocol TCP -LocalPort $Puerto -Action Allow | Out-Null
    }
    if (-not (Get-NetFirewallRule -DisplayName 'BDD - SQL Browser (UDP 1434)' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName 'BDD - SQL Browser (UDP 1434)' -Direction Inbound -Protocol UDP -LocalPort 1434 -Action Allow | Out-Null
    }
    Write-Ok "Firewall: TCP $Puerto abierto"
}

# ---------------------------------------------------------------- ejecutar SQL
function Get-ArgsSqlcmd($Cfg, [string]$Servidor) {
    return @('-S', $Servidor, '-U', 'sa', '-P', $Cfg.SaPassword, '-C', '-I', '-W', '-s', ' | ', '-f', '65001', '-l', '15')
}
function ConvertTo-ArgsVariables([hashtable]$Variables) {
    $a = @()
    foreach ($k in $Variables.Keys) { $a += @('-v', "$k=$($Variables[$k])") }
    return $a
}
# Ejecuta sqlcmd sin que sus mensajes por stderr se conviertan en excepciones (PowerShell 5.1)
function Invoke-SqlcmdBdd([string[]]$Argumentos) {
    $eap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $salida = @(& sqlcmd @Argumentos 2>&1 | ForEach-Object { "$_" }); $codigo = $LASTEXITCODE }
    finally { $ErrorActionPreference = $eap }
    return [pscustomobject]@{ Salida = $salida; Codigo = $codigo }
}
# Ejecuta un archivo .sql (ruta relativa a la raíz de la versión SQL Server). Se detiene si hay error.
function Invoke-SqlArchivo($Cfg, [string]$Servidor, [string]$Archivo, [hashtable]$Variables = @{}, [switch]$Silencioso) {
    $ruta = Join-Path $script:Raiz $Archivo
    if (-not (Test-Path $ruta)) { Stop-ConError "No existe $Archivo" }
    $r = Invoke-SqlcmdBdd (@(Get-ArgsSqlcmd $Cfg $Servidor) + @('-b') + @(ConvertTo-ArgsVariables $Variables) + @('-i', $ruta))
    $salida = $r.Salida; $codigo = $r.Codigo
    if (-not $Silencioso -or $codigo -ne 0) { $salida | Where-Object { $_ -notmatch '^(Changed database context|DBCC execution|Creat|Dropping)' } | Out-Host }
    if ($codigo -ne 0) { Stop-ConError "Falló $Archivo en $Servidor (código $codigo)." }
}
# Devuelve el primer valor de una consulta (o $null si no se pudo conectar)
function Get-SqlValor($Cfg, [string]$Servidor, [string]$Consulta) {
    $r = Invoke-SqlcmdBdd (@(Get-ArgsSqlcmd $Cfg $Servidor) + @('-h', '-1', '-Q', "SET NOCOUNT ON; $Consulta"))
    if ($r.Codigo -ne 0) { return $null }
    $l = @($r.Salida | ForEach-Object { "$_".Trim() } | Where-Object { $_ -ne '' })
    if ($l.Count -eq 0) { return $null }
    return $l[-1]
}
function Test-Sql($Cfg, [string]$Servidor) { return ((Get-SqlValor $Cfg $Servidor 'SELECT 1') -eq '1') }

Export-ModuleMember -Function *
