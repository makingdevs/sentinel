# Actividad global

Desde Inicio → **Actividad global**, abre `/dashboard` en localhost. La ruta está
protegida por VisitorAccess tanto en HTTP como en la conexión LiveView. El tablero
técnico permanece en `/dev/dashboard`; no cambia la página de Inicio.

Elige día CST y sucursal; el ID de cámara es un filtro secundario que admite fuentes históricas sin catálogo. Anterior/siguiente no permite avanzar al futuro. **Volver a hoy** elimina el día explícito y avanza al pasar medianoche; un día explícito permanece fijo. Las fechas visibles usan español completo, por ejemplo «lunes 14 diciembre 2026»; los parámetros conservan ISO.

El tablero muestra dos cifras esenciales: cruces registrados y fotos de áreas. Las fotos incluyen iniciales y adicionales, incluso de episodios anteriores; no son personas únicas ni aforo. Las cuatro gráficas son Ritmo de la banqueta y Ritmo de las áreas (08:00–21:00, fuente OperationalReports), más Cruces por hora y Capturas por hora (24 h, fuente Activity). El ritmo de áreas separa las fotos conservadas por zona; la falta de imágenes no confirma inactividad. Los cortes de ambas fuentes se muestran por separado; no deben sumarse sus métricas. Cada gráfica temporal tiene tabla accesible y acceso al historial con hora, filtros y corte.

**Ver cruces del día** y **Ver capturas del día** conservan día, sucursal, cámara y corte con `scope=activity`: no activan el horario operativo. El detalle muestra registros/imágenes conservados; las fotos eliminadas no se recrean ni reducen los conteos archivados del reporte. La tabla paginada y las galerías se consultan en los historiales, no en Dashboard.

**Estado actual** muestra la operación de ahora, aun al consultar un día histórico. Se filtran las cámaras a la sucursal actual antes de ProcessingSummary; sus seis estados y colores se comparten con Catálogo y pueden superponerse entre procesadores.

PubSub agrupa actualizaciones a 1 segundo con respaldo de actividad/ritmo cada 30 segundos y operación cada 15. Cada cargador mantiene una tarea activa y una solicitud pendiente; descarta respuestas de revisiones anteriores. El resultado anterior conserva fecha, cámara y corte visibles, con aviso de selección pendiente; cada fuente ofrece error y reintento independientes. No se inician inferencias ni conexiones RTSP ni se cambian ajustes de captura.

## Contrato de datos, versión 1

```elixir
{:ok, dto} = Sentinel.Activity.daily_summary(~D[2026-12-09],
  branch_id: "", camera_id: "", camera_page: 1,
  as_of: ~U[2026-12-10 18:00:00Z])
```

`day` acepta Date o ISO `YYYY-MM-DD`. Las opciones son una lista keyword; cámara
vacía selecciona todas y la página va de 1 a 10000. Fechas inválidas/futuras,
identificadores malformados y páginas fuera de límites devuelven
`{:error, :invalid_filters}`. Fallos de PostgreSQL/conexión devuelven
`{:error, :query_failed}`; no se convierten en cifras cero.

El DTO usa claves string fijas y valores serializables por JSON. No contiene
structs Ecto, sockets, PIDs, RTSP, snapshot_key, paths de disco ni ajustes de
inferencia. Sus campos son:

| Campo | Semántica |
| --- | --- |
| `schema_version` | 1; cambiar versión si cambia la semántica pública |
| `day`, `calendar` | Día de calendario CST fijo UTC−06:00, según LocalTime |
| `from`, `until`, `as_of` | ISO UTC; ventana `[from, until)`, hoy limitado al corte |
| `camera_id`, `camera_known` | Selección histórica y presencia actual en catálogo |
| `camera_page`, `page_size`, `camera_total` | Página seleccionada, 20, cámaras únicas en la ventana |
| `totals` | `entries`, `exits`, `crossings`, `episodes`, `captures`, `cameras` |
| `bins` | 24 filas: `hour`, `observed`, `entries`, `exits`, `initial`, `additional` |
| `peak_hour` | Hora con más cruces; primera en empate; null si no hubo cruces |
| `cameras` | Hasta 20: ID, sucursal/etiqueta/color, entradas/salidas/cruces, episodios/fotos, `last_at` |
| `crossing_samples` | Hasta 6; ID tipado, event_id, camera_id/label, dirección, crossed_at, captured_at, late |
| `area_samples` | Hasta 6; ID tipado, episode_id/image_id, camera_id/label, área, captured_at, counts, origin |
| `retention_days`, `retention_cutoff`, `warnings` | Política/corte configurado y límites de interpretación |
| `metric_semantics` | Reloj y unidad de cada fuente |

