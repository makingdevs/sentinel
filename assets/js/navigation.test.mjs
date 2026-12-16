import test from "node:test"
import assert from "node:assert/strict"
import {installNavigation} from "./navigation.mjs"

function fixture() {
  const doc = new EventTarget()
  const win = new EventTarget()
  const media = new EventTarget()
  media.matches = false
  win.matchMedia = () => media
  let focuses = 0
  let shows = 0
  const attributes = {}
  const toggle = {setAttribute: (key, value) => attributes[key] = value, focus: () => focuses++}
  const dialog = {
    open: false,
    showModal() { this.open = true; shows++ },
    close() { this.open = false },
    getBoundingClientRect: () => ({left: 0, top: 0, right: 288, bottom: 800}),
    closest: () => null,
  }
  doc.documentElement = {style: {overflow: "auto"}}
  doc.getElementById = id => id === "navigation-toggle" ? toggle : dialog
  const cleanup = installNavigation(doc, win)
  const click = (selector, target = null) => {
    const event = new Event("click")
    Object.defineProperty(event, "target", {value: target || {closest: value => value === selector}})
    doc.dispatchEvent(event)
  }
  return {doc, win, media, dialog, attributes, cleanup, click, focuses: () => focuses, shows: () => shows}
}

test("open is idempotent; close restores scroll, expanded state and focus", () => {
  const f = fixture()
  f.click("[data-navigation-open]")
  f.click("[data-navigation-open]")
  assert.equal(f.shows(), 1)
  assert.equal(f.attributes["aria-expanded"], "true")
  assert.equal(f.doc.documentElement.style.overflow, "hidden")
  f.click("[data-navigation-close]")
  assert.equal(f.dialog.open, false)
  assert.equal(f.attributes["aria-expanded"], "false")
  assert.equal(f.doc.documentElement.style.overflow, "auto")
  assert.equal(f.focuses(), 1)
  f.cleanup()
})

test("native Escape cancellation closes and returns focus", () => {
  const f = fixture()
  f.click("[data-navigation-open]")
  const event = new Event("cancel", {cancelable: true})
  Object.defineProperty(event, "target", {value: f.dialog})
  f.doc.dispatchEvent(event)
  assert.equal(event.defaultPrevented, true)
  assert.equal(f.dialog.open, false)
  assert.equal(f.focuses(), 1)
  f.cleanup()
})

test("only clicks outside dialog bounds close the backdrop", () => {
  const f = fixture()
  f.click("[data-navigation-open]")
  for (const [x, expected] of [[100, true], [300, false]]) {
    const event = new Event("click")
    Object.defineProperties(event, {target: {value: f.dialog}, clientX: {value: x}, clientY: {value: 100}})
    f.doc.dispatchEvent(event)
    assert.equal(f.dialog.open, expected)
  }
  f.cleanup()
})

test("links, page navigation and desktop resize close; repeated navigation keeps working", () => {
  const f = fixture()
  f.click("[data-navigation-open]")
  f.click("a[href]")
  assert.equal(f.dialog.open, false)
  for (let i = 0; i < 3; i++) {
    f.click("[data-navigation-open]")
    f.win.dispatchEvent(new Event("phx:page-loading-start"))
    assert.equal(f.dialog.open, false)
  }
  f.click("[data-navigation-open]")
  f.media.matches = true
  f.media.dispatchEvent(new Event("change"))
  assert.equal(f.dialog.open, false)
  f.click("[data-navigation-open]")
  assert.equal(f.dialog.open, false)
  f.cleanup()
})

test("cleanup removes listeners and restores state", () => {
  const f = fixture()
  f.click("[data-navigation-open]")
  f.cleanup()
  assert.equal(f.doc.documentElement.style.overflow, "auto")
  f.click("[data-navigation-open]")
  assert.equal(f.dialog.open, false)
})
