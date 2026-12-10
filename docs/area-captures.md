# Capturas por área

`/area-captures` es un historial local independiente de `/visitors`. Cada episodio
representa ocupación del polígono, no identidad de una persona. Las clases son las
seleccionadas en el área (personas y, cuando esté configurado, autos).

La primera observación ocupada admitida congela el frame que recibe su overlay
en el pipeline autónomo de áreas. La imagen corresponde a ese procesamiento en
segundo plano; el reproductor puede mostrar otro momento o usar otro motor. Cada captura guarda un JPEG, calidad 85,
de ese RGB (hasta 1280 × 1280 y 8 MiB). Una permanencia sin cambios actualiza la última presencia. Un aumento confirmado
de ocupación guarda otra imagen en el mismo episodio; los JPEG previos y el
nombre/revisión originales permanecen intactos.
Si la cola está llena se intenta admitir otro frame ocupado en la siguiente
observación. Una imagen admitida no cambia durante los tres intentos de escritura.

## Varias capturas en un episodio

La captura inicial es inmediata. Un aumento del total de objetos de las clases
configuradas (personas en un área de personas) se confirma con al menos tres
observaciones distintas durante dos segundos, sin huecos mayores al límite de
vigencia del detector. Se requieren al menos diez segundos desde la captura
anterior. Si el aumento sigue presente, se guarda al cumplirse ese intervalo.
Una disminución debe mantenerse cinco segundos continuos para rearmar el nivel
de referencia, sin guardar una imagen. Así, una fluctuación breve de 3 → 2 → 3
no vuelve a capturar a las mismas personas. Un cambio fugaz, un frame repetido o
una interrupción no confirma una llegada ni completa una bajada pendiente.
El vacío sólo cierra el episodio mediante la regla existente de diez segundos.

Los parámetros de runtime son `AREA_CAPTURE_CONFIRMATION_MS` (2000),
`AREA_CAPTURE_DECREASE_CONFIRMATION_MS` (5000),
`AREA_CAPTURE_CONFIRMATION_SAMPLES` (3) y `AREA_CAPTURE_MIN_INTERVAL_MS` (10000).
Los intervalos agrupan llegadas consecutivas en la captura del conteo confirmado
al terminar la espera; no se guarda una imagen por cada incremento intermedio.
Estos son valores predeterminados: las variables de entorno explícitas prevalecen.
Reiniciar Phoenix o el release para cargar cambios en la configuración de runtime.
Se conservan la foto inicial y las URLs antiguas; las adicionales se almacenan
con sus propios conteos/hora y una referencia al episodio. El historial muestra
una tarjeta por imagen y el detalle identifica el episodio compartido.
Los reintentos deduplican cada observación y un reinicio recupera el último
conteo capturado y su hora. La confirmación temporal vuelve a empezar.

Esta regla detecta aumentos de ocupación, no identidades: si sale alguien y entra
otra persona manteniendo el total, no garantiza una nueva captura. Las oclusiones
prolongadas también pueden parecer disminuciones y aumentos; ajustar confirmación
según la cámara. No se introduce seguimiento de personas en este cambio.

## Gráfica temporal del historial

El historial incluye una gráfica de capturas por intervalo, con colores y leyenda
por cámara, respetando las fechas y los filtros de cámara/área histórica. Cada
imagen cuenta en su propia hora de captura; varias imágenes pueden pertenecer
al mismo episodio. Un episodio abierto sin nuevas llegadas no se repite. La gráfica no mide personas únicas ni ocupación
acumulada.

Para un día se usan bloques de cinco minutos en horario CST. Los rangos mayores
ajustan el intervalo para mostrar como máximo 288 barras, independientemente de
la cantidad de capturas. La agregación ocurre en PostgreSQL antes de paginar.

Seleccionar una barra filtra la galería a ese intervalo. La selección viaja en
la URL, se conserva al paginar y abrir/cerrar un detalle y se puede quitar con
«Ver todo el rango». Cambiar los filtros de fechas/cámara/área inicia una selección
nueva. Las franjas grises corresponden a intervalos sin capturas, no a una prueba
de ausencia de personas ni de funcionamiento del detector.

## Ausencia y fuentes

