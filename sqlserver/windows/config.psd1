@{
    # Contraseñas del laboratorio (cámbialas en un despliegue real)
    SaPassword    = 'Bdd#Proyecto2026'
    DistPassword  = 'Dist#Proyecto2026'

    # Carpeta de trabajo: instalador de SQL Server descargado y carpeta de instantáneas
    Carpeta       = 'C:\BDD'

    # Instancias del Nodo 1 (nombre de instancia y puerto TCP fijo)
    Central       = @{ Instancia = 'CENTRAL';      Puerto = 14330 }
    Distribuidor  = @{ Instancia = 'DISTRIBUIDOR'; Puerto = 14331 }

    # En modo Simulacion las sucursales también son instancias de esta PC
    SucursalA     = @{ Instancia = 'SUCURSALA';    Puerto = 14332 }
    SucursalB     = @{ Instancia = 'SUCURSALB';    Puerto = 14333 }

    # En un equipo de sucursal (modo Sucursal) se instala la instancia por omisión en este puerto
    PuertoSucursal = 1433

    # Memoria máxima por instancia (MB): cuatro instancias en una sola PC necesitan límite
    MemoriaMaximaMB = 1536
}
