import test from "node:test"
import assert from "node:assert/strict"
import {Modal} from "./modal.mjs"

test("closing restores scroll and the replacement opener without scrolling focus", () => {
  const calls = []
  const opener = {id: "passage-link-42", isConnected: true}
  const replacement = {focus: options => calls.push(["focus", options])}
  const heading = {focus: options => calls.push(["heading", options])}
  const el = {
    dataset: {}, open: false,
    addEventListener() {}, removeEventListener() {},
    showModal() { this.open = true }, close() { this.open = false },
    querySelector: () => heading,
  }
  globalThis.window = {scrollX: 0, scrollY: 840, scrollTo: options => calls.push(["scroll", options])}
  globalThis.document = {
    activeElement: opener,
    documentElement: {style: {overflow: "", overflowAnchor: "auto"}},
    getElementById: id => id === opener.id ? replacement : null,
    querySelector: () => null,
  }
  globalThis.requestAnimationFrame = callback => callback()
  try {
    const hook = {el}
    Modal.mounted.call(hook)
    assert.equal(document.documentElement.style.overflow, "hidden")
    assert.equal(document.documentElement.style.overflowAnchor, "none")
    assert.deepEqual(calls[0], ["heading", {preventScroll: true}])
    opener.isConnected = false
    Modal.destroyed.call(hook)
    assert.equal(document.documentElement.style.overflow, "")
    assert.equal(document.documentElement.style.overflowAnchor, "auto")
    assert.deepEqual(calls[1], ["focus", {preventScroll: true}])
    assert.deepEqual(calls[2], ["scroll", {left: 0, top: 840, behavior: "instant"}])
  } finally {
    delete globalThis.window
    delete globalThis.document
    delete globalThis.requestAnimationFrame
  }
})
