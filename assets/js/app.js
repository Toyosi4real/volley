import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/volley"
import topbar from "../vendor/topbar"

let opener = null

const Hooks = {
  // Light or dark, remembered on this device.
  Theme: {
    mounted() {
      this.el.addEventListener("click", () => {
        const next = document.documentElement.dataset.theme === "dark" ? "light" : "dark"
        document.documentElement.dataset.theme = next
        localStorage.setItem("volley-theme", next)
      })
    },
  },

  Toast: {
    mounted() {
      this.timer = setTimeout(() => this.el.click(), this.el.classList.contains("error") ? 9000 : 4500)
    },
    destroyed() {
      clearTimeout(this.timer)
    },
  },

  // A message box of the composer: its own merge-field buttons write at the cursor.
  Body: {
    mounted() {
      this.onClick = e => {
        const chip = e.target.closest("[data-insert]")
        if (!chip || (chip.dataset.target || "body") !== this.el.id) return
        const box = this.el
        const start = box.selectionStart ?? box.value.length
        const end = box.selectionEnd ?? box.value.length
        box.setRangeText(chip.dataset.insert, start, end, "end")
        box.focus()
        box.dispatchEvent(new Event("input", {bubbles: true}))
      }
      document.addEventListener("click", this.onClick)
      this.handleEvent("set-body", ({id, body}) => {
        if ((id || "body") !== this.el.id) return
        this.el.value = body
        this.el.focus()
      })
    },
    destroyed() {
      document.removeEventListener("click", this.onClick)
    },
  },

  // On a dialog: when the last one closes, the keyboard goes back to what opened
  // the first, not to the top of the page. One dialog may lead to another.
  ReturnFocus: {
    mounted() {
      const from = document.activeElement
      if (from && from !== document.body && !from.closest(".modal-wrap")) opener = from
    },
    destroyed() {
      setTimeout(() => {
        if (document.querySelector(".modal-wrap") || !opener) return
        if (document.activeElement === document.body && document.contains(opener)) opener.focus()
        opener = null
      })
    },
  },

  // Keeps a conversation scrolled to its newest message.
  Bottom: {
    mounted() {
      this.count = this.el.dataset.count
      this.el.scrollTop = this.el.scrollHeight
    },
    updated() {
      if (this.el.dataset.count !== this.count) {
        this.count = this.el.dataset.count
        this.el.scrollTo({top: this.el.scrollHeight, behavior: "smooth"})
      }
    },
  },

  Reply: {
    mounted() {
      this.el.addEventListener("keydown", e => {
        if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
          e.preventDefault()
          if (this.el.value.trim() !== "") this.el.form.requestSubmit()
        }
      })
      this.handleEvent("clear-reply", () => {
        this.el.value = ""
        this.el.focus()
      })
    },
  },
}

// One tooltip for anything carrying data-tip (chart bars).
const tip = document.createElement("div")
tip.className = "tip"
tip.hidden = true
document.addEventListener("DOMContentLoaded", () => document.body.appendChild(tip))
document.addEventListener("mousemove", e => {
  const target = e.target.closest && e.target.closest("[data-tip]")
  if (!target) {
    tip.hidden = true
    return
  }
  tip.textContent = target.dataset.tip
  tip.hidden = false
  const w = tip.offsetWidth
  tip.style.left = Math.max(8, Math.min(e.clientX - w / 2, innerWidth - w - 8)) + "px"
  tip.style.top = e.clientY - tip.offsetHeight - 14 + "px"
})

// Takes the keyboard to a field that needs another look, whose error is then read out.
window.addEventListener("phx:focus", e => document.getElementById(e.detail.id)?.focus())

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ...Hooks},
})

topbar.config({barColors: {0: "#9BD21B"}, shadowColor: "rgba(0, 0, 0, .2)"})
window.addEventListener("phx:page-loading-start", () => topbar.show(250))
window.addEventListener("phx:page-loading-stop", () => topbar.hide())

liveSocket.connect()
window.liveSocket = liveSocket
