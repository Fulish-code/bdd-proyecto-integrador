# Formato de los archivos `.pasos`

Cada prueba es una lista de pasos que ejecutan igual `linux/pruebas.sh` y `windows/Ejecutar-Pruebas.ps1`.
Las consultas pueden usar las variables sqlcmd `$(PUBLISHER)`, `$(SUB_A)` y `$(SUB_B)`.

| Instrucción | Qué hace |
|---|---|
| `TITULO texto` | Encabezado de la evidencia |
| `NOTA texto` | Explicación que se imprime en la evidencia |
| `SQL nodo base` … `FIN` | Ejecuta el bloque en el nodo (`central`, `distribuidor`, `sucursala`, `sucursalb`) |
| `PARALELO` … `FIN PARALELO` | Lanza a la vez (con 0.5 s de diferencia) los bloques `SQL` que contiene |
| `ESPERAR s` | Pausa |
| `ESPERAR_HASTA nodo segundos valor :: consulta` | Repite la consulta hasta que devuelva `valor` |
| `CRONO_INICIO` / `CRONO_FIN texto` | Mide el tiempo entre ambos |
| `RED_CORTAR nodo` / `RED_RESTAURAR nodo` | Aísla o reconecta un nodo (contenedor, servicio o cable según el modo) |
