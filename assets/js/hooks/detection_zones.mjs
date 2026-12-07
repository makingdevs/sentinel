import {videoRect} from "./counting_line.mjs"

const clamp = n => Math.max(0, Math.min(1, n))
export function normalizedPoint(x, y, rect, bounded = false) {
  if (!(rect.width > 0 && rect.height > 0)) return null
  const point = {x: (x - rect.left) / rect.width, y: (y - rect.top) / rect.height}
  if (!bounded && (point.x < 0 || point.x > 1 || point.y < 0 || point.y > 1)) return null
  return {x: clamp(point.x), y: clamp(point.y)}
}
export function translatePolygon(points, dx, dy) {
  if (!points.length) return []
  dx = Math.max(-Math.min(...points.map(p => p.x)), Math.min(1 - Math.max(...points.map(p => p.x)), dx))
  dy = Math.max(-Math.min(...points.map(p => p.y)), Math.min(1 - Math.max(...points.map(p => p.y)), dy))
  return points.map(p => ({x: p.x + dx, y: p.y + dy}))
}
export function moveVertex(points, index, point) {
  return points.map((p, i) => i === index ? {x: clamp(point.x), y: clamp(point.y)} : {...p})
}
export function appendPoint(points, point) {
  return point && points.length < 12 ? [...points, point] : points
}
export function validPoints(points) {
  return Array.isArray(points) && points.length <= 12 && points.every(p =>
    p && Number.isFinite(p.x) && Number.isFinite(p.y) && p.x >= 0 && p.x <= 1 && p.y >= 0 && p.y <= 1)
}
const ns = "http://www.w3.org/2000/svg"
function svgElement(name, attrs) {
  const el = document.createElementNS(ns, name)
  for (const [key, value] of Object.entries(attrs)) el.setAttribute(key, value)
  return el
}
export const DetectionZones = {
  mounted() {
    this.video = document.getElementById(this.el.dataset.videoId)
    this.svg = svgElement("svg", {viewBox: "0 0 1000 1000", preserveAspectRatio: "none", "aria-label": "Polígonos del borrador"})
    this.svg.style.cssText = "position:absolute;pointer-events:auto;touch-action:none;cursor:crosshair"
    this.toolbar = document.createElement("div")
    this.toolbar.className = "pointer-events-auto absolute left-2 top-12 z-20 flex max-w-full flex-wrap gap-1 rounded-lg bg-slate-950/90 p-1 text-xs text-white shadow-lg"
    this.actions = {}
    for (const [action, label] of [["finish", "Finalizar área"], ["undo", "Deshacer"], ["redraw", "Redibujar"], ["pause", "Ver controles"], ["fullscreen", "Pantalla completa"]]) {
      const button = document.createElement("button")
      button.type = "button"
      button.textContent = label
      button.dataset.action = action
      button.id = `${this.el.id}-${action}`
      button.className = "rounded px-2 py-2 transition hover:bg-white/10 focus-visible:outline-2 focus-visible:outline-teal-300 disabled:opacity-40"
      this.toolbar.append(button)
      this.actions[action] = button
    }
    this.el.append(this.svg, this.toolbar)
    this.resize = () => {
      const rect = videoRect(this.el.clientWidth, this.el.clientHeight, this.video?.videoWidth, this.video?.videoHeight)
      Object.assign(this.svg.style, {left: `${rect.x}px`, top: `${rect.y}px`, width: `${rect.width}px`, height: `${rect.height}px`})
    }
    this.observer = new ResizeObserver(this.resize)
    this.observer.observe(this.el)
    this.video?.addEventListener("loadedmetadata", this.resize)
    this.video?.addEventListener("resize", this.resize)
    this.fullscreenChange = () => this.resize()
    document.addEventListener("fullscreenchange", this.fullscreenChange)
    this.down = event => {
      if (event.button !== 0 || this.paused) return
      const point = this.point(event)
      if (!point) return
      event.preventDefault()
      const target = event.target.dataset
      if (target.area && target.area !== this.selected) {
        this.pushEvent("select-zone", {id: this.el.dataset.cameraId, key: target.area})
        return
      }
      if (!this.selected) return
      this.original = this.points.map(p => ({...p}))
      this.start = point
      this.pointer = event.pointerId
      this.mode = target.vertex !== undefined ? "vertex" : target.area && !this.drawing ? "translate" : "point"
      this.vertex = Number(target.vertex)
      this.svg.setPointerCapture(event.pointerId)
    }
    this.move = event => {
      if (!this.mode || event.pointerId !== this.pointer) return
      const point = this.point(event, true)
      if (!point) return
      if (this.mode === "translate") this.points = translatePolygon(this.original, point.x - this.start.x, point.y - this.start.y)
      if (this.mode === "vertex") this.points = moveVertex(this.original, this.vertex, point)
      this.paint()
    }
    this.release = () => {
      if (this.pointer !== undefined && this.svg.hasPointerCapture(this.pointer)) this.svg.releasePointerCapture(this.pointer)
      this.pointer = undefined
      this.mode = null
    }
    this.up = event => {
      if (!this.mode || event.pointerId !== this.pointer) return
      this.move(event)
      const mode = this.mode
      const point = this.point(event)
      this.release()
      if (mode === "point" && this.drawing) this.points = appendPoint(this.points, point)
      if (mode !== "point") this.commit()
      this.paint()
    }
    this.cancel = () => {
      if (this.mode) this.points = this.original.map(p => ({...p}))
      this.release()
      this.paint()
    }
    this.keydown = event => { if (event.key === "Escape") this.cancel() }
    this.clickAction = async event => {
      const action = event.target.closest("button")?.dataset.action
      if (action === "pause") {
        this.paused = !this.paused
        this.svg.style.pointerEvents = this.paused ? "none" : "auto"
        this.actions.pause.textContent = this.paused ? "Editar áreas" : "Ver controles"
      }
      if (action === "fullscreen") {
        const stage = this.el.parentElement
        if (document.fullscreenElement) await document.exitFullscreen()
        else if (stage.requestFullscreen) await stage.requestFullscreen()
      }
      if (!this.selected) return
      if (action === "redraw") { this.points = []; this.drawing = true }
      if (action === "undo") {
        this.points = this.points.slice(0, -1)
        if (!this.drawing) this.commit()
      }
      if (action === "finish" && this.points.length >= 3) { this.drawing = false; this.commit() }
      this.paint()
    }
    this.svg.addEventListener("pointerdown", this.down)
    this.svg.addEventListener("pointermove", this.move)
    this.svg.addEventListener("pointerup", this.up)
    this.svg.addEventListener("pointercancel", this.cancel)
    this.svg.addEventListener("lostpointercapture", this.cancel)
    this.toolbar.addEventListener("click", this.clickAction)
    document.addEventListener("keydown", this.keydown)
    this.updated()
    this.resize()
  },
  point(event, bounded = false) {
    return normalizedPoint(event.clientX, event.clientY, this.svg.getBoundingClientRect(), bounded)
  },
  commit() {
    this.pushEvent("zone-geometry", {id: this.el.dataset.cameraId, key: this.selected, vertices: this.points})
  },
  updated() {
    if (this.mode) this.cancel()
    this.areas = JSON.parse(this.el.dataset.areas || "[]").filter(area => validPoints(area.vertices))
    const selected = this.el.dataset.selected
    const area = this.areas.find(area => area.id === selected)
    const signature = JSON.stringify(area?.vertices || [])
    const preserve = this.selected === area?.id && signature === this.serverSignature
    this.selected = area?.id
    if (!preserve) {
      this.points = area ? area.vertices.map(p => ({...p})) : []
      this.drawing = this.points.length < 3
    }
    this.serverSignature = signature
    this.paint()
  },
  paint() {
    this.svg.replaceChildren()
    for (const area of this.areas || []) {
      const selected = area.id === this.selected
      const points = selected ? this.points : area.vertices
      if (points.length) this.svg.append(svgElement(selected && this.drawing ? "polyline" : "polygon", {
        points: points.map(p => `${p.x * 1000},${p.y * 1000}`).join(" "),
        fill: "#5eead4", "fill-opacity": selected ? "0.15" : "0.04", stroke: selected ? "#5eead4" : "#94a3b8",
        "stroke-dasharray": "8 5", "stroke-width": "2", "vector-effect": "non-scaling-stroke", "data-area": area.id
      }))
      if (selected) points.forEach((point, index) => this.svg.append(svgElement("circle", {
        cx: point.x * 1000, cy: point.y * 1000, r: 12, fill: "#5eead4", stroke: "#020617", "stroke-width": 3,
        "data-vertex": index, "data-area": area.id
      })))
    }
    this.actions.finish.disabled = !this.selected || this.points.length < 3
    this.actions.undo.disabled = !this.points.length
    this.actions.redraw.disabled = !this.selected
  },
  destroyed() {
    this.release()
    this.observer.disconnect()
    this.video?.removeEventListener("loadedmetadata", this.resize)
    this.video?.removeEventListener("resize", this.resize)
    document.removeEventListener("fullscreenchange", this.fullscreenChange)
    document.removeEventListener("keydown", this.keydown)
    this.svg.removeEventListener("pointerdown", this.down)
    this.svg.removeEventListener("pointermove", this.move)
    this.svg.removeEventListener("pointerup", this.up)
    this.svg.removeEventListener("pointercancel", this.cancel)
    this.svg.removeEventListener("lostpointercapture", this.cancel)
    this.toolbar.removeEventListener("click", this.clickAction)
  },
}
