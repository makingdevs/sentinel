# Reporte operativo

Ruta local: `/reports/operations`. El CSV usa `/reports/operations.csv` y los mismos filtros y `as_of`. HTTP y LiveView conservan la restricción a loopback existente. Hay un enlace desde el dashboard.

La recolección de cobertura comienza al arrancar la aplicación actualizada, después de aplicar las migraciones. Reinicia el servidor de desarrollo para activar el nuevo recolector; las revisiones y conteos previos permanecen disponibles.

## Configuración confirmada

Todas las líneas de cruce configuradas son banqueta y representan pasos físicamente disjuntos. Se suman ambas direcciones. No existen cámaras independientes de acceso: entradas, salidas del local, pico de entradas y captación se muestran como no disponibles. El pico disponible es de banqueta.

Cada día se mide de 08:00 inclusive a 21:00 exclusive en CST fijo UTC−06:00. El rango máximo es de 93 días. El periodo base tiene la misma duración y días de semana equivalentes: se desplaza el menor número entero de semanas que evita superponer ambos periodos. Para hoy se conserva el mismo corte horario en la base. Los accesos de semana y mes no cambian estas reglas.

## Lectura y calidad

`Sentinel.OperationalReports.report/2` valida filtros y devuelve un DTO independiente de LiveView. Totales, series, sucursales, cámaras, áreas y base proceden de una sola consulta y snapshot de lectura. `as_of` fija un límite de eventos, no un cierre inmutable: inserciones tardías y correcciones pueden cambiar cifras recalculadas.

Los cruces son pasos observados, no personas únicas ni ventas. La orientación técnica entry/exit no representa acceso al local. Las áreas muestran evidencia visual, cobertura, fotos iniciales/adicionales y acceso al historial; las fotos no representan episodios nuevos ni conteos de personas. No se infiere permanencia individual ni aforo real.

Las revisiones `operational_sources` preservan identidad de sucursal, cámara, revisiones de línea y zonas, horario y fechas efectivas. Las escrituras de catálogo y configuración actualizan esa evidencia en la misma transacción. La inicialización registra el estado desde su aplicación; los periodos anteriores se atribuyen a la sucursal inicial con advertencia de atribución no certificada, sin inventar movimientos.

La cobertura se deriva de pares de observaciones frescas consecutivas de la misma generación y revisión, separados como máximo por `max_box_age_ms`. Los intervalos se unen sin duplicar tiempo y se recortan a las revisiones efectivas. Las pérdidas de los escritores generan huecos que se restan del tiempo válido. La ausencia de intervalos es cobertura desconocida; no certifica cero actividad. Las observaciones pendientes se acotan. Las pérdidas se coalescen por cámara y tipo en un intervalo conservador desde la primera hasta la última pérdida, sin descartar el inicio de una ráfaga. La pérdida de evidencia y el último tramo antes de un fallo de proceso quedan desconocidos.

Un ranking requiere fuentes, revisiones y horarios equivalentes y cobertura suficiente en ambos periodos. El umbral se configura mediante `config :sentinel, :operational_reports, coverage_threshold: 0.95` (proporción de 0 a 1). Las diferencias sin elegibilidad se etiquetan exploratorias. Una base de cero no produce porcentaje. La captación permanece no disponible por la configuración confirmada.

## Retención

Antes de borrar un lote de cruces, la misma transacción conserva hechos compactos sin imágenes y componentes aditivos horarios. Una clave durable impide incrementar el agregado por un reintento duplicado, incluso tras borrar la fila original. Las horas completas usan componentes horarios; los cortes parciales consultan los hechos exactos. Los registros crudos ya preservados se excluyen del conteo, sin mezclar dos veces las mismas observaciones. Si falla el archivo, se revierte también la purga. Las imágenes conservan su política de eliminación.

No se reconstruyen cruces eliminados antes de habilitar esta preservación. Las áreas mantienen su historial indefinido existente y no tienen purga que requiera un nuevo agregador o scheduler. No se añade Oban.

## Exportación y navegación

El CSV UTF-8 contiene resumen, base, series, sucursales, cámaras, filtros, unidades, calidad, elegibilidad y corte. Los textos del catálogo se escapan contra fórmulas de hojas de cálculo. El CSV sigue siendo recalculable y está limitado al mismo rango validado.

