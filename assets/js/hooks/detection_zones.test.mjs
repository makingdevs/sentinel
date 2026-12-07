import test from "node:test"
import assert from "node:assert/strict"
import {DetectionZones, normalizedPoint, translatePolygon, moveVertex, appendPoint, validPoints} from "./detection_zones.mjs"
import {videoRect} from "./counting_line.mjs"

test("normalization rejects black bands and clamps only an active drag", () => {
  const fitted = videoRect(1600, 900, 640, 480)
  const rect = {left: fitted.x, top: fitted.y, ...fitted}
  assert.equal(normalizedPoint(100, 450, rect), null)
  assert.deepEqual(normalizedPoint(800, 450, rect), {x: 0.5, y: 0.5})
  assert.deepEqual(normalizedPoint(100, 1000, rect, true), {x: 0, y: 1})
  assert.equal(normalizedPoint(0, 0, {width: 0, height: 0}), null)
})
test("translation preserves shape at all borders; vertex movement is isolated and bounded", () => {
  const points = [{x: 0.1, y: 0.2}, {x: 0.9, y: 0.3}, {x: 0.5, y: 0.8}]
  const moved = translatePolygon(points, 1, -1)
  assert.equal(moved[1].x, 1)
  assert.equal(moved[0].y, 0)
  assert.ok(Math.abs(moved[1].x - moved[0].x - 0.8) < 1e-9)
  assert.deepEqual(moveVertex(points, 1, {x: 3, y: -1}), [points[0], {x: 1, y: 0}, points[2]])
  assert.deepEqual(points[1], {x: 0.9, y: 0.3})
  assert.equal(appendPoint(Array(12).fill(points[0]), points[1]).length, 12)
  assert.equal(validPoints([{x: NaN, y: 0}]), false)
})

class Element {
  constructor() { this.dataset = {}; this.style = {}; this.children = []; this.listeners = new Map(); this.captures = new Set() }
  setAttribute(key, value) { this[key] = value }
  append(...children) { this.children.push(...children) }
  replaceChildren() { this.children = [] }
  addEventListener(name, fn) { this.listeners.set(name, fn) }
  removeEventListener(name, fn) { if (this.listeners.get(name) === fn) this.listeners.delete(name) }
  setPointerCapture(id) { this.captures.add(id) }
  hasPointerCapture(id) { return this.captures.has(id) }
  releasePointerCapture(id) { this.captures.delete(id) }
  getBoundingClientRect() { return {left: 0, top: 0, width: 100, height: 100} }
}

test("hook closes explicitly, sends once per gesture, cancels, resizes and removes listeners", async () => {
  const oldDocument = globalThis.document, oldObserver = globalThis.ResizeObserver
  const doc = new Element(), video = new Element(), el = new Element()
  video.videoWidth = 640; video.videoHeight = 480
  el.id = "areas"; el.clientWidth = 1600; el.clientHeight = 900
  el.dataset = {cameraId: "one", selected: "a", videoId: "video", areas: JSON.stringify([{id: "a", vertices: []}])}
  el.parentElement = {requestFullscreen: async () => { doc.fullscreenElement = el.parentElement }}
  Object.assign(doc, {createElement: () => new Element(), createElementNS: () => new Element(), getElementById: () => video})
  globalThis.document = doc
  globalThis.ResizeObserver = class { observe() {} disconnect() { this.disconnected = true } }
  const events = []
  const hook = {...DetectionZones, el, pushEvent: (...args) => events.push(args)}
  const pointer = (x, y, target = {}) => ({button: 0, pointerId: 1, clientX: x, clientY: y, target: {dataset: target}, preventDefault() {}})
  const action = name => ({target: {closest: () => ({dataset: {action: name}})}})
  try {
    hook.mounted()
    assert.equal(hook.svg.style.left, "200px")
    assert.ok(hook.actions.finish.disabled)
    for (const p of [pointer(10, 10), pointer(90, 10), pointer(50, 90)]) { hook.down(p); hook.up(p) }
    assert.equal(events.length, 0)
    await hook.clickAction(action("finish"))
    assert.equal(events.length, 1)
    assert.equal(events[0][0], "zone-geometry")
    const original = structuredClone(hook.points)
    hook.down(pointer(10, 10, {area: "a", vertex: "0"}))
    hook.move(pointer(40, 40))
    assert.notDeepEqual(hook.points, original)
    hook.cancel()
    assert.deepEqual(hook.points, original)
    assert.equal(hook.svg.captures.size, 0)
    hook.down(pointer(50, 50, {area: "a"})); hook.move(pointer(60, 60)); hook.up(pointer(60, 60))
    assert.equal(events.length, 2)
    await hook.clickAction(action("undo"))
    assert.equal(hook.points.length, 2)
    await hook.clickAction(action("redraw"))
    assert.equal(hook.points.length, 0)
    await hook.clickAction(action("pause"))
    assert.equal(hook.svg.style.pointerEvents, "none")
    await hook.clickAction(action("fullscreen"))
    assert.equal(doc.fullscreenElement, el.parentElement)
    video.videoWidth = 1920; video.videoHeight = 1080; hook.resize()
    assert.equal(hook.svg.style.left, "0px")
    hook.destroyed()
    assert.ok(hook.observer.disconnected)
    assert.equal(doc.listeners.size, 0)
    assert.equal(video.listeners.size, 0)
    assert.equal(hook.svg.listeners.size, 0)
  } finally { globalThis.document = oldDocument; globalThis.ResizeObserver = oldObserver }
})
