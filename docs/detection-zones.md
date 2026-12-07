# Áreas de detección

En `/cameras`, desde el servidor local, selecciona **Configurar áreas** en una tarjeta. Añade un área, elige Persona, Auto o ambas, ajusta nombre/confianza y selecciona **Dibujar / seleccionar**. Haz clic o toca entre 3 y 12 puntos sobre la imagen y pulsa **Finalizar área**. Puedes arrastrar vértices o el polígono completo, deshacer, redibujar o editar todas las coordenadas desde el teclado en **Coordenadas accesibles**. Escape cancela el arrastre. **Ver controles** deja usar los controles del video y **Pantalla completa** amplía el video junto con el editor. Las bandas negras no forman parte de la imagen.

**Guardar áreas** persiste el conjunto completo de esa cámara. **Cancelar / cerrar áreas** descarta el borrador. Alternar al editor de cruces oculta las áreas sin guardarlas; al volver se conserva el borrador del servidor. Los puntos de un dibujo nuevo permanecen en el navegador hasta finalizarlo: finaliza antes de cambiar calidad o cerrar la calibración. Los borradores no participan en detecciones. Cada cámara tiene hasta ocho áreas, con nombres de 1–60 caracteres y confianza mínima entre .35 y 1. Los polígonos deben ser simples, sin cruces ni contactos entre lados no adyacentes y con área no nula.

La configuración es compartida por los espectadores y por los streams principal/secundario. Otro guardado marca tu borrador como desactualizado. Se conserva para consultarlo; usa **Descartar borrador y recargar** para reemplazarlo explícitamente. No se sobrescriben cambios ajenos. Si los campos de visión de las calidades son distintos o se mueve una cámara, revisa la calibración.

## Presencia dentro del video

Activa Python o Elixir en el reproductor. Sin detector se conserva el remux de bajo costo y no se evalúan áreas. Con detector, cada muestra normalizada se evalúa una sola vez: el centro de la caja debe estar dentro del polígono o sobre su borde (tolerancia geométrica `1e-9` en coordenadas normalizadas). Solo cuentan las clases y confianzas configuradas. Un objeto puede contar en varias áreas superpuestas.

El video distingue con texto y color **Ocupada**, **Vacía** y **Sin datos**. Una muestra válida sin objetos es vacía; sin muestra, ante un error o tras caducar es sin datos. Las cajas y la presencia comparten vigencia máxima de 500 ms de reloj y PTS. Cambiar revisión, formato o generación invalida observaciones previas. Las áreas deshabilitadas o eliminadas no se dibujan.

El conteo es instantáneo por muestra: no cuenta objetos únicos, entradas acumuladas ni ocupación certificada. No hay historial, capturas de presencia ni notificaciones. El detector puede perder objetos o producir falsos positivos; la confianza no equivale a exactitud validada. No se incorpora seguimiento ni se cambia la línea de cruces, que sigue usando personas y el punto inferior de su caja en un motor continuo separado.

Las áreas se dibujan en el mismo buffer RGB que las cajas antes de codificar HLS. El video tiene varios segundos de retraso. Tras guardar, los segmentos ya generados conservan su configuración anterior hasta que avance la reproducción. No hay un contador externo de presencia con otro reloj. El análisis de áreas funciona mientras se consume el stream; no continúa con el navegador cerrado. Archivar una cámara conserva su configuración pero detiene los streams; al restaurar y conectar se recarga.

## Despliegue y rollback

1. Despliega la migración aditiva con `mix ecto.migrate` antes de habilitar el código que consulta áreas. Crea `detection_zone_sets`, FK a cámaras y un índice único; no modifica tablas ni eventos existentes.
2. Despliega el código y los bundles habituales (`MIX_ENV=prod mix assets.deploy`). No hay nuevas dependencias, modelos ni workers por área.
3. Para revertir, retira primero el código de áreas. La versión anterior ignora la tabla nueva y puede seguir operando con ella.
4. Solo revierte `20261207200245` cuando se acepte perder la configuración de áreas y no haya código activo que la consulte. No reviertas otras migraciones por accidente. No se modifica el historial de cruces.

## Verificación y límites de medición

Las pruebas cubren geometría cóncava, bordes, orientación, clases, confianza, solapamiento, guardado atómico, edición obsoleta, cámaras archivadas, cambios de revisión/formato, caducidad, renderer sin objetos, reconexión y aislamiento de editores. El hook tiene pruebas Node de bandas, traslado, vértices, cierre, cancelación, resize y limpieza, incluidas en `mix precommit`.

`mix run --no-start scripts/benchmark_detection_zones.exs` mide geometría y composición sintéticas a 640×480, con 100 detecciones y 12 vértices por área. No abre cámaras ni ejecuta inferencia. Reporta tiempo por muestra, tiempo de overlay nuevo/cacheado, CPU BEAM y RSS del proceso. CPU BEAM no incluye todo el trabajo nativo de libvips; RSS es una muestra, no un pico certificado. Estos números no representan FPS HLS ni precisión del modelo.

Pendiente de validación operativa: QA real de escritorio/móvil, fullscreen y reproducción; video representativo anotado por área/clase; comparación Python/Elixir y CPU/RSS/latencia de punta a punta con 1/4/8 áreas. No hay garantías de precisión o FPS sin esa medición. En esta ejecución el host de navegador estaba indisponible y el acceso nativo a Chrome terminó por timeout. Las pruebas simuladas no sustituyen esa QA. Credo no está instalado y no se añadió.