La consulta SQL parametrizada es una sola sentencia con CTE y un único snapshot
de lectura. Agrega cada fuente antes de combinar cámaras: no hay multiplicación
entre cruces y fotos ni N+1 por miniatura. Los metadatos se incluyen en la misma
sentencia; el ID se conserva como etiqueta si falta el catálogo. El DTO no incluye
el resumen operativo, que se carga y falla independientemente.

Cruces se asigna al día por `crossed_at`; las muestras de esos eventos se ordenan
por `COALESCE(snapshot_received_at, crossed_at)` e ID descendentes. Una foto puede
ser recibida después del día del cruce y todavía respaldar ese evento. `late`
indica una recepción posterior al cruce; una foto anterior no se etiqueta tardía.
Áreas usa `started_at` para episodios y fotos iniciales, `captured_at` para fotos
adicionales. Un episodio iniciado ayer puede aportar fotos hoy sin iniciar otro
episodio. Los empates de áreas usan episode_id e image_id numéricos (0 inicial).
Los timestamps SQL de filas/muestras son ISO UTC sin sufijo; from/until/as_of
incluyen sufijo UTC. Interpretar ambos siempre como UTC, nunca como hora local.

Los enlaces de cruces abren `mode=range`, que conserva cámaras archivadas. Cuando
el catálogo ya no admite el ID seleccionado, el enlace general abre el día sin
ese filtro; los enlaces de muestras siguen abriendo el evento individual. Áreas
acepta IDs históricos y conserva su filtro.

## Reutilización para un reporte diario

Un consumidor fuera de LiveView llama esta misma API. Para comparar consumidores,
usa el mismo día, cámara, corte y conjunto persistido. `as_of` identifica el corte
de carga, **no reconstruye una instantánea MVCC pasada**. Retención, correcciones
e inserciones tardías pueden modificar cifras al volver a consultar. Los cruces
se retienen 7 días por defecto, según crossed_at; los ceros fuera de retención no
certifican ausencia de actividad ni cobertura. Las cifras cuentan registros,
no la disponibilidad actual de cada archivo de imagen.

Esta entrega comparte contrato y cálculos entre dashboard y futuros reportes.
No genera CSV/PDF, no envía email y no crea scheduler, caché global, tablas de cierre
o nuevas librerías. Un cierre inmutable requiere definir corte, llegadas tardías,
correcciones y retención, persistir el DTO, y después añadir renderer y envío en
un plan separado.

## Evidencia de coste y pruebas

`test/sentinel/activity_query_test.exs` carga 5000 cruces, 200 episodios y 1000 fotos
adicionales dentro del SQL Sandbox y revierte los datos. Telemetry verifica una
consulta de actividad; EXPLAIN ANALYZE registra el plan, cardinalidad y buffers.
Las salidas del ciclo están en `.claude/plans/global-activity-dashboard/evidence/`.
Los índices temporales existentes sirven a estas fuentes; no se añadió migración.
Es evidencia sintética de forma/coste de lectura, no un benchmark de producción
ni una promesa de latencia. Repetir con distribución, estadísticas y retención
representativas del despliegue antes de concluir sobre capacidad.

Las pruebas de LiveView usan IDs, eventos y barreras de tareas para verificar
filtros, acceso, límites, coalescing y fallos independientes sin cámaras/modelos.

La opción `branch_id` es opcional y usa la revisión efectiva de la fuente en el reloj de cada registro/foto; los datos anteriores se atribuyen a la sucursal inicial sin certificación histórica. La cámara debe pertenecer a la sucursal en el día seleccionado. Sin sucursal se preserva la actividad global v1, incluyendo cámaras sin catálogo. `projection: :dashboard` omite filas y muestras de presentación manteniendo totales/bins; la proyección predeterminada conserva 20/6/6 y el versionado existente. `options` ofrece sucursales y fuentes históricas para los filtros.
