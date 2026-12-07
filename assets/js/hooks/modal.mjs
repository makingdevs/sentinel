export const Modal = {
  mounted() {
    this.opener = document.activeElement
    this.openerId = this.opener?.id
    this.scrollPosition = {left: window.scrollX, top: window.scrollY, behavior: "instant"}
    this.previousOverflow = document.documentElement.style.overflow
    this.previousOverflowAnchor = document.documentElement.style.overflowAnchor
    document.documentElement.style.overflowAnchor = "none"
    document.documentElement.style.overflow = "hidden"
    this.cancel = event => {
      event.preventDefault()
      this.liveSocket.execJS(this.el, this.el.dataset.cancel)
    }
    this.backdrop = event => {
      const rect = this.el.getBoundingClientRect()
      if (this.el.dataset.backdropClose === "true" && event.target === this.el &&
          (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom)) this.cancel(event)
    }
    this.el.addEventListener("cancel", this.cancel)
    this.el.addEventListener("click", this.backdrop)
    this.el.showModal()
    this.el.querySelector("[data-modal-focus]").focus({preventScroll: true})
  },
  updated() {
    if (!this.el.open) this.el.showModal()
  },
  destroyed() {
    this.el.removeEventListener("cancel", this.cancel)
    this.el.removeEventListener("click", this.backdrop)
    this.el.close()
    document.documentElement.style.overflow = this.previousOverflow
    const opener = this.opener?.isConnected ? this.opener : document.getElementById(this.openerId)
    opener?.focus({preventScroll: true})
    window.scrollTo(this.scrollPosition)
    requestAnimationFrame(() => {
      if (!document.querySelector("dialog[open]")) {
        window.scrollTo(this.scrollPosition)
        document.documentElement.style.overflowAnchor = this.previousOverflowAnchor
      }
    })
  },
}

export const SnapshotImage = {
  mounted() {
    this.image = this.el.querySelector("img")
    this.status = this.el.querySelector("[data-image-status]")
    this.loaded = () => { this.status.hidden = true; this.image.hidden = false }
    this.failed = () => {
      this.status.textContent = "Captura no disponible."
      this.status.hidden = false
      this.image.hidden = true
    }
    this.image.addEventListener("load", this.loaded)
    this.image.addEventListener("error", this.failed)
    if (this.image.complete) this.image.naturalWidth ? this.loaded() : this.failed()
  },
  destroyed() {
    this.image.removeEventListener("load", this.loaded)
    this.image.removeEventListener("error", this.failed)
  },
}
