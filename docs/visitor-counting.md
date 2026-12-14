# Conteo continuo de cruces

Cada regla habilitada inicia un proceso canónico de analítica independiente de HLS.
Usa RTSP secundaria, decodifica H264/H265 a RGB de 640 px y comparte el detector
Python/Elixir existente. No guarda video ni requiere abrir `/cameras`.

Cuando áreas y cruces usan la misma cámara, URL secundaria y motor, sus
controladores se suscriben a un único pipeline en `Sentinel.Analytics`; desactivar
uno no detiene al otro. Motores/URLs distintos permanecen separados. El stream
primario opcional y HLS mantienen sus ciclos de vida propios. El cambio requiere
reiniciar la aplicación para renovar los procesos existentes, sin migración.

## Preparación y calibración

1. Prepara el JSON privado para seeds como indica [monitoreo](monitoring.md); no se usa durante el arranque normal.
   Instala los modelos según [detección](detection.md).
2. Migra y siembra las cámaras según [bootstrap de monitoreo](monitoring.md#configurar-las-fuentes); luego ejecuta `mix phx.server` sin la variable del JSON. El contador obtiene la fuente secundaria desde PostgreSQL.
3. Desde localhost abre `/cameras`, agrega una cámara y pulsa **Configurar conteo**.
   Dibuja la línea, arrastra sus extremos o muévela completa. Los campos numéricos
   permiten calibrar sin arrastrar. Los extremos se guardan normalizados de 0 a 1,
   excluyendo las bandas negras del video. Cierra la calibración para operar el video.
4. La línea va de verde a amarillo. Si es horizontal de izquierda a derecha,
   positivo significa hacia abajo. Selecciona dirección de entrada, motor y confianza
   (0.35–1). Habilita y guarda. Verifica entradas/salidas reales antes de usar los datos.
5. Consulta `/visitors`: filtros de cámara/días de Ciudad de México/dirección, páginas de 24 eventos,
   totales del periodo y detalle con JPEG. El día final es inclusivo.

En IEx también puedes configurar una cámara del catálogo:

```elixir
Sentinel.VisitorCounting.configure_rule("division-1", %{
  x1: 0.1, y1: 0.5, x2: 0.9, y2: 0.5,
  engine: "python", entry_direction: "positive", confidence: 0.5, enabled: true
})
Sentinel.VisitorCounting.Manager.sync()
Sentinel.VisitorCounting.Manager.status("division-1")
Sentinel.VisitorCounting.Writer.stats("division-1")
Sentinel.VisitorCounting.totals(%{"camera_id" => "division-1"})
```

`min_hits` (2–30, defecto 3), `max_missed` (0–30, defecto 5) e `hysteresis`
(0–0.2, defecto 0.025, estrictamente positiva) se pueden ajustar mediante el contexto.
Una regla nueva está deshabilitada. Las revisiones provocan reinicio de su sesión.

## Configuración y capacidad

| Variable | Defecto | Uso |
| --- | --- | --- |
| `VISITOR_SNAPSHOT_ROOT` | `tmp/visitor-snapshots` absoluto | Directorio privado exclusivo de Sentinel |
| `VISITOR_MAX_CAMERAS` | 2 | Analíticas simultáneas, 1–8 |
| `VISITOR_QUEUE_CAPACITY` | 8 | Frames/eventos admitidos para escritura, 1–128 |
| `VISITOR_RETENTION_DAYS` | 7 | Retención finita, 1–365 días |

La raíz debe ser absoluta y canónica, sin symlinks en ningún componente, fuera de
`priv/static` y sin ser un ancestro de esa carpeta. En macOS usa `/private/tmp/...`
en lugar de `/tmp/...`. Se establecen permisos 0700 para la raíz y 0600 para JPEG.
No permitas que otros usuarios/procesos modifiquen esta raíz; las comprobaciones
de rutas no sustituyen los permisos del sistema de archivos.

El límite de ocho workers de detección es compartido con los espectadores HLS.
Un contador puede indicar **sin capacidad** aunque el límite de cámaras permita
arrancarlo. Empieza con una cámara y mide CPU, memoria, inferencias y pérdidas
antes de ampliar. No hay una cifra de FPS ni precisión validada para esta función.

Reserva disco con margen: cruces/día × tamaño medio JPEG × retención, más colas
y margen de mantenimiento. Supervisa espacio libre externamente; no hay cuota
de disco automática. Un disco lleno produce reintentos y pérdidas observables.

## Guardado, recuperación y pérdidas

El punto de apoyo inferior central debe atravesar el segmento finito entre
dos lados fuera de la banda de histéresis tras detecciones consecutivas.
Alejarse a dos veces la banda rearma el track. Cada cruce posterior tiene un ordinal.
La clave de deduplicación incluye cámara, revisión, sesión, track y ordinal.
El índice único de PostgreSQL es la protección final contra carreras.

Solo se procesa cada resultado fresco con su frame exacto. La inferencia mantiene
un frame en vuelo y uno pendiente reemplazable. El escritor admite slots ETS
finitos antes de enviar mensajes: anota/codifica JPEG, escribe temporal + rename,
inserta metadatos y publica PubSub después del commit. Una clave ya guardada devuelve
la misma fila sin crear otra imagen. Errores SQL conocidos compensan el archivo;
una conexión perdida durante COMMIT es ambigua y conserva el archivo para reconciliar.

La reconexión usa backoff de 1–30 s, sesión nueva y watchdog de progreso.
**Cargando**, **contando**, **sin conexión**, **sin capacidad** y **saturado** aparecen
en cada cámara local. La cola muestra ocupación global; fallas/pérdidas corresponden
a la cámara y al arranque actual del escritor. Los contadores y la cola son volátiles:
un cierre abrupto pierde pendientes, y un reinicio no garantiza continuidad.
La supervisión reinicia las cámaras si reinicia el escritor. Los totales de DB
son solo eventos persistidos: no los interpretes como completos tras pérdidas.

Telemetría: `[:sentinel, :visitor_counting, :write]` con `saved`, `failures` o
`dropped`, y `camera_id`; los eventos existentes `[:sentinel, :detection, :frame]`,
`:video_drop` e `:inference` exponen descarte y latencia. Exporta estas métricas
externamente si necesitas conservarlas entre reinicios. El ingreso secundario
compartido emite `[:sentinel, :analytics, :ingress]` una sola vez por stream;
el ingreso primario conserva `[:sentinel, :visitor_counting, :ingress]`.

## Retención y huérfanos

El proceso de retención revisa hasta 100 filas expiradas cada minuto. Primero
confirma el borrado de filas y luego elimina sus archivos. Un fallo de archivo
deja un huérfano reportable; nunca se borra una captura todavía referenciada
para tratar de compensar un commit ambiguo.

```sh
mix visitors.retention                 # simulación y reporte de JPEG no referenciados
mix visitors.retention --days 7        # simulación con otro periodo
mix visitors.retention --apply         # aplicar un lote de hasta 100
```

Repite lotes si hay atraso y comprueba `file_errors`. El reporte de huérfanos es
solo lectura y puede incluir archivos en vuelo antes del commit. No lo uses como
lista de borrado automática: detén analíticas/escritor, comprueba PostgreSQL y
reconcilia antes. Los temporales `.tmp` tras un cierre abrupto requieren inspección
manual. Respalda PostgreSQL y la raíz de capturas conjuntamente.

## Exposición y privacidad

Historial, detalles, JPEG y edición de reglas se restringen a **loopback** IPv4/IPv6.
HTTP verifica el peer y LiveView vuelve a comprobarlo al conectar; los eventos
de calibración exigen además una cámara seleccionada y acceso local asignado
por el servidor. Las rutas aceptan IDs de evento, nunca rutas de archivo.
Los JPEG se sirven con `Cache-Control: private, no-store` y no son estáticos.

No publiques estas rutas mediante un proxy local abierto: para Sentinel ese proxy
es localhost. Restringe `/visitors` y la aplicación completa en el proxy/VPN/firewall,
o agrega autenticación/autorización antes de exponerlas. No se confía en
`X-Forwarded-For` enviado por clientes. La cuadrícula HLS ya existente conserva
su política anterior; esto no agrega autenticación general al proyecto.

## Límites y validación pendiente

Es un tracker geométrico online acotado a 100 detecciones/tracks, no SORT completo,
reconocimiento facial ni reidentificación. Personas juntas, oclusiones, ángulos,
saltos de frames y desconexiones pueden intercambiar IDs, omitir o duplicar pasos.
Los IDs solo viven en la sesión de cámara. Cuenta cruces, **no visitantes únicos**.

Pruebas automatizadas cubren contexto, dedup, JPEG, geometría, jitter/reentrada,
capacidad, reconexión, independencia HLS, cola, retención, filtros y acceso.
`mix precommit` incluye también los hooks JS. Credo no se añadió por decisión
del usuario. El navegador integrado no está disponible en esta sesión: falta QA
visual de calibración. Falta un video de cruces anotado y representativo para
comparar ambos backends, FPS/latencia y precisión por cámara; los fixtures existentes
de autos y fotos no prueban esos criterios. No afirmar precisión general.

## Actividad diaria y procedencia

En `/visitors`, **Actividad diaria** muestra un día de Ciudad de México (CST, UTC−06:00) en 288 intervalos de
cinco minutos. Las fechas de los filtros y las horas visibles usan CST. La base de datos conserva los instantes en UTC. Cada cámara inicia un nuevo grupo después de más de 120 segundos
sin imágenes en los filtros seleccionados. La agrupación conserva una imagen
por cruce guardado. Las capturas nuevas se agrupan por hora de recepción de
la imagen y las históricas por hora del cruce. El modo **Rango de fechas**
sigue disponible.

La vista diaria incluye cámaras no archivadas con el conteo habilitado en su
configuración. Las fotos ya guardadas permanecen visibles durante una recarga,
saturación o reconexión del procesador; estos estados temporales no recargan la
galería. Deshabilitar explícitamente el conteo o archivar la cámara sí la excluye
de la vista diaria. Su historial permanece consultable en Rango de fechas.

La detección y el seguimiento usan el canal secundario. Si se habilita la
captura primaria, el contador guarda un JPEG del cuadro completo a resolución
nativa. Selecciona la recepción primaria más reciente hasta 750 ms antes
del cuadro secundario que originó el cruce. El detalle muestra ambas horas.
Para una primaria ausente, vencida o fuera de límites, guarda el cuadro
secundario exacto con su recuadro y el motivo del respaldo. Las imágenes
históricas conservan su resolución y procedencia original.

La primaria abre una sesión RTSP adicional por contador y decodifica el flujo
completo. Muestrea hasta 2 JPEG/s por cámara, con 3 s de vigencia, hasta 6 JPEG
y 12 MiB de caché, 2 MiB por JPEG y resolución de hasta 3840 × 2160. Los JPEG
pueden ocupar más espacio en disco. Para presupuestarlo, multiplica cruces
guardados por día por tamaño medio de JPEG y días de retención. La retención
sigue usando la hora del cruce.

1. Ejecuta las migraciones primero. Las columnas son opcionales y los índices
   se crean de forma concurrente. Ejecuta un único migrador.
2. Despliega con la captura primaria desactivada. Para activar una cámara,
   configura `:sentinel, :visitor_counting` con `primary_snapshots: true`
   y `primary_snapshot_cameras: ["id-de-cámara"]`, conservando las demás
   opciones, y reinicia la aplicación.
3. Comprueba el uso de CPU, RSS, ancho de banda y disco, y revisa los motivos
   de respaldo antes de ampliar la lista. Mantén las direcciones RTSP en
   PostgreSQL y fuera de los comandos y reportes.
4. Para volver a la captura secundaria, desactiva `primary_snapshots` y
   reinicia la aplicación. Conserva las columnas si quieres mantener la
   procedencia de capturas ya registradas. Un rollback de esquema requiere
   primero una versión de la app compatible y elimina esa procedencia.

`bash scripts/visitors/smoke.sh` ejecuta las pruebas deterministas.
`bash scripts/visitors/smoke.sh --real [id1 id2]` mide dos cámaras y fuerza
una reconexión primaria sin cambiar reglas ni guardar cruces. El reporte local
en `tmp/visitor-capture-smoke/result.json` incluye los bytes de video
codificado, excluyendo la sobrecarga del transporte.
