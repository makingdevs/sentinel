// Delegated listeners survive LiveView patches and also work on the HTTP home page.
export function installNavigation(doc = document, win = window) {
  const media = win.matchMedia("(min-width: 1024px)")
  let opened = null
  let previousOverflow = ""
  const button = () => doc.getElementById("navigation-toggle")
  const close = (restoreFocus = true) => {
    if (!opened) return
    const dialog = opened
    opened = null
    if (dialog.open) dialog.close()
    doc.documentElement.style.overflow = previousOverflow
    button()?.setAttribute("aria-expanded", "false")
    if (restoreFocus && !media.matches) button()?.focus()
  }
  const open = () => {
    if (opened || media.matches) return
    const dialog = doc.getElementById("mobile-navigation-dialog")
    if (!dialog) return
    previousOverflow = doc.documentElement.style.overflow
    dialog.showModal()
    opened = dialog
    doc.documentElement.style.overflow = "hidden"
    button()?.setAttribute("aria-expanded", "true")
  }
  const click = event => {
    if (event.target.closest("[data-navigation-open]")) open()
    else if (event.target.closest("[data-navigation-close]")) close()
    else if (opened && event.target === opened) {
      const rect = opened.getBoundingClientRect()
      if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) close()
    } else if (opened && event.target.closest("a[href]")) close()
  }
  const cancel = event => {
    if (event.target === opened) {
      event.preventDefault()
      close()
    }
  }
  const navigated = () => close(false)
  const resized = () => { if (media.matches) close(false) }
  doc.addEventListener("click", click)
  doc.addEventListener("cancel", cancel, true)
  win.addEventListener("phx:page-loading-start", navigated)
  win.addEventListener("pagehide", navigated)
  media.addEventListener("change", resized)
  return () => {
    close(false)
    doc.removeEventListener("click", click)
    doc.removeEventListener("cancel", cancel, true)
    win.removeEventListener("phx:page-loading-start", navigated)
    win.removeEventListener("pagehide", navigated)
    media.removeEventListener("change", resized)
  }
}