El cierre requiere 10 segundos de observaciones vacías válidas consecutivas.
`AREA_CAPTURE_ABSENCE_GRACE_MS` permite cambiar ese valor. Una presencia cancela
la ausencia pendiente. Datos vencidos, errores, desconexiones, cambios de
configuración/formato, saltos entre observaciones y pérdidas por saturación
reinician esa confirmación. No se usa un temporizador que cierre sin evidencia.
Los episodios abiertos sobreviven al reinicio de la aplicación en PostgreSQL;
la siguiente fuente retoma la misma fila sin otra foto y empieza una confirmación
nueva si encuentra el área vacía. Eliminar/deshabilitar un área la deja sin datos;
no cierra ni borra su episodio ni sus imágenes. El detalle indica «Abierto» como
pendiente de ausencia confirmada, sin afirmar que la cámara siga conectada.

## Activación y ejecución sin espectadores

1. En `/cameras`, seleccionar la cámara y abrir **Configurar áreas**. Dibujar y
   guardar al menos un polígono con «Área habilitada».
2. En ese mismo panel, en **Procesamiento continuo de áreas**, activar «Procesar
   áreas sin espectadores», elegir «Motor de áreas» (Elixir/ONNX o Python/YOLO) y
   guardar el procesamiento. El conteo continuo de cruces se configura por
   separado en **Configurar conteo de cruces**, en la misma pantalla de cámaras.
3. En `/cameras/catalog`, verificar el indicador **Áreas** del canal. «Conectando» indica inicio del
   pipeline; «Procesando · sin capturas» indica que todavía no se ha persistido
   ningún episodio. «Sin conexión», «Sin capacidad» y «Saturado» son estados
   distintos de la habilitación guardada.
4. Consultar las imágenes en `/area-captures`. Se pueden cerrar todas las
   pantallas: el manager mantiene un proceso supervisado por cámara habilitada,
   usa el RTSP secundario y reinicia la conexión con backoff si falla. Al reiniciar
   la aplicación recupera la habilitación guardada en PostgreSQL.

El catálogo presenta un resumen de **Cruces** y **Áreas**, con estado, motor y
última captura de cada procesamiento. No contiene controles de habilitación ni
selección de motor. El enlace **Configurar procesamiento** abre `/cameras` con
ese canal ya seleccionado.

Los indicadores **Cruces** y **Áreas** y sus últimas capturas son independientes.
El motor del reproductor solo controla su overlay; no activa ni desactiva ninguno
de los dos procesos de análisis. El pipeline HLS no escribe capturas de área,
evitando que un espectador compita con la fuente autónoma o duplique episodios.
No se agrega ni se modifica una regla de cruces al habilitar áreas.

Las configuraciones existentes no se activan automáticamente al migrar. Hace
falta una habilitación explícita en el panel de áreas de la cámara. Desactivar el procesamiento o
eliminar/deshabilitar todos sus polígonos detiene el consumidor de áreas; no borra ni cierra
por ausencia los episodios históricos. Archivar una cámara desactiva sus áreas;
restaurarla requiere habilitarlas de nuevo. Los cambios de polígonos/motor y de
fuente reconfiguran el consumidor afectado. Cambiar sólo los polígonos no reinicia
la inferencia que usan cruces; cambiar motor o URL puede separar o volver a unir
el pipeline. No se genera otra foto sólo por reconfigurar un episodio abierto.
Un watchdog reconecta consumidores sin progreso.

Registry permite una única fuente de captura por cámara en el nodo. El bloqueo
advisory y el índice parcial en PostgreSQL impiden dos episodios abiertos por
cámara/área. Ejecutar una única instancia de ingestión por cámara; Registry no es
un mecanismo de elección distribuida entre instalaciones independientes.

## Inferencia compartida con cruces

Áreas y cruces comparten automáticamente la conexión RTSP secundaria,
decodificación H264/H265, conversión RGB de 640 px y detector cuando coinciden
**cámara, URL exacta y motor**. Se ejecuta una inferencia y su resultado alimenta
los dos procesadores dentro del mismo filtro, sin enviar frames RGB por PubSub.
Dos consumidores compatibles pasan de dos pipelines/detectores a uno; esto no
significa una reducción medida de 50% del CPU total.

Cada función mantiene su habilitación, capacidad configurada, cola de escritura,
historial y estado. Desactivar una retira sólo su consumidor; la otra continúa.
El último consumidor libera el pipeline. URL, motor o cámara distintos conservan
pipelines separados. Las reconexiones simultáneas usan una clave única en Registry.
Un fallo del stream compartido puede afectar a ambos consumidores; sus controladores
conservan backoff y watchdog propios. Los cambios de configuración invalidan
resultados anteriores; editar áreas conserva el tracker y la sesión de cruces.

