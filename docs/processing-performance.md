# Procesamiento de cámaras: flujo y optimización

El flujo separa adquisición, inferencia, decisiones y almacenamiento:

```mermaid
flowchart LR
  RTSP[Stream secundario] --> Feed[Feed compartido por cámara, fuente y motor]
  Feed --> Detection[Detección]
  Detection --> Areas[Evaluación de áreas]
  Detection --> Crossings[Seguimiento y cruces]
  Areas --> AreaWriter[Cola acotada de áreas]
  Crossings --> CrossingWriter[Cola acotada de cruces]
  AreaWriter --> AreaPersistence[Episodios e imágenes privadas]
  CrossingWriter --> CrossingPersistence[Eventos e imágenes privadas]
```

La cola admite frames antes de hacer IO. Las decisiones de apertura, llegada y
cierre siguen separadas del encoder y de la persistencia. En áreas se conservan
la primera captura inmediata, 2 segundos de confirmación de subidas, 5 segundos
para bajadas y 10 segundos entre imágenes adicionales.

## Cambios de esta revisión

- `SnapshotSource.generation/1` proyecta sólo la generación desde la misma fila
  ETS que contiene el historial. El camino por frame deja de recuperar los mapas
  de las imágenes cuando sólo necesita identificar la generación. Sigue devolviendo
  `nil` cuando la fuente desaparece y respeta cambios de formato y reconexiones.
- `Writer.stats` de áreas y cruces cuenta trabajos con `select_count`, sin
  devolver sus paquetes al proceso que consulta el estado. La capacidad y la
  admisión permanecen iguales. Los binarios grandes usan referencias: esto evita
  materializar términos del paquete, no implica copiar menos bytes de cada JPEG.
- `AreaCaptures.Persistence.write_snapshot/3` reúne la codificación, escritura y
  metadatos comunes. Abrir un episodio y añadir una imagen conservan sus propias
  claves y operaciones de base de datos. Rollback, deduplicación y tratamiento de
  commits ambiguos permanecen en la capa de persistencia.

## Medición reproducible

```sh
MIX_ENV=prod elixir scripts/benchmarks/processing_reads.exs
```

La prueba usa ETS sintético, sin iniciar la aplicación ni conectarse a cámaras.
Compara las operaciones anteriores con las nuevas; verifica igualdad de resultados
y toma la mediana de tres lotes de 10 000 lecturas. Primera ejecución en esta
máquina (microsegundos por lote):

| Operación | Antes | Después |
| --- | ---: | ---: |
| Generación con historial de 6 frames | 7665 | 2256 |
| Contar 8 trabajos | 31899 | 40676 |
| Contar 128 trabajos | 1184661 | 221598 |

Son mediciones locales de operaciones ETS, sensibles a carga y GC. La cola pequeña
no mostró una mejora de tiempo en esta ejecución; el cambio de conteo evita
recuperar paquetes y mejora la cola grande. Estos resultados no miden CPU total,
FPS, inferencia ni latencia del stream. Medir esas variables requiere una carga
representativa en producción, con iguales cámaras y configuración.

## Siguiente etapa de mayor impacto

La persistencia de áreas todavía abre una transacción, toma un advisory lock y
consulta el episodio por cada observación y área; con ocupación continua además
actualiza `last_seen_at`. El intervalo entre fotos evita JPEGs adicionales, pero
no esas operaciones. Reducirlas exige definir un heartbeat de persistencia y su
tolerancia ante reinicios, conservando exclusión entre procesos y nodos.

También puede haber varias codificaciones del mismo RGB cuando distintas áreas
capturan simultáneamente. Una caché perezosa por paquete permitiría reutilizar
el JPEG, pero debe conservar archivos independientes, reintentos y deduplicación.
Conviene medir cuántas áreas capturan juntas antes de introducir esa caché.

Las duplicaciones restantes de managers y almacenamiento se revisan por separado:
compartir sus bucles completos añadiría acoplamiento a sus políticas de reinicio,
reconexión y propiedad de archivos.

## Verificación de esta pasada

- 41 pruebas dirigidas aprobadas: áreas, fuente/caché primaria, selección de
  snapshots, resultados de inferencia y writer de cruces.
- `mix precommit --max-cases 1`: 214 de 215 pruebas Elixir y las 12 de JavaScript
  aprobadas. La prueba existente de inserción de 200 000 eventos agotó el timeout
  de conexión de 15 segundos. La verificación global sigue pendiente por esa falla.
- Compilación con warnings como errores, formato y `git diff --check` aprobados.
- El analizador estático no encontró funciones por encima de su umbral de
  complejidad; los siete grupos de duplicaciones detectados antes permanecen
  en filtros, managers y almacenamiento. Credo no está instalado.
