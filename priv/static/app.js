"use strict";

import { SimCanvas } from "./js/sim_canvas.js";
import { ThreeScene } from "./js/three_scene.js";
import { DspCharts } from "./js/dsp_charts.js";

// Undo shortcut (#37): Ctrl/Cmd+Z pushes the same "undo" event as the Undo
// button. Text inputs keep their native undo.
const UndoKeys = {
  mounted() {
    this.onKeyDown = (event) => {
      if (!(event.ctrlKey || event.metaKey) || event.shiftKey || event.altKey) return;
      if (event.key !== "z" && event.key !== "Z") return;
      const target = event.target;
      const tag = target ? target.tagName : "";
      if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return;
      if (target && target.isContentEditable) return;
      event.preventDefault();
      this.pushEvent("undo", {});
    };
    window.addEventListener("keydown", this.onKeyDown);
  },
  destroyed() {
    window.removeEventListener("keydown", this.onKeyDown);
  }
};

const Hooks = { SimCanvas, ThreeScene, DspCharts, UndoKeys };
window.liveHooks = Hooks;

window.addEventListener("phx:copy_share_url", (e) => {
  const abs = new URL(e.detail?.url || window.location.href, window.location.origin).href;
  const fallback = () => {
    const el = document.getElementById("share-url");
    if (!el) return false;
    el.value = abs;
    el.focus();
    el.select();
    try {
      document.execCommand("copy");
      return true;
    } catch (_error) {
      return false;
    }
  };
  if (navigator.clipboard?.writeText) {
    navigator.clipboard.writeText(abs).catch(fallback);
  } else {
    fallback();
  }
});

const csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");

if (window.LiveView && window.Phoenix) {
  const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    params: { _csrf_token: csrfToken },
    hooks: Hooks
  });

  liveSocket.connect();
  window.liveSocket = liveSocket;
} else {
  console.error("Phoenix LiveView assets failed to load.");
}