Las capturas principales opcionales siguen perteneciendo al controlador de cruces;
no se crean por habilitar áreas. Los reproductores HLS tampoco participan en esta
compartición. Si sólo una función está activa no se elimina un segundo detector;
se conserva la optimización anterior de no dibujar frames repetidos descartados.

Reiniciar la aplicación al desplegar para instalar `Sentinel.Analytics.Supervisor`
y renovar los pipelines existentes. No requiere migración ni cambiar las opciones
de `/cameras`. Para compartir, elegir el mismo motor en áreas y cruces.
`DynamicSupervisor.count_children(Sentinel.Analytics.Feeds).active` permite contar
los feeds compartidos; los workers de `Sentinel.Detection.Supervisor` incluyen
también los reproductores. Medir CPU con las mismas cámaras/configuración antes
y después del reinicio: las pruebas automatizadas demuestran recursos compartidos
y ciclos de vida, pero no sustituyen esa medición física.

El ingreso secundario se registra una vez por stream en
`[:sentinel, :analytics, :ingress]`, con bytes, cámara y canal. El evento
`[:sentinel, :visitor_counting, :ingress]` se conserva para la fuente primaria.
El smoke script de cruces escucha ambos sin duplicar el ingreso secundario.

## Configuración y volumen durable

- `AREA_CAPTURE_ROOT`: ruta absoluta del volumen privado (por defecto
  `tmp/area-captures` en desarrollo). En producción configurar explícitamente un
  volumen persistente, por ejemplo `/var/lib/sentinel/area-captures`.
- `AREA_CAPTURE_ABSENCE_GRACE_MS`: 10000; rango permitido 1000–300000.
- `AREA_CAPTURE_MAX_CAMERAS`: 2 procesos de cámara, rango 1–8. Las cámaras que
  excedan el límite muestran «Sin capacidad» y esperan un lugar. El límite global
  de workers de detección también es compartido con cruces y reproductores.
- `AREA_CAPTURE_QUEUE_CAPACITY`: 8 frames, rango 1–128. Un frame RGB de 1280²
  consume aproximadamente 4.7 MiB; no aumentar este límite sin medir memoria.

El directorio debe pertenecer exclusivamente al usuario de Sentinel. El storage
establece directorio 0700, JPEG/temporales 0600 y rename atómico en el mismo
filesystem. Rechaza symlinks y raíces superpuestas con `priv/static` o las imágenes
de cruces. No exponer el volumen por un servidor estático ni compartirlo con
usuarios que puedan reemplazar directorios durante operaciones de archivo.

El controlador resuelve la imagen desde el ID del episodio para la foto inicial o el par episodio-imagen para las adicionales, exige acceso loopback y
responde `private, no-store` y `nosniff`. La LiveView también comprueba el peer del
WebSocket. Mantener este límite al configurar proxies; no publicar estas rutas
mediante un proxy que haga parecer local todo tráfico externo.

## Migración, activación y prueba real

1. Montar el volumen persistente, establecer propietario/permisos y configurar
   `AREA_CAPTURE_ROOT`. Comprobar escritura con el mismo usuario del release.
2. Respaldar DB y volumen; ensayar restauración en una instancia aislada antes de
   activar en producción. Confirmar que las claves de cada fila recuperan el JPEG.
3. Aplicar las migraciones aditivas `create_area_capture_episodes` y
   `add_area_capture_processing_settings` y `create_area_capture_images` con el mecanismo
   habitual del release y publicar la aplicación. No mover archivos de cruces.
4. Habilitar el procesamiento autónomo con un área configurada. Cerrar todos
   los reproductores y entrar al área:
   aparece un episodio con imagen en `/area-captures`. Permanecer más de 10 s:
   sigue una sola imagen si no cambia la ocupación. Hacer entrar otra persona y
   mantener el aumento: aparece otra imagen del mismo episodio. Salir durante
   10 s de resultados válidos: se cierra.
   Reingresar: aparece un segundo episodio y JPEG.
5. Interrumpir detector/stream durante una ausencia pendiente: debe continuar
   abierto; retomar y comprobar que hacen falta otros 10 s válidos. Abrir otra
   calidad/motor del reproductor: no debe duplicar. Reiniciar el proceso autónomo:
   retoma el episodio abierto sin otra foto.