Los enlaces a historial conservan fechas, cámara, sucursal, horario y corte; los intervalos horarios también conservan la hora. Los cruces ya purgados siguen en el total preservado aunque sus fotos ya no estén disponibles.

## Verificación

Pruebas: `test/sentinel/operational_catalog_test.exs`, `operational_reports_test.exs`, `operational_history_test.exs` y `test/sentinel_web/live/operations_live_test.exs`. El benchmark sintético y sus planes están en `.claude/plans/reporte-operativo-personas/`; los datos se revierten mediante SQL Sandbox. Su presupuesto es SQL < 2000 ms para 93 días, 5 cámaras, 5000 cruces, 100 episodios y 300 fotos adicionales. El benchmark no conecta cámaras reales.

## Lectura de la gráfica de banqueta

El eje vertical expresa cruces por día u hora; el horizontal indica fecha y hora CST. Las líneas de color identifican sucursales y la línea gris discontinua representa el total seleccionado. La leyenda incluye el conteo acumulado de cada sucursal. Los controles junto a la gráfica permiten cambiar entre días y horas conservando filtros y corte.

Cada intervalo ofrece conteos por sucursal y cobertura en su título; la tabla desplegable contiene el mismo desglose con valores exactos. El resumen del mayor registro corresponde a la granularidad elegida. Los intervalos nocturnos se omiten; en rangos extensos y móvil hay desplazamiento horizontal. Un conteo cero sigue siendo únicamente ausencia de registros, sin certificar ausencia de actividad si la cobertura es desconocida.

## Exploración mensual y ocho visualizaciones

La pantalla abre el mes actual hasta hoy y normaliza fechas en la URL. Mes anterior/siguiente elige meses completos y limita el mes actual a hoy; **Mes actual** restaura el periodo inicial. Seleccionar un día activa granularidad horaria; el rango inclusivo admite hasta 93 días. El contexto y CSV sin filtros conservan su valor predeterminado diario.

El orden de lectura es Ritmo de la banqueta, Ritmo de las áreas, Actividad mensual (calendario diario de cruces), Patrón semanal por hora (sumas; requiere siete días), Actividad del día/rango (imágenes de cruces), Actividad de capturas (fotos de áreas), Cruces por hora y Fotos de áreas por hora. El ritmo de áreas cuenta fotos iniciales y adicionales conservadas por zona y fecha/hora; no mide ocupación y solo presenta intervalos con evidencia visual. Su tabla y enlaces al historial conservan sucursal, fuente, zona y corte. El calendario mensual muestra los meses que intersectan el rango; cada día abre su detalle horario conservando sucursal, fuente, zona y corte. Los días atenuados quedan fuera del rango y la cobertura desconocida no certifica cero actividad. Las densidades tienen hasta 288 intervalos; los histogramas suman en 24 horas locales sobre el rango y marcan las horas fuera de 08–21 como fuera de alcance. Ambos ritmos mantienen el orden cronológico; no agrupan todas las fechas por hora.

Los cruces usan `crossed_at` y combinan crudo y archivo sin duplicar. La densidad de imágenes usa `COALESCE(snapshot_received_at, crossed_at)` de evidencia conservada. Las fotos adicionales usan su propia fecha, aunque el episodio haya comenzado antes. Todos los agregados del reporte comparten una consulta y corte. Cero imágenes no certifica cobertura ni ausencia de actividad. Las densidades enlazan intervalos exactos `[inicio, fin)`, cámara/zona, sucursal y corte al historial; cruces usan `scope=images` con horario operativo. El alcance antiguo sigue siendo compatible. Las tablas de cada gráfica son accesibles por teclado.

CSV mantiene sus columnas anteriores y añade filas `hourly_analysis`, `area_rhythm`, `crossing_images` y `area_photos`, con unidades explícitas y texto protegido contra fórmulas. Los intervalos de estas filas son ISO UTC. Comparaciones, cobertura, rankings y evidencia por cámara permanecen en desplegables secundarios.

Benchmark actualizado: `.claude/plans/dashboard-reports-redesign/evidence/explain.json`; 93 días, una consulta SQL de 848.795 ms (presupuesto 2000 ms), 288/288 bins de densidad y 24 bins horarios, sin índices ni migraciones nuevas.