6. Renombrar/eliminar la zona y archivar la cámara: comprobar el historial y sus
   filtros históricos. Verificar 403 desde un cliente remoto y 404 para un JPEG
   ausente. Confirmar que las imágenes no aparecen en el historial de cruces.

La prueba con cámara física y el ensayo de backup/restore son comprobaciones
operativas pendientes en el ambiente de destino; las pruebas automatizadas usan
frames RGB y PostgreSQL local, sin exponer cámaras ni activar producción.

## CPU del procesamiento autónomo

El modo se aplica al crear el pipeline; reiniciar la aplicación para actualizar
los procesos de áreas que ya estaban activos. No requiere migración.

El pipeline de áreas usa el drawer en modo `capture_only`: si la observación ya
fue admitida por el writer, o ese pipeline no es la fuente de capturas, entrega
el frame al descarte sin convertirlo ni componer el overlay. Una observación
nueva —incluido un cambio de epoch o el primer «sin datos»— sigue la ruta normal.
El marcador avanza sólo al admitir el frame: la saturación conserva el reintento
y la ruptura de continuidad. Los reproductores mantienen el dibujo de cada frame.

La optimización no baja los FPS de inferencia, no modifica la imagen admitida y
conserva confirmación de aumentos/ausencia. La medición aislada a 640×480 dio
15,65 ms por callback duplicado antes y 0,000068 ms después en modo captura;
la ruta de reproducción siguió componiendo (17,45 ms en la segunda ejecución).
Son tiempos de esa etapa en una VM aislada con `MIX_ENV=prod`, no una reducción
medida del CPU total ni una prueba con cámaras. Reproducir con
`scripts/benchmark_area_drawer.exs`; el script explica la reutilización de las
librerías compiladas y no inicia la aplicación ni accede a la base de datos.

La compartición de decodificación/inferencia entre áreas y cruces ya está
implementada según la sección anterior. Quedan como oportunidades separadas el
costo antes del paso a RGB y la inferencia de los reproductores HLS. Bajar sin más
a 1 FPS no es equivalente: las observaciones admiten huecos de hasta 500 ms y
una reducción así podría impedir confirmar llegadas o ausencias.

## Métricas, capacidad y recuperación

No hay pruning, expiración ni borrado automático de áreas. La tarea de retención
de cruces no conoce esta tabla ni su raíz. El crecimiento aproximado es:
`capturas/día × JPEG medio × días`. Medir tamaño medio y tasa real durante el
piloto; reservar capacidad y alertar antes de llenar el volumen.

En IEx, `Sentinel.AreaCaptures.stats()` devuelve episodios, imágenes totales, bytes referenciados y
abiertos. `Sentinel.AreaCaptures.Writer.stats()` devuelve cola, capacidad,
guardados, saturación, fallos e imágenes descartadas tras tres intentos. El evento
telemetry `[:sentinel, :area_captures, :write]` publica los contadores. Alertar por
fallos/saturación/descartes, crecimiento anómalo de abiertos y espacio libre del
filesystem (`df`); no responder a las alertas borrando capturas automáticamente.
La UI recibe avisos de guardado fallido para sesiones abiertas.

Los reintentos son finitos (inicial + dos, backoff 1 s y 2 s). Si se agotan, se
libera la cola; una observación ocupada posterior puede volver a intentar la
captura inicial si no existe aún un episodio, o una captura adicional si continúa
un aumento confirmado pendiente. La captura no ejecuta IO en callbacks multimedia. Las señales de drenaje del
writer están agrupadas: se mantiene un único despertar pendiente durante el
procesamiento o los reintentos, sin acumular notificaciones por frame.

Un rollback confirmado elimina solo el JPEG creado por ese intento. Una pérdida
de conexión durante COMMIT conserva el JPEG porque la transacción pudo confirmar.
Tras un incidente, detener ingestión, hacer backup, comparar claves referenciadas
en `area_capture_episodes` contra los JPEG del volumen, revisar huérfanos y
recuperarlos/manipularlos solo mediante una intervención operativa explícita.
No hay reconciliador que elimine archivos automáticamente.

Para backups consistentes detener ingestión durante el backup coordinado de DB y
volumen, o usar snapshots coordinados. Restaurar ambos en un entorno aislado,
verificar conteos, permisos y acceso a JPEGs mediante el controlador; registrar la
fecha del ensayo, responsables y capacidad disponible antes del despliegue.
